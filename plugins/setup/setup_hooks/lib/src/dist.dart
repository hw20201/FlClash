import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'error.dart';
import 'options.dart';
import 'target.dart';
import 'util.dart';

const distManifestName = 'dist.json';
const macosDeploymentTarget = '12.0';

class Dist {
  const Dist(this.out, this.manifest);

  final String out;
  final DistManifest manifest;

  String get core => p.join(out, manifest.core.file);
  String get library => p.join(out, manifest.library.file);
}

String _cacheDir(String rootDir) =>
    p.join(rootDir, '.dart_tool', 'setup_build_cache');

String distOut(String rootDir, Target target) =>
    p.join(_cacheDir(rootDir), 'dist', target.artifactKey);

List<String> distArguments({
  required String rootDir,
  required Target target,
  required String out,
  String? infoPlist,
}) => [
  'run',
  '--locked',
  '--target',
  'host-tuple',
  '-p',
  'xtask',
  '--',
  'dist',
  '--target',
  target.rustTriple,
  '--out',
  out,
  '--remap',
  '$rootDir=.',
  if (infoPlist != null) ...['--macos-info-plist', infoPlist],
];

Map<String, String> distEnvironment(BuildConfig config, {String? sdkRoot}) => {
  'CONCORD_PRODUCT_NAME': config.productName,
  if (sdkRoot != null) ...{
    'SDKROOT': sdkRoot,
    'MACOSX_DEPLOYMENT_TARGET': macosDeploymentTarget,
  },
};

/// The dist build watches the plist's modification time when linking.
String writeInfoPlist(String rootDir, String bundleId) {
  final file = File(p.join(_cacheDir(rootDir), 'core-info.plist'));
  final content = coreInfoPlist(bundleId);
  if (!file.existsSync() || file.readAsStringSync() != content) {
    ensureDir(file.parent.path);
    file.writeAsStringSync(content, flush: true);
  }
  return file.path;
}

typedef DistArtifact = ({String file, String sha256});

class DistManifest {
  const DistManifest({
    required this.core,
    required this.library,
    required this.files,
    required this.directories,
  });

  final DistArtifact core;
  final DistArtifact library;
  final List<String> files;
  final List<String> directories;

  static DistManifest read(String path, {required String target}) {
    final file = File(path);
    if (!file.existsSync()) {
      throw BuildException('Concord dist did not produce $path');
    }
    final Object? json;
    try {
      json = jsonDecode(file.readAsStringSync());
    } on FormatException catch (error) {
      throw BuildException('$path is not JSON: ${error.message}');
    }
    if (json
        case {
          'schema': 1,
          'target': final String builtTarget,
          'core': {
            'file': final String coreFile,
            'sha256': final String coreSha,
          },
          'tsnet': {
            'file': final String libraryFile,
            'sha256': final String librarySha,
            'pinned': true,
          },
          'inputs': {
            'files': final List<Object?> files,
            'directories': final List<Object?> directories,
          },
        }
        when builtTarget == target &&
            isArtifactName(coreFile) &&
            isArtifactName(libraryFile) &&
            coreFile.toLowerCase() != libraryFile.toLowerCase() &&
            ![
              coreFile,
              libraryFile,
            ].any((name) => name.toLowerCase() == distManifestName) &&
            isSha256(coreSha) &&
            isSha256(librarySha) &&
            [
              ...files,
              ...directories,
            ].every((name) => name is String && p.isAbsolute(name))) {
      return DistManifest(
        core: (file: coreFile, sha256: coreSha),
        library: (file: libraryFile, sha256: librarySha),
        files: files.cast<String>(),
        directories: directories.cast<String>(),
      );
    }
    throw BuildException(
      '$path is not a pinned schema 1 dist manifest for $target',
    );
  }
}

/// A non-root Core sees other sockets on macOS 27 only under a dotted id.
String coreInfoPlist(String bundleId) {
  if (!RegExp(r'^[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+$').hasMatch(bundleId)) {
    throw BuildException(
      'core_bundle_id must be a reverse-DNS name with a dot: $bundleId',
    );
  }
  return '''
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
\t<key>CFBundleIdentifier</key>
\t<string>$bundleId</string>
</dict>
</plist>
''';
}
