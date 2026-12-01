import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/models/models.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../helpers/app_paths.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late Directory home;
  late Directory temporary;
  late Future<Directory> Function() supportDirectory;
  late Future<Directory> Function() temporaryDirectory;

  setUpAll(() async {
    tempDir = Directory.systemTemp.createTempSync('profile_save_test');
    await useAppPaths(tempDir);
    supportDirectory = AppPath.supportDirectory;
    temporaryDirectory = AppPath.temporaryDirectory;
    home = await Directory(p.join(tempDir.path, 'support')).create();
    temporary = await Directory(p.join(tempDir.path, 'temporary')).create();
    AppPath.supportDirectory = () async => home;
    AppPath.temporaryDirectory = () async => temporary;
    await appPath.rebind();
  });

  tearDownAll(() async {
    AppPath.supportDirectory = supportDirectory;
    AppPath.temporaryDirectory = temporaryDirectory;
    await appPath.rebind();
    try {
      tempDir.deleteSync(recursive: true);
    } catch (_) {}
  });

  group('Profile.saveFile', () {
    // EditProfileView relies on this throwing rather than silently
    // succeeding, so a caller-level try/catch can surface the failure.
    test('rejects an invalid config without touching the saved file', () async {
      final profile = Profile.normal(label: 'p');
      final bytes = Uint8List.fromList(utf8.encode('bad: ['));
      final savedFile = await profile.file;
      await savedFile.writeAsString('saved: true');
      String? validated;

      await expectLater(
        profile.saveFile(
          bytes,
          validate: (path, _) async {
            validated = path;
            expect(p.isWithin(home.path, path), isTrue);
            expect(p.isWithin(temporary.path, path), isFalse);
            expect(await File(path).readAsBytes(), bytes);
            return 'invalid config';
          },
        ),
        throwsA(
          isA<MessageException>().having(
            (e) => e.message,
            'message',
            'invalid config',
          ),
        ),
      );

      expect(await savedFile.readAsString(), 'saved: true');
      expect(await File(validated!).exists(), isFalse);
    });

    test('copies validated bytes and stamps the update time', () async {
      final profile = Profile.normal(label: 'p');
      final bytes = Uint8List.fromList(utf8.encode('proxies: []'));
      String? validated;

      final saved = await profile.saveFile(
        bytes,
        validate: (path, _) async {
          validated = path;
          expect(p.isWithin(home.path, path), isTrue);
          expect(p.isWithin(temporary.path, path), isFalse);
          expect(await File(path).readAsBytes(), bytes);
          return null;
        },
      );

      expect(saved.lastUpdateDate, isNotNull);
      final savedFile = await profile.file;
      expect(await savedFile.readAsString(), 'proxies: []');
      expect(await File(validated!).exists(), isFalse);
    });

    test('copies the staged config rewritten by validation', () async {
      final profile = Profile.normal(label: 'p');
      final savedFile = await profile.file;
      await savedFile.writeAsString('saved: true');
      String? validated;

      await profile.saveFile(
        Uint8List.fromList(utf8.encode('ss://example')),
        validate: (path, _) async {
          validated = path;
          expect(p.isWithin(home.path, path), isTrue);
          expect(await File(path).readAsString(), 'ss://example');
          expect(await savedFile.readAsString(), 'saved: true');
          await File(path).writeAsString('proxies: []');
          return null;
        },
      );

      expect(await savedFile.readAsString(), 'proxies: []');
      expect(await File(validated!).exists(), isFalse);
    });

    test('keeps saved bytes and cleans staging on exception', () async {
      final profile = Profile.normal(label: 'p');
      final savedFile = await profile.file;
      await savedFile.writeAsString('saved: true');
      final error = StateError('validation failed');
      String? validated;

      await expectLater(
        profile.saveFile(
          Uint8List.fromList(utf8.encode('proxies: []')),
          validate: (path, _) async {
            validated = path;
            expect(p.isWithin(home.path, path), isTrue);
            await File(path).writeAsString('rewritten: true');
            throw error;
          },
        ),
        throwsA(same(error)),
      );

      expect(await savedFile.readAsString(), 'saved: true');
      expect(await File(validated!).exists(), isFalse);
    });

    test('validates with the profile age key', () async {
      final profile = Profile.normal(
        label: 'p',
      ).copyWith(ageSecretKey: 'AGE-SECRET-KEY-1A');
      final bytes = Uint8List.fromList(utf8.encode('proxies: []'));
      String? ageSecretKey;

      await profile.saveFile(
        bytes,
        validate: (_, key) async {
          ageSecretKey = key;
          return null;
        },
      );

      expect(ageSecretKey, 'AGE-SECRET-KEY-1A');
    });
  });
}
