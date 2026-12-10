import 'dart:io';

import 'package:logging/logging.dart';
import 'package:path/path.dart' as p;

import 'artifact_set.dart';
import 'build_cache.dart';
import 'concord_builder.dart';
import 'error.dart';
import 'fingerprint.dart';
import 'options.dart';
import 'rust_builder.dart';
import 'target.dart';

final _log = Logger('setup_hooks');

class BuildRequest {
  const BuildRequest({
    required this.rootDir,
    required this.target,
    this.harnessDir,
  });

  final String rootDir;
  final Target target;

  final String? harnessDir;
}

class BuildReport {
  const BuildReport({
    required this.inputs,
    required this.outputs,
    required this.rebuilt,
    this.inputDirectories = const [],
    this.current,
  });

  final List<String> inputs;
  final List<String> outputs;
  final bool rebuilt;
  final List<String> inputDirectories;
  final String? current;

  /// A directory dependency hashes child names, not content, so a deleted
  /// artifact still reruns the hook without rereading the Core.
  List<String> get outputDirectories =>
      {for (final output in outputs) p.dirname(output)}.toList()..sort();
}

Future<BuildReport> buildPlatform(BuildRequest request) async {
  final stopwatch = Stopwatch()..start();
  final target = request.target;
  final rootDir = p.normalize(p.absolute(request.rootDir));
  final config = BuildConfig.load(rootDir: rootDir);
  final cache = BuildCache(rootDir: rootDir);
  final notice = BuildNotice();
  final harnessInputs = switch (request.harnessDir) {
    null => const <String>[],
    final dir => collectPackageInputs(dir),
  };

  return cache.locked(target.artifactKey, () async {
    final (:dist, execution: core) = await ConcordBuilder(
      rootDir: rootDir,
      config: config,
      cache: cache,
      notice: notice,
      harnessInputs: harnessInputs,
    ).build(target);
    final inputs = {...core.inputs, ...dist.manifest.files};
    final ext = target.executableExtension;
    final coreName = '${config.coreName}$ext';
    final helperName = '${config.helperName}$ext';
    final libraryName = dist.manifest.library.file;
    final names = [coreName, libraryName, if (target.hasHelper) helperName];
    if (names.toSet().length != names.length) {
      throw BuildException('Desktop artifacts have duplicate names: $names');
    }
    final coreSha256 = dist.manifest.core.sha256;
    final files = <String, ArtifactSource>{
      coreName: (path: dist.core, sha256: coreSha256),
      libraryName: (path: dist.library, sha256: dist.manifest.library.sha256),
    };

    BuildExecution? helper;
    if (target.hasHelper) {
      helper = await RustBuilder(
        rootDir: rootDir,
        config: config,
        cache: cache,
        notice: notice,
        harnessInputs: harnessInputs,
      ).build(target, coreSha256);
      files[helperName] = (path: helper.primaryOutput, sha256: null);
      inputs.addAll(helper.inputs);
    }

    final dir = p.join(rootDir, config.outputDir, target.artifactKey);
    final set = await publishSet(
      dir,
      files,
      coreSha256: target.hasHelper ? coreSha256 : null,
    );
    _log.info('Done in ${stopwatch.elapsed}: $set');
    return BuildReport(
      inputs: (inputs.where((path) => File(path).existsSync()).toList()
        ..sort()),
      outputs: [
        for (final name in files.keys) p.join(set, name),
        p.join(set, manifestName),
      ]..sort(),
      rebuilt: core.rebuilt || (helper?.rebuilt ?? false),
      inputDirectories: dist.manifest.directories.toSet().toList()..sort(),
      current: p.join(dir, currentName),
    );
  });
}
