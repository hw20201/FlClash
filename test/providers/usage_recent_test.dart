import 'package:clock/clock.dart' show Clock, withClock;
import 'package:drift/native.dart';
import 'package:fl_clash/database/usage.dart';
import 'package:fl_clash/models/usage_period.dart';
import 'package:fl_clash/providers/usage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:riverpod/riverpod.dart';

class _CountingUsageDatabase extends UsageDatabase {
  _CountingUsageDatabase() : super(NativeDatabase.memory());

  final reads = <(int, int)>[];

  @override
  Future<Map<int, UsageSum>> days(int from, int to) {
    reads.add((from, to));
    return super.days(from, to);
  }
}

Future<void> _until(WidgetTester tester, bool Function() holds) async {
  for (var turn = 0; !holds(); turn++) {
    if (turn == 100) {
      fail('the expected state never came');
    }
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('today rolls over without another database write', (
    tester,
  ) async {
    final database = _CountingUsageDatabase();
    final previousDatabase = usageDatabase;
    usageDatabase = database;

    final start = DateTime(2026, 12, 9, 23, 59, 59);
    var now = start;
    final sampleTime = DateTime(start.year, start.month, start.day, 12);
    await tester.runAsync(
      () => database.ingest(1, [
        UsageSample(
          slot: sampleTime.toUtc(),
          app: 'browser',
          domain: 'example.test',
          host: 'a.example.test',
          node: 'HK',
          direct: false,
          up: 17,
          down: 23,
        ),
      ]),
    );

    final container = ProviderContainer();
    AsyncValue<UsageRecent>? latest;
    final subscription = withClock(Clock(() => now), () {
      return container.listen(
        usageRecentProvider,
        (_, next) => latest = next,
        fireImmediately: true,
      );
    });
    addTearDown(() async {
      subscription.close();
      container.dispose();
      await database.close();
      usageDatabase = previousDatabase;
    });

    await _until(tester, () => latest?.hasValue ?? false);
    final yesterday = latest!.requireValue;
    final tomorrow = DateTime(start.year, start.month, start.day + 1);

    expect(yesterday.today, DateTime(start.year, start.month, start.day));
    expect(yesterday.days.last, const UsageSum(proxyUp: 17, proxyDown: 23));
    expect(database.reads, [
      (usageDay(DateTime(2026, 12, 3)), usageDay(start)),
    ]);

    now = tomorrow;
    await tester.pump(const Duration(seconds: 1));
    await _until(
      tester,
      () => latest?.hasValue == true && latest!.requireValue.today == tomorrow,
    );

    final today = latest!.requireValue;
    expect(today.days[5], const UsageSum(proxyUp: 17, proxyDown: 23));
    expect(today.days.last, const UsageSum());
    expect(database.reads, [
      (usageDay(DateTime(2026, 12, 3)), usageDay(start)),
      (usageDay(DateTime(2026, 12, 4)), usageDay(tomorrow)),
    ]);
  });

  testWidgets('reopening statistics keeps the next midnight refresh', (
    tester,
  ) async {
    final database = _CountingUsageDatabase();
    final previousDatabase = usageDatabase;
    usageDatabase = database;
    final container = ProviderContainer();
    var now = DateTime(2026, 12, 9, 23, 59, 59);
    final tomorrow = DateTime(2026, 12, 10);
    AsyncValue<UsageRecent>? latest;

    ProviderSubscription<AsyncValue<UsageRecent>> watch() =>
        withClock(Clock(() => now), () {
          return container.listen(
            usageRecentProvider,
            (_, next) => latest = next,
            fireImmediately: true,
          );
        });

    var subscription = watch();
    addTearDown(() async {
      subscription.close();
      container.dispose();
      await database.close();
      usageDatabase = previousDatabase;
    });
    await _until(tester, () => latest?.hasValue ?? false);

    subscription.close();
    subscription = watch();
    await tester.pump();
    now = tomorrow;
    await tester.pump(const Duration(seconds: 1));
    await _until(
      tester,
      () => latest?.hasValue == true && latest!.requireValue.today == tomorrow,
    );

    expect(latest!.requireValue.days, everyElement(const UsageSum()));
  });
}
