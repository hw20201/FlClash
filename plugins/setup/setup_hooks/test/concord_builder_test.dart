import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:setup_hooks/src/build_cache.dart';
import 'package:setup_hooks/src/concord_builder.dart';
import 'package:setup_hooks/src/dist.dart';
import 'package:setup_hooks/src/error.dart';
import 'package:setup_hooks/src/options.dart';
import 'package:setup_hooks/src/target.dart';
import 'package:setup_hooks/src/util.dart';
import 'package:test/test.dart';

void main() {
  const target = Target.linuxAmd64;
  const coreName = 'concord';
  const libraryName = 'libconcord_tsnet.so';
  late Directory root;
  late Directory workspace;
  late File source;
  late BuildCache cache;
  late List<String> args;
  late Map<String, String>? env;
  late int builds;
  late bool produceManifest;

  setUp(() {
    root = Directory.systemTemp.createTempSync('setup_dist_');
    workspace = Directory(p.join(root.path, 'concord'))..createSync();
    source = File(p.join(workspace.path, 'src', 'lib.rs'))
      ..createSync(recursive: true)
      ..writeAsStringSync('fn core() {}');
    File(p.join(root.path, 'build_config.yaml')).writeAsStringSync('''
product_name: FlowCat
core_name: FlowCatCore
core_bundle_id: com.example.flowcat.core
output_dir: packaged
''');
    cache = BuildCache(rootDir: root.path);
    builds = 0;
    produceManifest = true;
  });

  tearDown(() => root.deleteSync(recursive: true));

  Future<void> cargo(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
  }) async {
    expect(executable, 'cargo');
    expect(workingDirectory, workspace.path);
    args = arguments;
    env = environment;
    builds++;
    if (!produceManifest) return;
    final triple = args[args.lastIndexOf('--target') + 1];
    final out = Directory(args[args.indexOf('--out') + 1])
      ..createSync(recursive: true);
    final core = File(p.join(out.path, coreName))..writeAsStringSync('core');
    final library = File(
      p.join(
        out.path,
        triple.endsWith('darwin') ? 'libconcord_tsnet.dylib' : libraryName,
      ),
    )..writeAsStringSync('library');
    File(p.join(out.path, distManifestName)).writeAsStringSync(
      jsonEncode({
        'schema': 1,
        'target': triple,
        'core': {
          'file': p.basename(core.path),
          'sha256': await calcSha256(core.path),
        },
        'tsnet': {
          'file': p.basename(library.path),
          'sha256': await calcSha256(library.path),
          'pinned': true,
        },
        'inputs': {
          'files': [source.path],
          'directories': [source.parent.path],
        },
      }),
    );
  }

  ConcordBuilder builder() => ConcordBuilder(
    rootDir: root.path,
    config: BuildConfig.load(rootDir: root.path),
    cache: cache,
    notice: BuildNotice(),
    cargo: cargo,
    command: (executable, _, {workingDirectory}) =>
        ProcessResult(1, 0, executable == 'xcrun' ? '/a b/sdk\n' : 'v1', ''),
    environment: const {},
  );

  test(
    'runs xtask on the host and distributes both artifacts for the target',
    () async {
      final (:dist, :execution) = await builder().build(target);
      expect(args, [
        'run',
        '--locked',
        '--target',
        'host-tuple',
        '-p',
        'xtask',
        '--',
        'dist',
        '--target',
        'x86_64-unknown-linux-gnu',
        '--out',
        p.join(
          root.path,
          '.dart_tool',
          'setup_build_cache',
          'dist',
          'linux-x64',
        ),
        '--remap',
        '${root.path}=.',
      ]);
      expect(env, {'CONCORD_PRODUCT_NAME': 'FlowCat'});
      expect(
        execution.outputs,
        unorderedEquals([
          dist.core,
          dist.library,
          p.join(dist.out, distManifestName),
        ]),
      );
      expect(dist.manifest.files, [source.path]);
      expect(dist.manifest.directories, [source.parent.path]);
    },
  );

  test(
    'cache checks both artifacts and tracks changes to dist inputs',
    () async {
      final concord = builder();
      await concord.build(target);
      final cachedInputs = await concord.build(target);
      final alreadyBuilt = builds;
      expect((await concord.build(target)).execution.rebuilt, isFalse);
      expect(builds, alreadyBuilt);

      File(cachedInputs.dist.library).deleteSync();
      expect((await concord.build(target)).execution.rebuilt, isTrue);
      source.writeAsStringSync('fn updated_core() {}');
      expect((await concord.build(target)).execution.rebuilt, isTrue);
      File(p.join(source.parent.path, 'new.rs')).writeAsStringSync('');
      expect((await concord.build(target)).execution.rebuilt, isTrue);
      expect(builds, alreadyBuilt + 3);
    },
  );

  test('rejects a dist run that does not publish a new manifest', () async {
    final concord = builder();
    final first = await concord.build(target);
    produceManifest = false;
    await expectLater(concord.build(target), throwsA(isA<BuildException>()));
    expect(
      File(p.join(first.dist.out, distManifestName)).existsSync(),
      isFalse,
    );
  });

  test('passes the macOS bundle ID, SDK and minimum target to xtask', () async {
    const mac = Target.macosArm64;
    final concord = builder();
    await concord.build(mac);
    final plist = File(args.last);
    expect(args[args.length - 2], '--macos-info-plist');
    expect(args, contains('aarch64-apple-darwin'));
    expect(
      plist.readAsStringSync(),
      contains('<string>com.example.flowcat.core</string>'),
    );
    expect(env, {
      'CONCORD_PRODUCT_NAME': 'FlowCat',
      'SDKROOT': '/a b/sdk',
      'MACOSX_DEPLOYMENT_TARGET': macosDeploymentTarget,
    });

    final original = DateTime(2000);
    plist.setLastModifiedSync(original);
    await concord.build(mac);
    expect(plist.lastModifiedSync(), original);
  });

  test('a bundle identifier without a valid dotted name is refused', () {
    for (final id in ['FlowCatCore', 'a..b', '.core', 'core.', 'a.b<c']) {
      expect(
        () => coreInfoPlist(id),
        throwsA(isA<BuildException>()),
        reason: id,
      );
    }
  });

  test(
    'manifest must describe the requested desktop target and pinned pair',
    () async {
      final (:dist, execution: _) = await builder().build(target);
      final file = File(p.join(dist.out, distManifestName));
      final manifest =
          jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
      final library = manifest['tsnet'] as Map<String, dynamic>;
      for (final change in <Map<String, Object?>>[
        {'schema': 2},
        {'target': Target.linuxArm64.rustTriple},
        {
          'tsnet': {...library, 'pinned': false},
        },
        {
          'tsnet': {...library, 'file': r'..\tsnet.dll'},
        },
        {
          'tsnet': {...library, 'sha256': 'wrong'},
        },
        {
          'inputs': {
            'files': [1],
            'directories': [],
          },
        },
      ]) {
        file.writeAsStringSync(jsonEncode({...manifest, ...change}));
        expect(
          () => DistManifest.read(file.path, target: target.rustTriple),
          throwsA(isA<BuildException>()),
          reason: '$change',
        );
      }
    },
  );
}
