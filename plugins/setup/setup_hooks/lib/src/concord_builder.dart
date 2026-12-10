import 'dart:io';

import 'package:logging/logging.dart';
import 'package:path/path.dart' as p;

import 'build_cache.dart';
import 'dist.dart';
import 'error.dart';
import 'fingerprint.dart';
import 'options.dart';
import 'target.dart';
import 'util.dart';

final _log = Logger('concord_builder');

class ConcordBuilder {
  ConcordBuilder({
    required this.rootDir,
    required this.config,
    required this.cache,
    required this.notice,
    this.harnessInputs = const [],
    this.cargo = runCommandStream,
    this.command = runCommand,
    Map<String, String>? environment,
  }) : _environment = environment ?? Platform.environment;

  final String rootDir;
  final BuildConfig config;
  final BuildCache cache;
  final BuildNotice notice;
  final List<String> harnessInputs;
  final StreamedCommand cargo;
  final ProcessResult Function(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
  })
  command;
  final Map<String, String> _environment;

  String get _workspace => p.join(rootDir, config.concordDir);

  Future<({Dist dist, BuildExecution execution})> build(Target target) async {
    final out = distOut(rootDir, target);
    final manifestPath = p.join(out, distManifestName);
    final macos = target.goos == 'darwin';
    final args = distArguments(
      rootDir: rootDir,
      target: target,
      out: out,
      infoPlist: macos ? writeInfoPlist(rootDir, config.coreBundleId) : null,
    );
    final env = distEnvironment(
      config,
      sdkRoot: macos ? _macosSdkRoot() : null,
    );
    Dist readDist() =>
        Dist(out, DistManifest.read(manifestPath, target: target.rustTriple));

    Dist? built;
    final execution = await cache.run(
      key: '${target.artifactKey}-dist',
      fingerprint: () async {
        DistManifest? previous;
        try {
          previous = readDist().manifest;
        } on BuildException {
          // Only a completed dist run defines its Cargo inputs.
        }
        return _fingerprint(args, env, previous);
      },
      primaryOutput: manifestPath,
      notice: notice,
      build: () async {
        _log.info('Building Concord dist: $target');
        final manifest = File(manifestPath);
        if (manifest.existsSync()) manifest.deleteSync();
        await cargo(
          'cargo',
          args,
          workingDirectory: _workspace,
          environment: env,
        );
        final dist = built = readDist();
        return [dist.core, dist.library];
      },
    );
    return (dist: built ?? readDist(), execution: execution);
  }

  String _macosSdkRoot() =>
      _commandOutput('xcrun', ['--sdk', 'macosx', '--show-sdk-path']);

  String _commandOutput(String executable, List<String> args) =>
      (command(executable, args, workingDirectory: _workspace).stdout as String)
          .trim();

  Fingerprint _fingerprint(
    List<String> args,
    Map<String, String> env,
    DistManifest? previous,
  ) {
    final builder = FingerprintBuilder(rootDir: rootDir)
      ..addValue('cache_schema', BuildCache.schemaVersion)
      ..addValue('config', config.toFingerprintMap())
      ..addValue('arguments', args)
      ..addValue('environment', {..._distInputsEnvironment(), ...env})
      ..addValue('cargo_version', _commandOutput('cargo', ['--version']))
      ..addValue('rustc_version', _commandOutput('rustc', ['-Vv']))
      ..addFiles([
        ...?previous?.files,
        ..._cargoConfigs(),
        ...harnessInputs,
        p.join(rootDir, 'build_config.yaml'),
      ]);
    for (final path in previous?.directories ?? const <String>[]) {
      final dir = Directory(path);
      builder.addValue(
        path,
        dir.existsSync()
            ? (dir
                  .listSync(followLinks: false)
                  .map((e) => p.basename(e.path))
                  .toList()
                ..sort())
            : null,
      );
    }
    return builder.finishWithInputs();
  }

  Map<String, String> _distInputsEnvironment() {
    final relevant = RegExp(
      r'^(AR|CC|CFLAGS|CGO_|CXX|CARGO_|CONCORD_|GO|RUST|MACOSX_|SDKROOT|PATH|HOME|USERPROFILE)',
    );
    final names = _environment.keys.where(relevant.hasMatch).toList()..sort();
    return {for (final name in names) name: _environment[name]!};
  }

  Iterable<String> _cargoConfigs() sync* {
    final home = _environment['CARGO_HOME'];
    final userHome = _environment[Platform.isWindows ? 'USERPROFILE' : 'HOME'];
    final dirs = <String>{
      if (home != null && home.isNotEmpty)
        p.join(_workspace, home)
      else if (userHome != null && userHome.isNotEmpty)
        p.join(userHome, '.cargo'),
    };
    var dir = _workspace;
    while (true) {
      dirs.add(p.join(dir, '.cargo'));
      final parent = p.dirname(dir);
      if (parent == dir) break;
      dir = parent;
    }
    for (final dir in dirs) {
      yield p.join(dir, 'config');
      yield p.join(dir, 'config.toml');
    }
  }
}
