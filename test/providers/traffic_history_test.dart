import 'dart:convert';
import 'dart:io';

import 'package:fl_clash/core/api/core_api.dart';
import 'package:fl_clash/core/api/dto.dart';
import 'package:fl_clash/models/traffic_history.dart';
import 'package:fl_clash/providers/traffic_history.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

TrafficSample _sample(int upload, int download) =>
    TrafficSample(up: 0, down: 0, totalUp: upload, totalDown: download);

ConnectionInfo _connection(
  int id, {
  int bytes = 0,
  int start = 1,
  int upload = 0,
  String? process,
  int? uid,
  String? processPath,
}) => ConnectionInfo(
  id: id,
  start: start,
  network: 'tcp',
  sourceIp: '127.0.0.1',
  sourcePort: 1111,
  host: 'CDN.example.',
  destinationPort: 443,
  inboundType: 'mixed',
  process: process,
  uid: uid,
  processPath: processPath,
  chains: const ['Example node', 'Group'],
  rule: 'RuleSet',
  rulePayload: 'video',
  upload: upload,
  download: bytes,
);

void main() {
  late Directory dir;
  late DateTime now;
  late TrafficHistoryStore store;

  TrafficHistoryStore open() =>
      TrafficHistoryStore(directory: () async => dir, now: () => now);

  TrafficHistorySnapshot day({int offset = 0}) =>
      store.snapshot(TrafficHistoryPeriod.day, offset: offset);

  void sample(int up, int down, {bool onlyProxy = false}) =>
      store.recordSample(_sample(up, down), onlyProxy: onlyProxy);

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('flowcat-history-test-');
    now = DateTime(2026, 11, 19, 10);
    store = open();
    await store.refresh();
  });

  tearDown(() async {
    await store.flush();
    store.dispose();
    await dir.delete(recursive: true);
  });

  test('recording requires opt-in and starts from counter baselines', () async {
    sample(500, 2000);
    now = now.add(const Duration(seconds: 5));
    sample(700, 3000);
    expect(store.recording, isFalse);
    expect(day().total, 0);

    await store.setRecording(true);
    sample(700, 3000);
    sample(0, 1200, onlyProxy: true);
    now = now.add(const Duration(seconds: 5));
    sample(800, 3600);
    sample(60, 1600, onlyProxy: true);
    expect(day().upload, 100);
    expect(day().download, 600);
    expect(day().proxyTotal, 460);
    expect(day().directTotal, 240);
    expect(day().runtime, const Duration(seconds: 5));
    expect(day().points(hourly: true)[10].download, 600);

    now = now.add(const Duration(seconds: 5));
    sample(10, 20);
    now = now.add(const Duration(seconds: 5));
    sample(20, 50);
    expect(day().total, 740);

    store.endCapture();
    now = now.add(const Duration(hours: 2));
    sample(10000, 50000);
    expect(day().total, 740);
    expect(day().runtime, const Duration(seconds: 10));
    now = now.add(const Duration(minutes: 2));
    sample(20000, 60000);
    expect(day().total, 20740);
    expect(day().runtime, const Duration(minutes: 2, seconds: 10));
  });

  test('a paused capture attributes the gap delta and its runtime', () async {
    await store.setRecording(true);
    sample(100, 200);
    now = now.add(const Duration(seconds: 5));
    sample(150, 300);
    expect(day().total, 150);
    expect(day().runtime, const Duration(seconds: 5));

    store.pauseCapture();
    now = now.add(const Duration(minutes: 10));
    sample(1000, 2000);
    expect(day().total, 2700);
    expect(day().runtime, const Duration(minutes: 10, seconds: 5));
    expect(day().points(hourly: true)[10].download, 1800);

    now = now.add(const Duration(seconds: 5));
    sample(1100, 2200);
    expect(day().total, 3000);
    expect(day().runtime, const Duration(minutes: 10, seconds: 10));
  });

  test('disabling recording resets the baseline', () async {
    await store.setRecording(true);
    sample(100, 200);
    now = now.add(const Duration(seconds: 5));
    sample(150, 300);
    expect(day().total, 150);

    await store.setRecording(false);
    now = now.add(const Duration(minutes: 10));
    sample(1000, 2000);
    expect(day().total, 150);

    await store.setRecording(true);
    sample(1000, 2000);
    expect(day().total, 150);
    now = now.add(const Duration(seconds: 5));
    sample(1100, 2200);
    expect(day().total, 450);
    expect(day().runtime, const Duration(seconds: 10));
  });

  test('rule hit percentages sum to one hundred for a multi-day snapshot', () {
    final first = TrafficDay('2026-11-19')
      ..ruleHits = 8
      ..rules['RuleSet(cn_ip)'] = const TrafficRank(
        name: 'RuleSet(cn_ip)',
        upload: 0,
        download: 20000,
        hits: 5,
      )
      ..rules['Match'] = const TrafficRank(
        name: 'Match',
        upload: 0,
        download: 1000,
        hits: 2,
      )
      ..rules['RuleSet(telegram_ip)'] = const TrafficRank(
        name: 'RuleSet(telegram_ip)',
        upload: 0,
        download: 2700,
        hits: 1,
      );
    final second = TrafficDay('2026-11-20')
      ..ruleHits = 4
      ..rules['RuleSet(cn_ip)'] = const TrafficRank(
        name: 'RuleSet(cn_ip)',
        upload: 0,
        download: 9100,
        hits: 4,
      )
      ..rules['Match'] = const TrafficRank(
        name: 'Match',
        upload: 0,
        download: 800,
        hits: 2,
      );
    final snapshot = TrafficHistorySnapshot(
      start: DateTime.utc(2026, 11, 16),
      end: DateTime.utc(2026, 11, 20),
      days: [first, second],
    );
    final ranks = snapshot.ranks('rule', byHits: true);
    expect(snapshot.aggregatedRuleHits, 14);
    expect(snapshot.ruleHits, 12);
    expect(
      ranks.fold<int>(0, (sum, rank) => sum + rank.hits),
      snapshot.aggregatedRuleHits,
    );
    final percentage = ranks.fold<double>(
      0,
      (sum, rank) => sum + rank.hits * 100 / snapshot.aggregatedRuleHits,
    );
    expect(percentage, closeTo(100, 0.001));
  });

  test('rank shares use the attributed category total, not the day total', () {
    final day = TrafficDay('2026-11-19')
      ..upload = 1000
      ..download = 306700000
      ..domains['a.example'] = const TrafficRank(
        name: 'a.example',
        upload: 0,
        download: 20000,
        hits: 1,
      )
      ..domains['b.example'] = const TrafficRank(
        name: 'b.example',
        upload: 0,
        download: 10000,
        hits: 1,
      );
    final snapshot = TrafficHistorySnapshot(
      start: DateTime.utc(2026, 11, 19),
      end: DateTime.utc(2026, 11, 19),
      days: [day],
    );
    expect(snapshot.total, 306701000);
    expect(snapshot.attributedTotal('domain'), 30000);
    final ranks = snapshot.ranks('domain');
    expect(ranks.map((rank) => rank.name), ['a.example', 'b.example']);
    final shares = ranks
        .map((rank) => rank.total / snapshot.attributedTotal('domain'))
        .toList();
    expect(shares, [closeTo(2 / 3, 0.001), closeTo(1 / 3, 0.001)]);
    expect(
      shares.fold<double>(0, (sum, share) => sum + share),
      closeTo(1, 0.001),
    );
    expect(
      ranks
          .map((rank) => rank.total / snapshot.total)
          .every((share) => share < 0.001),
      isTrue,
    );
  });

  test('application ranks support old JSON and aggregate persisted days', () {
    final legacy = decodeTrafficDay(
      '2026-11-18',
      '{"up":3,"down":7,"domains":{"example":{"down":7}}}',
    );
    final current = decodeTrafficDay(
      '2026-11-19',
      '{"applications":{"Browser":{"up":10,"down":20,"hits":2}}}',
    );
    final restored = decodeTrafficDay('2026-11-20', jsonEncode(current));
    final snapshot = TrafficHistorySnapshot(
      start: DateTime.utc(2026, 11, 18),
      end: DateTime.utc(2026, 11, 20),
      days: [legacy, current, restored],
    );
    expect(legacy.applications, isEmpty);
    expect(legacy.upload + legacy.download, 10);
    final rank = snapshot.ranks('application', byHits: true).single;
    expect(rank.name, 'Browser');
    expect((rank.upload, rank.download, rank.hits), (20, 40, 4));
    expect(snapshot.attributedTotal('application'), 60);
  });

  test('application labels use metadata safely and survive reload', () async {
    final cases = <(String?, int?, String?, String)>[
      (' com.example.app ', 42, '/private/ignored', 'com.example.app'),
      (' ', 42, '/private/ignored', 'UID 42'),
      (null, 0, null, 'UID 0'),
      (null, null, r'C:\private\browser.exe', 'browser.exe'),
      (null, -1, '/private/browser', 'browser'),
      (r'C:\private\terminal.exe', null, null, 'terminal.exe'),
      (null, null, null, 'unknown'),
      (
        'https://private/app?token=secret',
        null,
        'file:///private/app',
        'unknown',
      ),
    ];
    final update = ConnectionsChanged(
      ConnectionDelta(
        opened: [
          for (final (id, (process, uid, path, _)) in cases.indexed)
            _connection(
              id,
              upload: 1,
              bytes: 2,
              process: process,
              uid: uid,
              processPath: path,
            ),
        ],
      ),
    );
    store.recordConnections(update);
    expect(day().ranks('application'), isEmpty);
    await store.setRecording(true);
    store.recordConnections(update);
    await store.flush();
    final persisted = await File(
      p.join(dir.path, '${trafficDayKey(now)}.json'),
    ).readAsString();
    expect(persisted, isNot(contains('private')));
    expect(persisted, isNot(contains('://')));
    expect(persisted, isNot(contains('token=')));
    store.dispose();
    store = open();
    await store.refresh();
    final ranks = day().ranks('application', byHits: true);
    expect(
      ranks.map((rank) => rank.name).toSet(),
      cases.map((c) => c.$4).toSet(),
    );
    expect(ranks.first.name, 'unknown');
    expect(
      (ranks.first.upload, ranks.first.download, ranks.first.hits),
      (2, 4, 2),
    );
    await store.clear();
    expect(day().ranks('application'), isEmpty);
  });

  test(
    'application recording and decoding retain the 128 rank bound',
    () async {
      await store.setRecording(true);
      store.recordConnections(
        ConnectionsChanged(
          ConnectionDelta(
            opened: [
              for (var id = 0; id <= trafficRankLimit; id++)
                _connection(id, bytes: id + 1, process: 'app.$id'),
            ],
          ),
        ),
      );
      final ranks = day().ranks('application', limit: trafficRankLimit + 1);
      expect(ranks, hasLength(trafficRankLimit));
      expect(ranks.first.name, 'app.$trafficRankLimit');
      expect(ranks.any((rank) => rank.name == 'app.0'), isFalse);
      final json =
          jsonDecode(jsonEncode(day().days.single)) as Map<String, dynamic>;
      final applications = json['applications'] as Map<String, dynamic>;
      applications['overflow'] = {'up': 1, 'down': 2, 'hits': 1};
      expect(
        TrafficDay.fromJson(trafficDayKey(now), json).applications,
        hasLength(trafficRankLimit),
      );
    },
  );

  test(
    'baselines existing connections and attributes new bytes once',
    () async {
      await store.setRecording(true);
      store.recordConnections(
        ConnectionsReset(
          ConnectionSnapshot([_connection(1, bytes: 1000, process: 'Browser')]),
        ),
        profile: 'Profile A',
      );
      store.recordConnections(
        ConnectionsChanged(
          ConnectionDelta(
            opened: [_connection(2, bytes: 20, process: 'Browser')],
            counters: const [
              ConnectionCounter(id: 1, upload: 10, download: 1050),
              ConnectionCounter(id: 2, upload: 5, download: 25),
            ],
            closed: const [2],
          ),
        ),
        profile: 'Profile B',
      );
      store.recordConnections(
        ConnectionsReset(
          ConnectionSnapshot([_connection(1, bytes: 1050, process: 'Other')]),
        ),
        profile: 'Profile C',
      );
      store.recordConnections(
        const ConnectionsChanged(
          ConnectionDelta(
            counters: [ConnectionCounter(id: 2, upload: 25, download: 75)],
          ),
        ),
      );
      final snapshot = day();
      expect(snapshot.ranks('domain').single.name, 'cdn.example');
      expect(snapshot.ranks('domain').single.total, 90);
      expect(snapshot.ranks('node').single.name, 'Example node');
      expect(snapshot.ranks('profile').map((item) => item.name), [
        'Profile A',
        'Profile B',
      ]);
      final rule = snapshot.ranks('rule', byHits: true).single;
      expect(rule.name, 'RuleSet(video)');
      expect(rule.ruleType, 'RuleSet');
      expect(rule.hits, 1);
      expect(snapshot.ruleHits, 1);
      const counter = ConnectionsChanged(
        ConnectionDelta(
          counters: [ConnectionCounter(id: 1, upload: 10, download: 1075)],
        ),
      );
      store.recordConnections(counter);
      store.recordConnections(counter);
      final application = day().ranks('application').single;
      expect(application.name, 'Browser');
      expect(
        (application.upload, application.download, application.hits),
        (15, 100, 1),
      );
      store.recordConnections(
        ConnectionsChanged(
          ConnectionDelta(
            opened: [
              _connection(1, start: 2, upload: 2, bytes: 3, process: 'Other'),
            ],
            counters: const [ConnectionCounter(id: 1, upload: 4, download: 7)],
          ),
        ),
      );
      final other = day().ranks('application').last;
      expect(other.name, 'Other');
      expect((other.upload, other.download, other.hits), (4, 7, 1));
    },
  );

  test('keeps counter baselines when updates arrive out of order', () async {
    await store.setRecording(true);
    store.recordConnections(
      ConnectionsChanged(ConnectionDelta(opened: [_connection(1)])),
    );
    void counters(int upload, int download) => store.recordConnections(
      ConnectionsChanged(
        ConnectionDelta(
          counters: [
            ConnectionCounter(id: 1, upload: upload, download: download),
          ],
        ),
      ),
    );
    (int, int) totals() {
      final rank = day().ranks('domain').single;
      return (rank.upload, rank.download);
    }

    counters(100, 200);
    counters(90, 220);
    expect(totals(), (100, 220));
    counters(120, 210);
    expect(totals(), (120, 220));
    counters(80, 180);
    counters(120, 240);
    counters(120, 240);
    expect(totals(), (120, 240));
    store.recordConnections(
      const ConnectionsChanged(
        ConnectionDelta(
          counters: [ConnectionCounter(id: 1, upload: 120, download: 240)],
          closed: [1],
        ),
      ),
    );
    expect(totals(), (120, 240));
  });

  test('persists daily totals and prunes expired local files', () async {
    final old = File(p.join(dir.path, '2026-08-01.json'));
    await old.writeAsString('{}');
    await store.setRecording(true);
    now = DateTime(2026, 11, 18, 23, 59, 58);
    sample(100, 100);
    now = now.add(const Duration(seconds: 5));
    sample(125, 150);
    expect(day(offset: 1).runtime, const Duration(seconds: 2));
    expect(day().runtime, const Duration(seconds: 3));
    expect(day().total, 75);
    expect(day().points(hourly: true).first.download, 50);
    await store.flush();
    expect(await old.exists(), isFalse);
    store.dispose();
    store = open();
    await store.refresh();
    expect(store.recording, isTrue);
    expect(store.runtime, const Duration(seconds: 5));
    expect(day().download, 50);
    final week = store.snapshot(TrafficHistoryPeriod.week);
    expect(week.start, DateTime.utc(2026, 11, 16));
    expect(week.end, DateTime.utc(2026, 11, 19));
    expect(week.points(hourly: false).map((point) => point.download), [
      0,
      0,
      0,
      50,
    ]);
    final month = store.snapshot(TrafficHistoryPeriod.month, offset: 1);
    expect(month.points(hourly: false).length, 31);
  });

  test('clear discards old samples and keeps the recording setting', () async {
    await store.setRecording(true);
    sample(100, 200);
    now = now.add(const Duration(seconds: 5));
    sample(300, 500);
    final pendingWrite = store.flush();
    await store.clear();
    await pendingWrite;
    expect(store.recording, isTrue);
    expect(store.earliest, isNull);
    expect(day().runtime, Duration.zero);
    now = now.add(const Duration(seconds: 5));
    sample(500, 900);
    expect(day().total, 0);
    now = now.add(const Duration(seconds: 5));
    sample(510, 915);
    expect(day().total, 25);
    await store.setRecording(false);
    store.dispose();
    store = open();
    await store.refresh();
    expect(store.recording, isFalse);
    expect(day().total, 25);
    await store.clear();
    expect(await dir.list().toList(), isEmpty);
  });
}
