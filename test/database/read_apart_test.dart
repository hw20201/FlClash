import 'dart:async';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:fl_clash/database/database.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';
import 'package:flutter_test/flutter_test.dart';

Future<List<Rule>> _readGlobalRules(Database db) =>
    db.rulesDao.queryGlobalRules().get();

Future<List<ProxyGroup>> Function(Database) _readGroups(int profileId) =>
    (db) => db.proxyGroupsDao.query(profileId).get();

Rule _rule(int id) => Rule(
  id: id,
  ruleAction: RuleAction.DOMAIN,
  content: '$id.example.com',
  ruleTarget: 'DIRECT',
);

void main() {
  test(
    'readApart falls back to the same isolate for in-memory databases',
    () async {
      final db = Database(NativeDatabase.memory());
      addTearDown(db.close);

      const rule = Rule(
        id: 1,
        ruleAction: RuleAction.DOMAIN,
        content: 'example.com',
        ruleTarget: 'DIRECT',
      );
      await db.rulesDao.putRule(rule);

      final loaded = await db.readApart(_readGlobalRules);
      expect(loaded, [rule]);
    },
  );

  test(
    'readApart and watchApart read file-backed WAL databases off-isolate',
    () async {
      final dir = await Directory.systemTemp.createTemp('flclash_read_apart_');
      addTearDown(() => dir.delete(recursive: true));
      final file = File('${dir.path}/test.sqlite');
      final db = Database.onFile(file);
      addTearDown(db.close);

      final mode = await db.customSelect('PRAGMA journal_mode').getSingle();
      expect(mode.data.values.first.toString().toLowerCase(), 'wal');

      const firstRule = Rule(
        id: 10,
        ruleAction: RuleAction.DOMAIN,
        content: 'a.example.com',
        ruleTarget: 'DIRECT',
      );
      await db.rulesDao.putRule(firstRule);

      final readOnce = await db.readApart(_readGlobalRules);
      expect(readOnce, [firstRule]);

      final emissions = <List<Rule>>[];
      final firstArrived = Completer<void>();
      final secondArrived = Completer<void>();
      final sub = db.watchApart([db.rules], _readGlobalRules).listen((rows) {
        emissions.add(rows);
        if (!firstArrived.isCompleted) {
          firstArrived.complete();
        }
        if (rows.length == 2 && !secondArrived.isCompleted) {
          secondArrived.complete();
        }
      });
      addTearDown(sub.cancel);

      await firstArrived.future.timeout(const Duration(seconds: 5));
      expect(emissions.last, [firstRule]);

      const secondRule = Rule(
        id: 11,
        ruleAction: RuleAction.DOMAIN,
        content: 'b.example.com',
        ruleTarget: 'REJECT',
      );
      await db.rulesDao.putRule(secondRule);
      await secondArrived.future.timeout(const Duration(seconds: 5));

      expect(emissions.last.map((r) => r.id).toSet(), {10, 11});
    },
  );

  test(
    'readApart maps proxy groups with JSON definitions on file DB',
    () async {
      final dir = await Directory.systemTemp.createTemp(
        'flclash_groups_apart_',
      );
      addTearDown(() => dir.delete(recursive: true));
      final file = File('${dir.path}/test.sqlite');
      final db = Database.onFile(file);
      addTearDown(db.close);

      await db.profiles.put(
        const Profile(
          id: 7,
          label: 'Custom',
          type: ProfileType.custom,
          autoUpdateDuration: Duration.zero,
        ).toCompanion(),
      );
      const group = ProxyGroup(
        id: 42,
        profileId: 7,
        name: 'Auto',
        type: GroupType.URLTest,
        proxies: ['NodeA', 'NodeB'],
        url: 'https://www.gstatic.com/generate_204',
        interval: 300,
      );
      await db.proxyGroups.put(group.toCompanion(7));

      final loaded = await db.readApart(_readGroups(7));
      expect(loaded, [group]);
    },
  );

  test('watchApart drops a read that a later change overtook', () async {
    final db = Database(NativeDatabase.memory());
    addTearDown(db.close);
    await db.rulesDao.putRule(_rule(1));

    final firstArrived = Completer<void>();
    final secondRead = Completer<void>();
    final release = Completer<void>();
    var reads = 0;
    Future<List<Rule>> read(Database db) async {
      final rows = await _readGlobalRules(db);
      if (++reads == 2) {
        secondRead.complete();
        await release.future;
      }
      return rows;
    }

    final emitted = <Set<int>>[];
    final all = Completer<void>();
    final sub = db.watchApart([db.rules], read).listen((rows) {
      emitted.add({for (final rule in rows) rule.id});
      if (!firstArrived.isCompleted) {
        firstArrived.complete();
      }
      if (rows.length == 3 && !all.isCompleted) {
        all.complete();
      }
    });
    addTearDown(sub.cancel);
    addTearDown(() {
      if (!release.isCompleted) release.complete();
    });
    await firstArrived.future.timeout(const Duration(seconds: 5));

    await db.rulesDao.putRule(_rule(2));
    await secondRead.future.timeout(const Duration(seconds: 5));
    final thirdWriteSeen = db.tableUpdates().first;
    await db.rulesDao.putRule(_rule(3));
    await thirdWriteSeen.timeout(const Duration(seconds: 5));
    release.complete();
    await all.future.timeout(const Duration(seconds: 5));

    expect(emitted, [
      {1},
      {1, 2, 3},
    ]);
  });
}
