import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:setup_hooks/src/artifact_set.dart';
import 'package:setup_hooks/src/error.dart';
import 'package:setup_hooks/src/util.dart';
import 'package:test/test.dart';

void main() {
  const core = 'FlowCatCore';
  const helper = 'FlowCatHelper';
  const library = 'libconcord_tsnet.so';
  late Directory root;
  late String dir;
  late File current;

  setUp(() {
    root = Directory.systemTemp.createTempSync('setup_artifact_set_');
    dir = p.join(root.path, 'packaged', 'linux-x64');
    current = File(p.join(dir, currentName));
  });

  tearDown(() => root.deleteSync(recursive: true));

  Future<ArtifactSource> source(String name, String version) async {
    final file = File(p.join(root.path, version, name))
      ..createSync(recursive: true)
      ..writeAsStringSync('$name-$version');
    if (!Platform.isWindows && name == core) {
      final result = Process.runSync('chmod', ['755', file.path]);
      expect(result.exitCode, 0, reason: '${result.stderr}');
    }
    return (path: file.path, sha256: await calcSha256(file.path));
  }

  Future<Map<String, ArtifactSource>> artifacts(String version) async => {
    core: await source(core, version),
    helper: await source(helper, version),
    library: await source(library, version),
  };

  Map<String, dynamic> manifest(String set) =>
      jsonDecode(File(p.join(set, manifestName)).readAsStringSync())
          as Map<String, dynamic>;

  test(
    'publishes one release manifest listing all installed artifacts',
    () async {
      final files = await artifacts('a');
      final hash = files[core]!.sha256;
      final set = await publishSet(dir, files, coreSha256: hash);

      expect(current.readAsLinesSync().single, matches(r'^[0-9a-f]{16}$'));
      expect(set, p.join(dir, current.readAsLinesSync().single));
      expect(manifest(set), {
        'files': [core, helper, library, manifestName],
        'coreSha256': hash,
      });
      for (final name in files.keys) {
        expect(File(p.join(set, name)).readAsStringSync(), '$name-a');
      }
      if (!Platform.isWindows) {
        expect(File(p.join(set, core)).statSync().mode & 0x49, 0x49);
      }
    },
  );

  test('without a Helper the manifest remains only a staging input', () async {
    final set = await publishSet(dir, {
      core: await source(core, 'a'),
      'libconcord_tsnet.dylib': await source('libconcord_tsnet.dylib', 'a'),
    });
    expect(manifest(set), {
      'files': [core, 'libconcord_tsnet.dylib'],
    });
  });

  test('failed validation leaves the selected set untouched', () async {
    final existing = await publishSet(dir, await artifacts('a'));
    final old = current.readAsStringSync();
    final next = await artifacts('b');
    final bad = next[library]!;
    File(bad.path).writeAsStringSync('not the library that was linked');
    await expectLater(publishSet(dir, next), throwsA(isA<BuildException>()));
    File(bad.path).deleteSync();
    await expectLater(publishSet(dir, next), throwsA(isA<BuildException>()));

    expect(current.readAsStringSync(), old);
    expect(File(p.join(existing, library)).readAsStringSync(), '$library-a');
  });

  test(
    'unchanged members are reused and earlier selections stay intact',
    () async {
      final files = await artifacts('a');
      final first = await publishSet(dir, files);
      final original = DateTime(2000);
      current.setLastModifiedSync(original);
      final file = File(p.join(first, core))..setLastModifiedSync(original);
      expect(await publishSet(dir, files), first);
      expect(current.lastModifiedSync(), original);
      expect(file.lastModifiedSync(), original);

      final next = await publishSet(dir, await artifacts('b'));
      expect(next, isNot(first));
      expect(current.readAsStringSync().trim(), p.basename(next));
      expect(file.readAsStringSync(), '$core-a');
      expect(await publishSet(dir, files), first);
    },
  );

  test('refuses to overwrite a damaged published set', () async {
    final files = await artifacts('a');
    final set = await publishSet(dir, files);
    final missing = File(p.join(set, library))..deleteSync();
    await expectLater(publishSet(dir, files), throwsA(isA<BuildException>()));
    expect(missing.existsSync(), isFalse);
  });
}
