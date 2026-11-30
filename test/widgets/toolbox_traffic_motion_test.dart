import 'dart:io';

import 'package:fl_clash/core/api/core_api.dart' show ConnectionsChanged;
import 'package:fl_clash/core/api/dto.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/providers/traffic_history.dart';
import 'package:fl_clash/state.dart';
import 'package:fl_clash/views/network_diagnostics_traffic.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';

import '../helpers/test_app.dart';

const _rank = ValueKey('diagnostics-rank-application-Alpha');

Future<({TrafficHistoryStore store, ProviderContainer container})> _fixture(
  WidgetTester tester,
) async {
  final directory = Directory.systemTemp.createTempSync('toolbox-rank-motion-');
  final store = (await tester.runAsync(() async {
    final store = TrafficHistoryStore(directory: () async => directory);
    await store.setRecording(true);
    return store;
  }))!;
  final container = ProviderContainer(
    overrides: [
      trafficHistoryProvider.overrideWithValue(store),
      appVisibleProvider.overrideWithBuild((_, _) => true),
    ],
  );
  globalState.container = container;
  store.recordConnections(
    ConnectionsChanged(
      ConnectionDelta(
        opened: [
          for (final (id, process, download) in [
            (1, 'Alpha', 300),
            (2, 'Beta', 100),
          ])
            ConnectionInfo(
              id: id,
              start: 1,
              network: 'tcp',
              sourceIp: '127.0.0.1',
              sourcePort: 1000 + id,
              destinationPort: 443,
              host: 'example.test',
              inboundType: 'mixed',
              process: process,
              chains: const [],
              rule: '',
              rulePayload: '',
              upload: 0,
              download: download,
            ),
        ],
      ),
    ),
  );
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(store.flush);
    container.dispose();
    store.dispose();
    await tester.runAsync(() => directory.delete(recursive: true));
  });
  return (store: store, container: container);
}

Future<void> _pump(
  WidgetTester tester,
  ProviderContainer container, {
  bool reducedMotion = false,
  bool tickers = true,
}) => tester.pumpWidget(
  UncontrolledProviderScope(
    container: container,
    child: TestApp(
      includeNavigatorKey: false,
      locale: const Locale('en'),
      homeBuilder: (child) => MediaQuery(
        data: MediaQueryData(
          size: const Size(800, 600),
          disableAnimations: reducedMotion,
        ),
        child: TickerMode(
          enabled: tickers,
          child: Center(
            child: SizedBox(
              width: 360,
              child: SingleChildScrollView(child: child),
            ),
          ),
        ),
      ),
      child: const DiagnosticTrafficPane(),
    ),
  ),
);

Finder _fill() => find.descendant(
  of: find.descendant(
    of: find.byKey(_rank),
    matching: find.byType(FractionallySizedBox),
  ),
  matching: find.byType(ColoredBox),
);

double _share(WidgetTester tester) {
  final track = find.descendant(
    of: find.byKey(_rank),
    matching: find.byType(ClipPath),
  );
  return tester.getSize(_fill()).width / tester.getSize(track).width;
}

Future<void> _update(
  WidgetTester tester,
  TrafficHistoryStore store,
  int id,
  int download,
) async {
  store.recordConnections(
    ConnectionsChanged(
      ConnectionDelta(
        counters: [ConnectionCounter(id: id, upload: 0, download: download)],
      ),
    ),
  );
  await tester.pump(const Duration(seconds: 2));
  await tester.pump();
}

void main() {
  setUpAll(() => initializeDateFormatting('en'));

  testWidgets('traffic rank fills from zero and keeps its paint child stable', (
    tester,
  ) async {
    final fixture = await _fixture(tester);
    await _pump(tester, fixture.container);
    expect(_share(tester), 0);
    final fill = tester.widget<ColoredBox>(_fill());
    final row = tester.element(find.byKey(_rank));
    await tester.pump(const Duration(milliseconds: 100));
    expect(_share(tester), inExclusiveRange(0, .75));
    expect(tester.widget<ColoredBox>(_fill()), same(fill));
    expect(tester.element(find.byKey(_rank)), same(row));
    await tester.pump(const Duration(milliseconds: 200));
    expect(_share(tester), closeTo(.75, .000001));
    expect(tester.takeException(), isNull);
  });

  for (final policy in ['reduced motion', 'ticker mode']) {
    testWidgets(
      'traffic rank $policy snaps updates without replay or remount',
      (tester) async {
        final fixture = await _fixture(tester);
        Future<void> pump({bool enabled = true}) => _pump(
          tester,
          fixture.container,
          reducedMotion: !enabled && policy == 'reduced motion',
          tickers: enabled || policy != 'ticker mode',
        );

        await pump();
        await tester.pump(const Duration(milliseconds: 300));
        await _update(tester, fixture.store, 2, 300);
        await tester.pump(const Duration(milliseconds: 75));
        expect(_share(tester), inExclusiveRange(.5, .75));
        final row = tester.element(find.byKey(_rank));
        final fill = tester.element(_fill());
        await pump(enabled: false);
        expect(_share(tester), closeTo(.5, .000001));
        expect(tester.element(find.byKey(_rank)), same(row));
        expect(tester.element(_fill()), same(fill));
        await _update(tester, fixture.store, 1, 900);
        expect(_share(tester), closeTo(.75, .000001));
        await pump();
        expect(_share(tester), closeTo(.75, .000001));
        await tester.pump(const Duration(milliseconds: 40));
        expect(_share(tester), closeTo(.75, .000001));
        expect(tester.element(_fill()), same(fill));
        await _update(tester, fixture.store, 1, 2100);
        await tester.pump(const Duration(milliseconds: 80));
        expect(_share(tester), inExclusiveRange(.75, .875));
        await tester.pump(const Duration(milliseconds: 250));
        expect(_share(tester), closeTo(.875, .000001));
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'traffic rank initially disabled by $policy renders latest data',
      (tester) async {
        final fixture = await _fixture(tester);
        await _pump(
          tester,
          fixture.container,
          reducedMotion: policy == 'reduced motion',
          tickers: policy != 'ticker mode',
        );
        expect(_share(tester), closeTo(.75, .000001));
        await _update(tester, fixture.store, 2, 300);
        expect(_share(tester), closeTo(.5, .000001));
        await _pump(tester, fixture.container);
        await tester.pump(const Duration(milliseconds: 40));
        expect(_share(tester), closeTo(.5, .000001));
        expect(tester.takeException(), isNull);
      },
    );
  }
}
