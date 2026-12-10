import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:logging/logging.dart';
import 'package:path/path.dart' as p;

import 'error.dart';
import 'util.dart';

final _log = Logger('artifact_set');

const currentName = 'current';
const manifestName = 'manifest.json';

typedef ArtifactSource = ({String path, String? sha256});

/// Installers may already have read `current`, so published sets stay intact.
Future<String> publishSet(
  String dir,
  Map<String, ArtifactSource> files, {
  String? coreSha256,
}) async {
  if (coreSha256 != null && !isSha256(coreSha256)) {
    throw BuildException('Invalid Core SHA256: $coreSha256');
  }
  final names = files.keys.toList()..sort();
  final manifest = utf8.encode(
    '${jsonEncode({
      'coreSha256': ?coreSha256,
      'files': [...names, if (coreSha256 != null) manifestName]..sort(),
    })}\n',
  );
  final members = <String, ({String hash, String? mode})>{};
  final reserved = {manifestName, currentName};
  for (final name in names) {
    if (!isArtifactName(name) || !reserved.add(name.toLowerCase())) {
      throw BuildException('Invalid or duplicate artifact name: $name');
    }
    final source = files[name]!;
    if (FileSystemEntity.typeSync(source.path, followLinks: false) !=
        FileSystemEntityType.file) {
      throw BuildException('Missing artifact: ${source.path}');
    }
    final hash = await calcSha256(source.path);
    if (source.sha256 != null && hash != source.sha256) {
      throw BuildException(
        '${source.path} does not match its Concord dist SHA256. '
        'Clear the setup build cache and build again.',
      );
    }
    members[name] = (hash: hash, mode: _mode(source.path));
  }
  members[manifestName] = (
    hash: sha256.convert(manifest).toString(),
    mode: null,
  );
  final id = sha256
      .convert(
        utf8.encode(
          [
            for (final MapEntry(key: name, value: member) in members.entries)
              '$name ${member.hash} ${member.mode}',
          ].join('\n'),
        ),
      )
      .toString()
      .substring(0, 16);
  final set = Directory(p.join(dir, id));
  final type = FileSystemEntity.typeSync(set.path, followLinks: false);
  if (type == FileSystemEntityType.directory) {
    for (final MapEntry(key: name, value: member) in members.entries) {
      final path = p.join(set.path, name);
      if (FileSystemEntity.typeSync(path, followLinks: false) !=
              FileSystemEntityType.file ||
          (member.mode != null && member.mode != _mode(path)) ||
          member.hash != await calcSha256(path)) {
        throw BuildException(
          '$path is not what the set was published with; '
          'delete $dir and build again',
        );
      }
    }
  } else if (type == FileSystemEntityType.notFound) {
    ensureDir(dir);
    final partial = Directory(dir).createTempSync('.partial-');
    try {
      for (final name in names) {
        File(files[name]!.path).copySync(p.join(partial.path, name));
      }
      File(p.join(partial.path, manifestName)).writeAsBytesSync(manifest);
      partial.renameSync(set.path);
    } finally {
      if (partial.existsSync()) partial.deleteSync(recursive: true);
    }
  } else {
    throw BuildException('${set.path} is not a directory');
  }

  final current = File(p.join(dir, currentName));
  if (!current.existsSync() || current.readAsStringSync().trim() != id) {
    File(p.join(dir, '.$currentName'))
      ..writeAsStringSync('$id\n', flush: true)
      ..renameSync(current.path);
    _log.info('Published: ${set.path}');
  }
  return set.path;
}

String? _mode(String path) => Platform.isWindows
    ? null
    : (File(path).statSync().mode & 0x1ff).toRadixString(8);
