import 'dart:io';

import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/core/api/core_api.dart' show ConnectionsChanged;
import 'package:fl_clash/core/api/dto.dart';
import 'package:fl_clash/core/state_sync.dart';
import 'package:fl_clash/enum/enum.dart' show GroupType;
import 'package:fl_clash/features/dns_lookup/controller.dart'
    show DnsLookupPhase;
import 'package:fl_clash/features/network_toolbox/decorations.dart';
import 'package:fl_clash/features/network_toolbox/module_card.dart';
import 'package:fl_clash/features/network_toolbox/motion.dart';
import 'package:fl_clash/features/network_toolbox/summaries.dart';
import 'package:fl_clash/models/common.dart' show TrafficShowExt;
import 'package:fl_clash/models/config.dart' show AppSettingProps;
import 'package:fl_clash/models/models.dart' show Group, Profile, Proxy;
import 'package:fl_clash/models/network_diagnostics.dart';
import 'package:fl_clash/models/toolbox_layout.dart';
import 'package:fl_clash/models/traffic_history.dart' show TrafficHistoryPeriod;
import 'package:fl_clash/providers/network_diagnostics.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/providers/routed_probe.dart';
import 'package:fl_clash/providers/toolbox_dns_summary.dart';
import 'package:fl_clash/providers/toolbox_tool_summary.dart';
import 'package:fl_clash/providers/traffic_history.dart';
import 'package:fl_clash/state.dart';
import 'package:fl_clash/ui/ui.dart';
import 'package:fl_clash/views/dns_lookup.dart';
import 'package:fl_clash/views/exit_ip.dart';
import 'package:fl_clash/views/iperf3.dart';
import 'package:fl_clash/views/local_ping.dart';
import 'package:fl_clash/views/mrs_lookup.dart';
import 'package:fl_clash/views/nat_detection.dart';
import 'package:fl_clash/views/network_diagnostics.dart';
import 'package:fl_clash/views/network_toolbox.dart';
import 'package:fl_clash/views/observed_dns.dart';
import 'package:fl_clash/views/route_trace.dart';
import 'package:fl_clash/views/speed_test.dart';
import 'package:fl_clash/views/traffic_statistics.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';

import '../helpers/test_app.dart';

const _liveRoute = RouteState(
  coreEpoch: 2,
  routeVersion: 5,
  hostEpoch: 1,
  proxied: true,
  synced: true,
  live: true,
);
const _profile = Profile(
  id: 101,
  label: 'Fixture profile',
  autoUpdateDuration: Duration(days: 1),
);
const _group = Group(
  name: 'Fixture selector',
  type: GroupType.Selector,
  hidden: false,
  now: 'Fixture node',
  testUrl: 'https://latency.example.test/generate_204',
  all: [Proxy(name: 'Fixture node', type: 'Direct')],
);

class _FixtureRoutes extends RouteTracker {
  _FixtureRoutes(this.initial);

  final RouteState initial;

  @override
  RouteState build() => initial;

  @override
  void attach() {}

  @override
  void detach() {}

  void pick() => state = state.copyWith(picks: state.picks + 1);
}

class _FixtureVisibility extends AppVisible {
  @override
  bool build() => true;
}

class _FixtureDiagnostics extends NetworkDiagnostics {
  _FixtureDiagnostics(this.initial);

  final RoutedProbeState<DiagnosticFamily, DiagnosticExit> initial;
  final watches = <DiagnosticFamily>[];
  var refreshes = 0;

  @override
  RoutedProbeState<DiagnosticFamily, DiagnosticExit> build() => initial;

  @override
  void watch(DiagnosticFamily target) => watches.add(target);

  @override
  void unwatch(DiagnosticFamily target) {}

  @override
  void refresh(Iterable<DiagnosticFamily> targets) => refreshes++;
}

RoutedProbeState<DiagnosticFamily, DiagnosticExit> _diagnosticsWithExits() {
  final stamp = RouteStamp(
    coreEpoch: _liveRoute.coreEpoch,
    routeVersion: _liveRoute.routeVersion,
    hostEpoch: _liveRoute.hostEpoch,
    proxied: _liveRoute.proxied,
    picks: _liveRoute.picks,
  );
  return RoutedProbeState({
    for (final family in DiagnosticFamily.values)
      family: ProbeEntry(
        phase: ProbePhase.fresh,
        stamp: stamp,
        value: DiagnosticExit(
          family: family,
          address: family == DiagnosticFamily.ipv4
              ? '192.0.2.42'
              : '2001:0db8:1234:5678:9abc:def0:1234:5678',
          source: 'https://ip.example.test',
          checkedAt: DateTime(2026, 11, 28, 12, 30),
        ),
      ),
  });
}

typedef _ToolboxFixture = ({
  ProviderContainer container,
  GlobalKey<NavigatorState> innerNavigator,
  _FixtureDiagnostics diagnostics,
  TrafficHistoryStore traffic,
  void Function() pickRoute,
  void Function(bool) setReducedMotion,
  void Function(bool) setTickersEnabled,
  ModalRoute<dynamic>? Function() rootRoute,
});

void _size(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Future<TrafficHistoryStore> _trafficStore(
  WidgetTester tester, {
  bool seed = false,
  String? application,
}) async {
  final directory = (await tester.runAsync(
    () => Directory.systemTemp.createTemp('flowcat-toolbox-traffic-'),
  ))!;
  var now = DateTime(2026, 11, 28, 12, 30);
  final store = (await tester.runAsync(() async {
    final store = TrafficHistoryStore(
      directory: () async => directory,
      now: () => now,
    );
    await store.refresh();
    if (seed) {
      await store.setRecording(true);
      store.recordSample(
        const TrafficSample(up: 0, down: 0, totalUp: 0, totalDown: 0),
        onlyProxy: false,
      );
      now = now.add(const Duration(seconds: 5));
      store.recordSample(
        const TrafficSample(
          up: 0,
          down: 0,
          totalUp: 1048576,
          totalDown: 7340032,
        ),
        onlyProxy: false,
      );
      if (application != null) {
        store.recordConnections(
          ConnectionsChanged(
            ConnectionDelta(
              opened: [
                ConnectionInfo(
                  id: 1,
                  start: 1,
                  network: 'tcp',
                  sourceIp: '127.0.0.1',
                  sourcePort: 10001,
                  destinationPort: 443,
                  host: 'fixture.example.test',
                  process: application,
                  inboundType: 'mixed',
                  chains: const ['Fixture node'],
                  rule: 'DOMAIN',
                  upload: 4096,
                  download: 8192,
                ),
              ],
            ),
          ),
          profile: _profile.label,
        );
      }
      await store.flush();
    }
    return store;
  }))!;
  addTearDown(() async {
    await tester.runAsync(() async {
      await store.flush();
      store.dispose();
      await directory.delete(recursive: true);
    });
  });
  return store;
}

Future<_ToolboxFixture> _pumpToolbox(
  WidgetTester tester, {
  Size size = const Size(390, 844),
  double textScale = 1,
  bool disableAnimations = false,
  bool tickersInitiallyEnabled = true,
  bool settle = true,
  TextDirection direction = TextDirection.ltr,
  TrafficHistoryStore? traffic,
  AppSettingProps? settings,
  RoutedProbeState<DiagnosticFamily, DiagnosticExit>? diagnosticsState,
}) async {
  _size(tester, size);
  final routes = _FixtureRoutes(_liveRoute);
  final diagnostics = _FixtureDiagnostics(
    diagnosticsState ?? const RoutedProbeState(),
  );
  final innerNavigator = GlobalKey<NavigatorState>();
  final reducedMotion = ValueNotifier(disableAnimations);
  final tickersEnabled = ValueNotifier(tickersInitiallyEnabled);
  final trafficStore = traffic ?? await _trafficStore(tester);
  final initialSettings =
      settings ??
      AppSettingProps(toolboxLayoutJson: ToolboxLayout.defaults().encode());
  ModalRoute<dynamic>? root;
  final container = ProviderContainer(
    overrides: [
      routeTrackerProvider.overrideWith(() => routes),
      appVisibleProvider.overrideWith(() => _FixtureVisibility()),
      appSettingProvider.overrideWithBuild((_, _) => initialSettings),
      currentProfileProvider.overrideWithValue(_profile),
      profilesProvider.overrideWithValue([_profile]),
      groupsProvider.overrideWithBuild((_, _) => const [_group]),
      coreStateSyncProvider.overrideWithValue(
        CoreStateSync()..applyEnded(_profile.id),
      ),
      networkDiagnosticsProvider.overrideWith(() => diagnostics),
      trafficHistoryProvider.overrideWithValue(trafficStore),
    ],
  );
  globalState.container = container;
  container.read(viewSizeProvider.notifier).update((_) => size);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: TestApp(
        locale: const Locale('en'),
        theme: ThemeData(
          platform: size.width < 680
              ? TargetPlatform.android
              : TargetPlatform.linux,
          fontFamily: 'ToolboxFixture',
        ),
        themeMode: ThemeMode.light,
        homeBuilder: (child) => Builder(
          builder: (context) {
            root = ModalRoute.of(context);
            return ValueListenableBuilder(
              valueListenable: reducedMotion,
              builder: (context, disabled, navigator) => MediaQuery(
                data: MediaQueryData(
                  size: size,
                  textScaler: TextScaler.linear(textScale),
                  disableAnimations: disabled,
                ),
                child: Directionality(
                  textDirection: direction,
                  child: ValueListenableBuilder(
                    valueListenable: tickersEnabled,
                    builder: (context, enabled, child) =>
                        TickerMode(enabled: enabled, child: child!),
                    child: navigator,
                  ),
                ),
              ),
              child: Navigator(
                key: innerNavigator,
                onGenerateRoute: (settings) => PageRouteBuilder<void>(
                  settings: settings,
                  pageBuilder: (_, _, _) => child,
                ),
              ),
            );
          },
        ),
        child: const NetworkToolboxView(),
      ),
    ),
  );
  if (settle) await tester.pumpAndSettle();
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
    container.dispose();
    reducedMotion.dispose();
    tickersEnabled.dispose();
  });
  return (
    container: container,
    innerNavigator: innerNavigator,
    diagnostics: diagnostics,
    traffic: trafficStore,
    pickRoute: routes.pick,
    setReducedMotion: (value) => reducedMotion.value = value,
    setTickersEnabled: (value) => tickersEnabled.value = value,
    rootRoute: () => root,
  );
}

Finder _byKey(String key) => find.byKey(ValueKey(key));

Finder _resizeHandle(ToolboxModuleId module) =>
    _byKey('toolbox-resize-handle-${module.id}');

Finder _watermark(ToolboxModuleId module) =>
    _byKey('toolbox-watermark-${module.id}');

typedef _WatermarkFrame = ({Rect bounds, Offset translation, Offset scale});

_WatermarkFrame _watermarkFrame(WidgetTester tester, ToolboxModuleId module) {
  final artwork = _watermark(module);
  final bounds = tester.getRect(artwork);
  final canvas = TestRecordingCanvas();
  tester.widget<CustomPaint>(artwork).painter!.paint(canvas, bounds.size);
  final calls = canvas.invocations.map((recorded) => recorded.invocation);
  Offset point(Symbol operation) {
    final args = calls
        .singleWhere((call) => call.memberName == operation)
        .positionalArguments;
    return Offset(args[0] as double, args[1] as double);
  }

  expect(calls.where((call) => call.memberName == #drawPath), hasLength(1));
  return (bounds: bounds, translation: point(#translate), scale: point(#scale));
}

void _expectCorner(
  _WatermarkFrame frame,
  _WatermarkFrame original, {
  required bool bottom,
}) {
  double fromRight(_WatermarkFrame f) =>
      (f.bounds.width - f.translation.dx) / f.scale.dx;
  double fromVerticalEdge(_WatermarkFrame f) =>
      ((bottom ? f.bounds.height : 0.0) - f.translation.dy) / f.scale.dy;

  expect(frame.scale.dx, greaterThan(0));
  expect(frame.scale.dy, closeTo(frame.scale.dx, .001));
  expect(fromRight(frame), closeTo(fromRight(original), .01));
  expect(fromVerticalEdge(frame), closeTo(fromVerticalEdge(original), .01));
}

String _savedJson(_ToolboxFixture fixture) =>
    fixture.container.read(appSettingProvider).toolboxLayoutJson;

List<String> _recordLayoutWrites(_ToolboxFixture fixture) {
  final writes = <String>[];
  final subscription = fixture.container.listen(
    appSettingProvider,
    (_, next) => writes.add(next.toolboxLayoutJson),
  );
  addTearDown(subscription.close);
  return writes;
}

ScrollableState _toolboxScroller(WidgetTester tester) =>
    tester.state<ScrollableState>(
      find
          .descendant(
            of: _byKey('network-toolbox-list'),
            matching: find.byType(Scrollable),
          )
          .first,
    );

void _expectNoResizeSideEffects(_ToolboxFixture fixture) {
  expect(fixture.innerNavigator.currentState!.canPop(), isFalse);
  expect(fixture.diagnostics.watches, isEmpty);
  expect(fixture.diagnostics.refreshes, 0);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    await initializeDateFormatting('en');
    final fontPath = Platform.environment['FLOWCAT_DIAGNOSTICS_FONT_PATH'];
    final fontData = fontPath == null || fontPath.isEmpty
        ? rootBundle.load('assets/fonts/JetBrainsMono-Regular.ttf')
        : File(
            fontPath,
          ).readAsBytes().then((bytes) => ByteData.sublistView(bytes));
    final font = FontLoader('ToolboxFixture')..addFont(fontData);
    await font.load();
  });

  Finder speedEntrance() => find
      .descendant(
        of: find.byWidgetPredicate(
          (widget) =>
              widget is ToolboxModuleCard &&
              widget.module == ToolboxModuleId.speedTest,
        ),
        matching: find.byType(FadeTransition),
      )
      .first;

  for (final reducedMotion in [true, false]) {
    final policy = reducedMotion ? 'reduced motion' : 'ticker mode';
    testWidgets('entrance snaps under runtime $policy without replay', (
      tester,
    ) async {
      final fixture = await _pumpToolbox(tester, settle: false);
      final entrance = speedEntrance();
      final element = tester.element(entrance);
      await tester.pump(const Duration(milliseconds: 60));
      double opacity() => tester.widget<FadeTransition>(entrance).opacity.value;
      expect(opacity(), allOf(greaterThan(0), lessThan(1)));
      final setDisabled = reducedMotion
          ? fixture.setReducedMotion
          : (bool value) => fixture.setTickersEnabled(!value);
      setDisabled(true);
      await tester.pump();
      expect(opacity(), 1);
      expect(tester.element(entrance), same(element));
      await tester.pump(const Duration(milliseconds: 10));
      setDisabled(false);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 35));
      expect(opacity(), 1);
      expect(tester.element(entrance), same(element));
      _expectNoResizeSideEffects(fixture);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'tool summaries snap under runtime $policy without stale text',
      (tester) async {
        final fixture = await _pumpToolbox(tester);
        final writes = _recordLayoutWrites(fixture);
        final results = fixture.container.read(
          toolboxToolSummaryProvider.notifier,
        );
        const module = ToolboxModuleId.routeTrace;
        results.setResult(module, 'First result');
        await tester.pumpAndSettle();
        results.setResult(module, 'Second result');
        await tester.pump();
        final current = find.text('Second result');
        final element = tester.element(current);
        final fade = find
            .descendant(
              of: find.descendant(
                of: _byKey('toolbox-route-trace'),
                matching: find.byType(ToolboxResultTransition),
              ),
              matching: find.byType(FadeTransition),
            )
            .first;
        double opacity() => tester.widget<FadeTransition>(fade).opacity.value;
        await tester.pump(const Duration(milliseconds: 45));
        expect(opacity(), allOf(greaterThan(0), lessThan(1)));
        expect(find.text('First result'), findsNothing);
        final setDisabled = reducedMotion
            ? fixture.setReducedMotion
            : (bool value) => fixture.setTickersEnabled(!value);
        setDisabled(true);
        await tester.pump();
        expect(opacity(), 1);
        expect(tester.element(current), same(element));
        results.setResult(module, 'Latest while disabled');
        await tester.pump();
        if (reducedMotion) {
          expect(find.text('Second result'), findsNothing);
          expect(find.text('Latest while disabled'), findsOneWidget);
        } else {
          expect(tester.element(current), same(element));
          expect(
            fixture.container.read(toolboxToolSummaryProvider)[module],
            'Latest while disabled',
          );
        }
        expect(opacity(), 1);
        setDisabled(false);
        await tester.pump();
        final latest = find.text('Latest while disabled');
        expect(find.text('Second result'), findsNothing);
        final latestElement = tester.element(latest);
        expect(opacity(), 1);
        await tester.pump(const Duration(milliseconds: 35));
        expect(opacity(), 1);
        expect(tester.element(latest), same(latestElement));
        results.setResult(module, 'New animated result');
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 45));
        expect(opacity(), allOf(greaterThan(0), lessThan(1)));
        await tester.pumpAndSettle();
        expect(opacity(), 1);
        expect(writes, isEmpty);
        _expectNoResizeSideEffects(fixture);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'initially hidden toolbox entrance renders complete without replay',
    (tester) async {
      final fixture = await _pumpToolbox(
        tester,
        tickersInitiallyEnabled: false,
        settle: false,
      );
      final entrance = speedEntrance();
      final element = tester.element(entrance);
      expect(tester.widget<FadeTransition>(entrance).opacity.value, 1);
      fixture.setTickersEnabled(true);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 35));
      expect(tester.widget<FadeTransition>(entrance).opacity.value, 1);
      expect(tester.element(entrance), same(element));
      _expectNoResizeSideEffects(fixture);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('shows speed test full width at the top of the default toolbox', (
    tester,
  ) async {
    final fixture = await _pumpToolbox(
      tester,
      settings: const AppSettingProps(),
    );

    for (final (key, title) in [
      ('toolbox-exit-ip', 'Exit IP'),
      ('toolbox-dns-lookup', 'DNS lookup'),
      ('toolbox-traffic', 'Traffic statistics'),
      ('toolbox-route-trace', 'Route trace'),
      ('toolbox-local-ping', 'Local ping'),
      ('toolbox-mrs-lookup', 'MRS lookup'),
      ('toolbox-iperf3', 'iPerf3'),
      ('toolbox-nat-detection', 'NAT detection'),
      ('toolbox-speed-test', 'Speed test'),
      ('toolbox-node-delay', 'Node delay test'),
      ('toolbox-observed-dns', 'Observed DNS'),
    ]) {
      expect(find.byKey(ValueKey(key)), findsOneWidget);
      expect(find.text(title), findsOneWidget);
    }
    final exit = tester.getRect(_byKey('toolbox-exit-ip'));
    final dns = tester.getRect(_byKey('toolbox-dns-lookup'));
    final traffic = tester.getRect(_byKey('toolbox-traffic'));
    final speed = tester.getRect(_byKey('toolbox-speed-test'));
    final grid = tester.getRect(_byKey('toolbox-grid'));
    expect(speed.topLeft, grid.topLeft);
    expect(speed.width, closeTo(grid.width, .01));
    expect(exit.top, greaterThan(speed.bottom));
    expect(exit.top, closeTo(dns.top, .01));
    expect(exit.right, lessThan(dns.left));
    expect(exit.size, dns.size);
    expect(traffic.left, closeTo(exit.left, .01));
    expect(traffic.top, greaterThan(exit.bottom));
    for (final module in ToolboxModuleId.values) {
      final decorated =
          module == ToolboxModuleId.routeTrace ||
          module == ToolboxModuleId.speedTest;
      expect(_watermark(module), decorated ? findsOneWidget : findsNothing);
      expect(_byKey('toolbox-title-icon-${module.id}'), findsNothing);
    }
    for (final original in [
      ToolboxModuleId.exitIp,
      ToolboxModuleId.dnsLookup,
      ToolboxModuleId.trafficStatistics,
    ]) {
      expect(_resizeHandle(original), findsOneWidget);
    }
    expect(_resizeHandle(ToolboxModuleId.localPing), findsNothing);
    expect(_resizeHandle(ToolboxModuleId.natDetection), findsNothing);
    expect(find.text('Adjust layout'), findsNothing);
    expect(_byKey('toolbox-reset-layout'), findsNothing);
    expect(_savedJson(fixture), isEmpty);
    _expectNoResizeSideEffects(fixture);
    expect(tester.takeException(), isNull);
  });

  testWidgets('narrow layout collapses tracks without saving a new size', (
    tester,
  ) async {
    const saved =
        '{ "schemaVersion": 2, "modules": {"trafficStatistics":"1x4"} }';
    final fixture = await _pumpToolbox(
      tester,
      size: const Size(260, 740),
      settings: const AppSettingProps(toolboxLayoutJson: saved),
    );
    final exit = tester.getRect(_byKey('toolbox-exit-ip'));
    final dns = tester.getRect(_byKey('toolbox-dns-lookup'));
    final traffic = tester.getRect(_byKey('toolbox-traffic'));
    expect(exit.left, closeTo(dns.left, .01));
    expect(dns.top, greaterThan(exit.bottom));
    expect(traffic.top, greaterThan(dns.bottom));
    expect(traffic.size, exit.size);
    expect(
      tester.getRect(_byKey('toolbox-speed-test')).top,
      greaterThan(traffic.bottom),
    );
    expect(_savedJson(fixture), saved);
    _expectNoResizeSideEffects(fixture);
    expect(tester.takeException(), isNull);
  });

  for (final destination in [
    (
      key: 'toolbox-exit-ip',
      title: 'Exit IP',
      page: ExitIpView,
      listKey: 'network-diagnostics-list',
    ),
    (
      key: 'toolbox-dns-lookup',
      title: 'DNS lookup',
      page: DnsLookupView,
      listKey: 'dns-lookup-list',
    ),
    (
      key: 'toolbox-traffic',
      title: 'Traffic statistics',
      page: TrafficStatisticsView,
      listKey: 'traffic-statistics-list',
    ),
    (
      key: 'toolbox-route-trace',
      title: 'Route trace',
      page: RouteTraceView,
      listKey: 'route-trace-host',
    ),
    (
      key: 'toolbox-local-ping',
      title: 'Local ping',
      page: LocalPingView,
      listKey: 'toolbox-ping-list',
    ),
    (
      key: 'toolbox-mrs-lookup',
      title: 'MRS lookup',
      page: MrsLookupView,
      listKey: 'mrs-lookup-target',
    ),
    (
      key: 'toolbox-iperf3',
      title: 'iPerf3',
      page: Iperf3View,
      listKey: 'iperf3-list',
    ),
    (
      key: 'toolbox-nat-detection',
      title: 'NAT detection',
      page: NatDetectionView,
      listKey: 'toolbox-nat-list',
    ),
    (
      key: 'toolbox-speed-test',
      title: 'Speed test',
      page: SpeedTestView,
      listKey: 'toolbox-speed-list',
    ),
    (
      key: 'toolbox-node-delay',
      title: 'Node delay test',
      page: NodeDelayTestView,
      listKey: 'network-diagnostics-list',
    ),
    (
      key: 'toolbox-observed-dns',
      title: 'Observed DNS',
      page: ObservedDnsView,
      listKey: 'observed-dns-list',
    ),
  ]) {
    testWidgets('${destination.title} opens in the nested navigator', (
      tester,
    ) async {
      final traffic = await _trafficStore(
        tester,
        seed: destination.page == TrafficStatisticsView,
      );
      final fixture = await _pumpToolbox(tester, traffic: traffic);
      final target = _byKey(destination.key);
      await Scrollable.ensureVisible(tester.element(target), alignment: .35);
      await tester.pumpAndSettle();
      await tester.tap(target);
      await tester.pumpAndSettle();

      final toolPage = find.byType(destination.page);
      expect(toolPage, findsOneWidget);
      expect(find.byKey(ValueKey(destination.listKey)), findsOneWidget);
      expect(
        find.descendant(of: toolPage, matching: find.byType(ToolboxCardArt)),
        findsNothing,
      );
      expect(fixture.innerNavigator.currentState!.canPop(), isTrue);
      expect(fixture.rootRoute()?.isCurrent, isTrue);
      if (destination.page == ExitIpView) {
        expect(fixture.diagnostics.watches, DiagnosticFamily.values);
      } else {
        expect(fixture.diagnostics.watches, isEmpty);
      }
      expect(fixture.diagnostics.refreshes, 0);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('traffic summary and destination read the supplied store', (
    tester,
  ) async {
    final traffic = await _trafficStore(tester, seed: true);
    final fixture = await _pumpToolbox(tester, traffic: traffic);
    final total = traffic.snapshot(TrafficHistoryPeriod.day).total.traffic.show;

    expect(fixture.container.read(trafficHistoryProvider), same(traffic));
    expect(find.text(total), findsOneWidget);
    expect(traffic.recording, isTrue);
    await tester.tap(find.byKey(const ValueKey('toolbox-traffic')));
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('traffic-statistics-list')),
      findsOneWidget,
    );
    expect(find.text(total), findsWidgets);
    expect(find.text('Record traffic history'), findsOneWidget);
    expect(traffic.recording, isTrue);
    expect(fixture.diagnostics.watches, isEmpty);
    expect(fixture.diagnostics.refreshes, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('hidden IPs stay masked in the toolbox and exit page', (
    tester,
  ) async {
    final fixture = await _pumpToolbox(
      tester,
      settings: AppSettingProps(
        hideIp: true,
        toolboxLayoutJson: ToolboxLayout.defaults().encode(),
      ),
      diagnosticsState: _diagnosticsWithExits(),
    );

    expect(find.text('*****'), findsNWidgets(2));
    expect(find.text('192.0.2.42'), findsNothing);
    expect(find.text('2001:0db8:1234:5678:9abc:def0:1234:5678'), findsNothing);
    expect(fixture.diagnostics.watches, isEmpty);
    expect(fixture.diagnostics.refreshes, 0);

    await tester.tap(_resizeHandle(ToolboxModuleId.exitIp));
    await tester.pumpAndSettle();
    _expectNoResizeSideEffects(fixture);

    await tester.tap(_byKey('toolbox-exit-ip'));
    await tester.pumpAndSettle();
    expect(find.byType(ExitIpView), findsOneWidget);
    for (final family in DiagnosticFamily.values) {
      expect(
        find.descendant(
          of: _byKey('diagnostics-exit-${family.name}'),
          matching: find.text('*****', findRichText: true),
        ),
        findsWidgets,
      );
    }
    expect(find.text('192.0.2.42', findRichText: true), findsNothing);
    expect(
      find.text('2001:0db8:1234:5678:9abc:def0:1234:5678', findRichText: true),
      findsNothing,
    );
    expect(fixture.diagnostics.watches, DiagnosticFamily.values);
    expect(fixture.diagnostics.refreshes, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'vertical resize previews, cancels and commits without scrolling',
    (tester) async {
      const module = ToolboxModuleId.exitIp;
      final defaults = ToolboxLayout.defaults();
      final initial = defaults.encode();
      final large = defaults.withSize(module, ToolboxCardSize.large).encode();
      final fixture = await _pumpToolbox(tester, size: const Size(390, 520));
      final writes = _recordLayoutWrites(fixture);
      final card = _byKey('toolbox-exit-ip');
      final handle = _resizeHandle(module);
      final scroll = _toolboxScroller(tester).position;
      expect(scroll.maxScrollExtent, greaterThan(48));
      scroll.jumpTo(48);
      await tester.pump();
      final original = tester.getRect(card);

      Future<TestGesture> startDrag(Offset delta) async {
        final pointer = await tester.startGesture(tester.getCenter(handle));
        await pointer.moveBy(delta);
        await tester.pumpAndSettle();
        expect(scroll.pixels, 48);
        _expectNoResizeSideEffects(fixture);
        return pointer;
      }

      final cancelled = await startDrag(const Offset(0, 64));
      final enlarged = tester.getRect(card);
      expect(enlarged.width, closeTo(original.width, .01));
      expect(enlarged.height, greaterThan(original.height));
      expect(_savedJson(fixture), initial);
      expect(writes, isEmpty);
      await cancelled.cancel();
      await tester.pumpAndSettle();
      expect(tester.getRect(card), original);
      expect(_savedJson(fixture), initial);
      expect(writes, isEmpty);

      final grow = await startDrag(const Offset(0, 64));
      expect(tester.getRect(card), enlarged);
      expect(writes, isEmpty);
      await grow.up();
      await tester.pumpAndSettle();
      expect(tester.getRect(card), enlarged);
      expect(_savedJson(fixture), large);
      expect(writes, [large]);
      expect(scroll.pixels, 48);

      final shrink = await startDrag(const Offset(0, -64));
      expect(tester.getRect(card), original);
      expect(_savedJson(fixture), large);
      expect(writes, [large]);
      await shrink.up();
      await tester.pumpAndSettle();
      expect(_savedJson(fixture), initial);
      expect(writes, [large, initial]);
      expect(tester.getRect(card), original);
      expect(scroll.pixels, 48);
      _expectNoResizeSideEffects(fixture);
      expect(tester.takeException(), isNull);
    },
  );

  for (final direction in TextDirection.values) {
    testWidgets('summary text keeps its leading edge in $direction', (
      tester,
    ) async {
      const module = ToolboxModuleId.routeTrace;
      const previous = 'Previous first line\nSecond line\nThird line';
      const current = 'OK';
      final fixture = await _pumpToolbox(tester, direction: direction);
      final writes = _recordLayoutWrites(fixture);
      final results = fixture.container.read(
        toolboxToolSummaryProvider.notifier,
      );
      results.setResult(module, previous);
      await tester.pumpAndSettle();
      final card = _byKey('toolbox-route-trace');
      final bounds = tester.getRect(card);
      results.setResult(module, current);
      await tester.pump();
      final text = find.text(current);
      final switcher = find.ancestor(
        of: text,
        matching: find.byType(ToolboxResultTransition),
      );
      final slot = tester.getRect(switcher);
      final first = tester.getRect(text);
      expect(first.width, lessThan(slot.width));
      expect(first.height, lessThan(slot.height));
      expect(find.text(previous), findsNothing);
      for (final step in [45, 90, 75]) {
        final frame = tester.getRect(text);
        expect(
          direction == TextDirection.ltr ? frame.left : frame.right,
          closeTo(direction == TextDirection.ltr ? slot.left : slot.right, .01),
        );
        expect(frame.center.dy, closeTo(slot.center.dy, .01));
        expect(frame, first);
        expect(tester.getRect(card), bounds);
        await tester.pump(Duration(milliseconds: step));
      }
      expect(tester.getRect(text), first);
      expect(find.text(previous), findsNothing);
      expect(writes, isEmpty);
      _expectNoResizeSideEffects(fixture);
      expect(tester.takeException(), isNull);
    });
  }

  for (final (module, cardKey, direction) in [
    (ToolboxModuleId.trafficStatistics, 'toolbox-traffic', const Offset(1, 0)),
    (ToolboxModuleId.dnsLookup, 'toolbox-dns-lookup', const Offset(-1, 0)),
    (ToolboxModuleId.exitIp, 'toolbox-exit-ip', const Offset(0, 1)),
  ]) {
    testWidgets('${module.id} resize holds through threshold jitter', (
      tester,
    ) async {
      final fixture = await _pumpToolbox(tester);
      final writes = _recordLayoutWrites(fixture);
      final card = _byKey(cardKey);
      final original = tester.getRect(card);
      final origin = tester.getCenter(_resizeHandle(module));
      final pointer = await tester.startGesture(origin);
      Future<void> move(double distance) async {
        await pointer.moveTo(origin + direction * distance);
        await tester.pumpAndSettle();
      }

      await move(36);
      expect(tester.getRect(card), original);
      await move(42);
      final expanded = tester.getRect(card);
      expect(expanded, isNot(original));
      for (final distance in [36.0, 40.0, 30.0, 25.0]) {
        await move(distance);
        expect(tester.getRect(card), expanded);
        expect(writes, isEmpty);
      }
      await move(24);
      expect(tester.getRect(card), original);
      await move(36);
      expect(tester.getRect(card), original);
      await move(42);
      expect(tester.getRect(card), expanded);
      expect(_savedJson(fixture), ToolboxLayout.defaults().encode());
      expect(writes, isEmpty);
      await pointer.up();
      await tester.pumpAndSettle();
      expect(writes, [
        ToolboxLayout.defaults()
            .withSize(
              module,
              direction.dy > 0
                  ? ToolboxCardSize.large
                  : ToolboxCardSize.extraWide,
            )
            .encode(),
      ]);
      _expectNoResizeSideEffects(fixture);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('resize axis resists jitter and follows deliberate reversals', (
    tester,
  ) async {
    const module = ToolboxModuleId.trafficStatistics;
    final fixture = await _pumpToolbox(tester);
    final writes = _recordLayoutWrites(fixture);
    final card = _byKey('toolbox-traffic');
    final original = tester.getRect(card);
    final origin = tester.getCenter(_resizeHandle(module));
    final pointer = await tester.startGesture(origin);
    Future<void> move(Offset delta) async {
      await pointer.moveTo(origin + delta);
      await tester.pumpAndSettle();
      expect(writes, isEmpty);
    }

    await move(const Offset(60, 48));
    final horizontal = tester.getRect(card);
    expect(horizontal.width, greaterThan(original.width));
    expect(horizontal.height, original.height);
    for (final y in [51.0, 48.0, 70.0]) {
      await move(Offset(60, y));
      expect(tester.getRect(card), horizontal);
    }
    await move(const Offset(60, 76));
    final vertical = tester.getRect(card);
    expect(vertical.width, original.width);
    expect(vertical.height, greaterThan(original.height));
    await move(const Offset(60, 68));
    expect(tester.getRect(card), vertical);
    await move(const Offset(80, 60));
    expect(tester.getRect(card), horizontal);
    await move(Offset.zero);
    expect(tester.getRect(card), original);
    await pointer.cancel();
    await tester.pumpAndSettle();
    expect(_savedJson(fixture), ToolboxLayout.defaults().encode());
    expect(writes, isEmpty);
    _expectNoResizeSideEffects(fixture);
    expect(tester.takeException(), isNull);
  });

  for (final reducedMotion in [true, false]) {
    for (final cancel in [false, true]) {
      final policy = reducedMotion ? 'reduced motion' : 'ticker mode';
      final behavior = reducedMotion
          ? 'completes resize and preserves focus and drag'
          : 'rolls back resize and preserves focus until release';
      testWidgets('runtime $policy $behavior, cancel $cancel', (tester) async {
        const module = ToolboxModuleId.trafficStatistics;
        final fixture = await _pumpToolbox(tester);
        final writes = _recordLayoutWrites(fixture);
        final setDisabled = reducedMotion
            ? fixture.setReducedMotion
            : (bool disabled) => fixture.setTickersEnabled(!disabled);
        final handle = _resizeHandle(module);
        final element = tester.element(handle);
        final state = tester.state(handle);
        final focus = Focus.of(
          tester.element(
            find
                .descendant(
                  of: handle,
                  matching: find.byType(RawGestureDetector),
                )
                .first,
          ),
        );
        focus.requestFocus();
        await tester.pump();
        expect(focus.hasPrimaryFocus, isTrue);
        final card = _byKey('toolbox-traffic');
        final grid = _byKey('toolbox-grid');
        final original = tester.getRect(card);
        final originalGrid = tester.getSize(grid);
        final gap = originalGrid.width - original.width * 2;
        final target = Rect.fromLTWH(
          original.left,
          original.top,
          originalGrid.width,
          original.height,
        );
        final targetGrid = Size(
          originalGrid.width,
          originalGrid.height + original.height + gap,
        );
        double handleScale() => tester
            .widget<Transform>(
              find
                  .descendant(of: handle, matching: find.byType(Transform))
                  .first,
            )
            .transform
            .entry(0, 0);
        void expectPolicyGeometry() {
          expect(tester.getRect(card), reducedMotion ? target : original);
          expect(
            tester.getSize(grid),
            reducedMotion ? targetGrid : originalGrid,
          );
          expect(handleScale(), closeTo(1.08, .000001));
          expect(tester.element(handle), same(element));
          expect(tester.state(handle), same(state));
          expect(focus.hasPrimaryFocus, isTrue);
          expect(_savedJson(fixture), ToolboxLayout.defaults().encode());
          expect(writes, isEmpty);
        }

        final pointer = await tester.startGesture(tester.getCenter(handle));
        await pointer.moveBy(const Offset(64, 0));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 55));
        expect(tester.getSize(card).width, greaterThan(original.width));
        expect(tester.getSize(card).width, lessThan(target.width));
        expect(tester.getSize(grid).height, lessThan(targetGrid.height));
        expect(handleScale(), lessThan(1.08));
        for (final disabled in [true, false, true]) {
          setDisabled(disabled);
          await tester.pump();
          expectPolicyGeometry();
          await tester.pump(const Duration(milliseconds: 1));
          expectPolicyGeometry();
          if (!reducedMotion && !disabled) {
            await pointer.moveBy(const Offset(16, 0));
            await tester.pumpAndSettle();
            expectPolicyGeometry();
          }
        }
        if (cancel) {
          await pointer.cancel();
        } else {
          await pointer.up();
        }
        await tester.pumpAndSettle();
        final committed = reducedMotion && !cancel;
        final expected = committed
            ? ToolboxLayout.defaults().withSize(
                module,
                ToolboxCardSize.extraWide,
              )
            : ToolboxLayout.defaults();
        expect(_savedJson(fixture), expected.encode());
        expect(writes, committed ? [expected.encode()] : isEmpty);
        if (!reducedMotion) {
          expect(tester.getRect(card), original);
          expect(tester.getSize(grid), originalGrid);
          fixture.setTickersEnabled(true);
          await tester.pumpAndSettle();
          expect(tester.getRect(card), original);
          expect(tester.getSize(grid), originalGrid);
          expect(tester.element(handle), same(element));
          expect(tester.state(handle), same(state));
          expect(focus.hasPrimaryFocus, isTrue);
          expect(writes, isEmpty);
        }
        await tester.tap(handle);
        await tester.pumpAndSettle();
        final next = expected.withSize(
          module,
          committed ? ToolboxCardSize.wide : ToolboxCardSize.large,
        );
        expect(_savedJson(fixture), next.encode());
        expect(writes, [if (committed) expected.encode(), next.encode()]);
        _expectNoResizeSideEffects(fixture);
        expect(tester.takeException(), isNull);
      });
    }
  }

  testWidgets('resize reuses summaries until their displayed variant changes', (
    tester,
  ) async {
    const module = ToolboxModuleId.trafficStatistics;
    final traffic = await _trafficStore(tester, seed: true);
    final fixture = await _pumpToolbox(
      tester,
      traffic: traffic,
      diagnosticsState: _diagnosticsWithExits(),
    );
    final writes = _recordLayoutWrites(fixture);
    final summary = find.byType(ToolboxTrafficSummary);
    final original = tester.widget<ToolboxTrafficSummary>(summary);
    expect(original.size, ToolboxCardSize.wide);
    expect(find.text('192.0.2.42'), findsOneWidget);
    final pointer = await tester.startGesture(
      tester.getCenter(_resizeHandle(module)),
    );
    await pointer.moveBy(const Offset(64, 0));
    await tester.pump();
    for (var frame = 0; frame < 2; frame++) {
      await tester.pump(const Duration(milliseconds: 20));
      expect(tester.widget<ToolboxTrafficSummary>(summary), same(original));
    }
    fixture.container
        .read(appSettingProvider.notifier)
        .update((state) => state.copyWith(hideIp: true));
    await tester.pump();
    expect(find.text('192.0.2.42'), findsNothing);
    expect(
      tester.widget<ToolboxExitSummary>(find.byType(ToolboxExitSummary)).hideIp,
      isTrue,
    );
    fixture.pickRoute();
    await tester.pump();
    expect(
      tester
          .widget<ToolboxExitSummary>(find.byType(ToolboxExitSummary))
          .route
          .picks,
      1,
    );
    await tester.pumpAndSettle();
    final expanded = tester.widget<ToolboxTrafficSummary>(summary);
    expect(expanded.size, ToolboxCardSize.extraWide);
    expect(expanded, isNot(same(original)));
    expect(expanded.store, same(traffic));
    final total = traffic.snapshot(TrafficHistoryPeriod.day).total.traffic.show;
    expect(find.text(total), findsOneWidget);
    await tester.runAsync(traffic.clear);
    await tester.pump();
    expect(find.text(total), findsNothing);
    expect(
      find.text(tester.element(summary).appLocalizations.trafficHistoryEmpty),
      findsOneWidget,
    );
    expect(writes, [ToolboxLayout.defaults().encode()]);
    await pointer.cancel();
    await tester.pumpAndSettle();
    expect(_savedJson(fixture), ToolboxLayout.defaults().encode());
    expect(writes, [ToolboxLayout.defaults().encode()]);
    _expectNoResizeSideEffects(fixture);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a local node pick marks cached summaries stale', (tester) async {
    const longDomain = 'cached.example.test';
    final fixture = await _pumpToolbox(
      tester,
      diagnosticsState: _diagnosticsWithExits(),
    );
    final stamp = RouteStamp(
      coreEpoch: _liveRoute.coreEpoch,
      routeVersion: _liveRoute.routeVersion,
      hostEpoch: _liveRoute.hostEpoch,
      proxied: _liveRoute.proxied,
      picks: _liveRoute.picks,
    );
    fixture.container
        .read(toolboxDnsSummaryProvider.notifier)
        .publish(
          ToolboxDnsQuerySummary(
            domain: longDomain,
            type: 'A',
            phase: DnsLookupPhase.complete,
            result: const DnsQueryResult(
              rcode: 0,
              questions: [],
              truncated: false,
              recursionDesired: true,
              recursionAvailable: true,
              authenticData: false,
              checkingDisabled: false,
              answers: [],
              authorities: [],
              additionals: [],
            ),
            checkedAt: DateTime(2026, 11, 28, 12, 30),
            elapsed: const Duration(milliseconds: 12),
            stamp: stamp,
            routeLive: true,
            routeSynced: true,
          ),
        );
    await tester.pump();

    expect(find.text(longDomain), findsOneWidget);
    expect(find.text('192.0.2.42'), findsOneWidget);
    fixture.pickRoute();
    await tester.pump();

    expect(find.text(longDomain), findsOneWidget);
    expect(find.text('192.0.2.42'), findsNothing);
    expect(
      find.text('The route or configuration changed. Run the check again.'),
      findsWidgets,
    );
    expect(fixture.diagnostics.watches, isEmpty);
    expect(fixture.diagnostics.refreshes, 0);
    expect(tester.takeException(), isNull);
  });

  for (final (module, cardKey, inward, fullTraffic, description) in [
    (
      ToolboxModuleId.trafficStatistics,
      'toolbox-traffic',
      false,
      false,
      'traffic handle widens only after the threshold and shrinks',
    ),
    (
      ToolboxModuleId.iperf3,
      'toolbox-iperf3',
      true,
      true,
      'right-hand iPerf3 card expands inward and shrinks',
    ),
    (
      ToolboxModuleId.dnsLookup,
      'toolbox-dns-lookup',
      true,
      false,
      'original DNS card expands inward and shrinks without running a query',
    ),
  ]) {
    testWidgets(description, (tester) async {
      final layout = fullTraffic
          ? ToolboxLayout.defaults().withSize(
              ToolboxModuleId.trafficStatistics,
              ToolboxCardSize.extraWide,
            )
          : ToolboxLayout.defaults();
      final initial = layout.encode();
      final extraWide = layout
          .withSize(module, ToolboxCardSize.extraWide)
          .encode();
      final fixture = await _pumpToolbox(
        tester,
        settings: AppSettingProps(toolboxLayoutJson: initial),
      );
      final card = _byKey(cardKey);
      final handle = _resizeHandle(module);
      final grid = tester.getRect(_byKey('toolbox-grid'));
      final original = tester.getRect(card);
      final writes = _recordLayoutWrites(fixture);
      expect(
        inward ? original.right : original.left,
        closeTo(inward ? grid.right : grid.left, .01),
      );
      final direction = inward ? -1.0 : 1.0;

      final grow = await tester.startGesture(tester.getCenter(handle));
      await grow.moveBy(Offset(36 * direction, 0));
      await tester.pumpAndSettle();
      expect(tester.getRect(card), original);
      expect(writes, isEmpty);
      await grow.moveBy(Offset(12 * direction, 0));
      await tester.pumpAndSettle();
      final enlarged = tester.getRect(card);
      expect(enlarged.height, closeTo(original.height, .01));
      expect(enlarged.left, closeTo(grid.left, .01));
      expect(enlarged.right, closeTo(grid.right, .01));
      expect(_savedJson(fixture), initial);
      expect(writes, isEmpty);
      await grow.up();
      await tester.pumpAndSettle();
      expect(tester.getRect(card), enlarged);
      expect(_savedJson(fixture), extraWide);
      expect(writes, [extraWide]);

      final shrink = await tester.startGesture(tester.getCenter(handle));
      await shrink.moveBy(const Offset(-64, 0));
      await tester.pumpAndSettle();
      expect(tester.getRect(card), original);
      expect(writes, [extraWide]);
      await shrink.up();
      await tester.pumpAndSettle();
      expect(_savedJson(fixture), initial);
      expect(writes, [extraWide, initial]);
      _expectNoResizeSideEffects(fixture);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
    'speed watermark follows shrinking the default card and a mid-drag reversal',
    (tester) async {
      const module = ToolboxModuleId.speedTest;
      final fixture = await _pumpToolbox(tester, size: const Size(390, 980));
      final writes = _recordLayoutWrites(fixture);
      final original = _watermarkFrame(tester, module);
      final gridWidth = tester.getSize(_byKey('toolbox-grid')).width;
      expect(original.bounds.width, closeTo(gridWidth, .01));
      const shrink = Offset(-82, 0);
      const step = Duration(milliseconds: 55);
      final pointer = await tester.startGesture(
        tester.getCenter(_resizeHandle(module)),
      );

      await pointer.moveBy(shrink);
      await tester.pump();
      expect(_watermarkFrame(tester, module), original);
      await tester.pump(step);
      final halfway = _watermarkFrame(tester, module);
      expect(halfway.bounds.width, lessThan(original.bounds.width));
      expect(halfway.bounds.width, greaterThan((gridWidth - 10) / 2));
      expect(halfway.scale.dx, lessThan(original.scale.dx));
      _expectCorner(halfway, original, bottom: true);

      await pointer.moveBy(-shrink);
      await tester.pump();
      expect(_watermarkFrame(tester, module), halfway);
      await tester.pump(step);
      final returning = _watermarkFrame(tester, module);
      expect(returning.bounds.width, greaterThan(halfway.bounds.width));
      expect(returning.bounds.width, lessThan(original.bounds.width));
      expect(returning.scale.dx, greaterThan(halfway.scale.dx));
      _expectCorner(returning, original, bottom: true);
      await tester.pumpAndSettle();
      expect(_watermarkFrame(tester, module), original);

      await pointer.moveBy(shrink);
      await tester.pumpAndSettle();
      final compact = _watermarkFrame(tester, module);
      expect(compact.bounds.width, closeTo((gridWidth - 10) / 2, .01));
      expect(compact.scale.dx, lessThan(halfway.scale.dx));
      _expectCorner(compact, original, bottom: true);
      expect(writes, isEmpty);
      await pointer.up();
      await tester.pumpAndSettle();
      expect(_watermarkFrame(tester, module), compact);
      expect(writes, [
        ToolboxLayout.defaults()
            .withSize(module, ToolboxCardSize.wide)
            .encode(),
      ]);
      expect(
        ToolboxLayout.decode(_savedJson(fixture)).moduleOrder.first,
        module,
      );
      _expectNoResizeSideEffects(fixture);
      expect(tester.takeException(), isNull);
    },
  );

  for (final disableAnimations in [false, true]) {
    testWidgets(
      'route watermark stays at the top corner during vertical resize '
      'with reduced motion $disableAnimations',
      (tester) async {
        const module = ToolboxModuleId.routeTrace;
        final fixture = await _pumpToolbox(
          tester,
          size: const Size(390, 980),
          disableAnimations: disableAnimations,
        );
        final writes = _recordLayoutWrites(fixture);
        final handle = _resizeHandle(module);
        final original = _watermarkFrame(tester, module);
        final tallHeight = original.bounds.height * 2 + 10;
        const step = Duration(milliseconds: 55);
        final grow = await tester.startGesture(tester.getCenter(handle));
        await grow.moveBy(const Offset(0, 74));
        await tester.pump();
        if (!disableAnimations) {
          expect(_watermarkFrame(tester, module), original);
          await tester.pump(step);
        }
        final rising = _watermarkFrame(tester, module);
        expect(rising.bounds.height, greaterThan(original.bounds.height));
        expect(
          rising.bounds.height,
          disableAnimations ? closeTo(tallHeight, .01) : lessThan(tallHeight),
        );
        expect(rising.translation, original.translation);
        expect(rising.scale, original.scale);
        _expectCorner(rising, original, bottom: false);
        expect(writes, isEmpty);
        await grow.up();
        await tester.pumpAndSettle();
        final expanded = _watermarkFrame(tester, module);
        expect(expanded.bounds.height, closeTo(tallHeight, .01));

        final shrink = await tester.startGesture(tester.getCenter(handle));
        await shrink.moveBy(const Offset(0, -74));
        await tester.pump();
        if (!disableAnimations) {
          expect(_watermarkFrame(tester, module), expanded);
          await tester.pump(step);
        }
        final falling = _watermarkFrame(tester, module);
        expect(falling.bounds.height, lessThan(tallHeight));
        expect(
          falling.bounds.height,
          disableAnimations
              ? closeTo(original.bounds.height, .01)
              : greaterThan(original.bounds.height),
        );
        _expectCorner(falling, original, bottom: false);
        expect(falling.translation, original.translation);
        expect(falling.scale, original.scale);
        expect(writes, hasLength(1));
        await shrink.up();
        await tester.pumpAndSettle();
        expect(_watermarkFrame(tester, module), original);
        expect(writes, [
          ToolboxLayout.defaults()
              .withSize(module, ToolboxCardSize.large)
              .encode(),
          ToolboxLayout.defaults().encode(),
        ]);
        _expectNoResizeSideEffects(fixture);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('tapping cycles supported sizes and reset restores defaults', (
    tester,
  ) async {
    final fixture = await _pumpToolbox(tester);
    final writes = _recordLayoutWrites(fixture);
    final defaults = ToolboxLayout.defaults();
    final handle = _resizeHandle(ToolboxModuleId.trafficStatistics);
    final reset = _byKey('toolbox-reset-layout');
    final expectedWrites = <String>[];

    for (final size in [
      ToolboxCardSize.large,
      ToolboxCardSize.extraWide,
      ToolboxCardSize.wide,
      ToolboxCardSize.large,
    ]) {
      await tester.tap(handle);
      await tester.pumpAndSettle();
      final expected = defaults
          .withSize(ToolboxModuleId.trafficStatistics, size)
          .encode();
      expectedWrites.add(expected);
      expect(_savedJson(fixture), expected);
      expect(writes, expectedWrites);
      expect(
        reset,
        size == ToolboxCardSize.wide ? findsNothing : findsOneWidget,
      );
    }

    await tester.tap(_resizeHandle(ToolboxModuleId.exitIp));
    await tester.pumpAndSettle();
    final customized = defaults
        .withSize(ToolboxModuleId.trafficStatistics, ToolboxCardSize.large)
        .withSize(ToolboxModuleId.exitIp, ToolboxCardSize.large)
        .encode();
    expectedWrites.add(customized);
    expect(_savedJson(fixture), customized);
    expect(writes, expectedWrites);

    await Scrollable.ensureVisible(tester.element(reset), alignment: .35);
    await tester.pumpAndSettle();
    await tester.tap(reset);
    await tester.pumpAndSettle();
    expect(_savedJson(fixture), defaults.encode());
    expect(writes, [...expectedWrites, defaults.encode()]);
    expect(reset, findsNothing);
    _expectNoResizeSideEffects(fixture);
    expect(tester.takeException(), isNull);
  });

  testWidgets('long summaries stay within stable card geometry at large text', (
    tester,
  ) async {
    final longDomain =
        '${List.filled(16, 'long-subdomain').join('-')}.example.test';
    final longApplication = List.filled(10, 'LongApplicationName').join('-');
    final traffic = await _trafficStore(
      tester,
      seed: true,
      application: longApplication,
    );
    final fixture = await _pumpToolbox(
      tester,
      size: const Size(320, 740),
      textScale: 2,
      traffic: traffic,
      settings: AppSettingProps(
        toolboxLayoutJson: ToolboxLayout.fromSizes({
          ToolboxModuleId.trafficStatistics: ToolboxCardSize.large,
        }).encode(),
      ),
    );
    final cardKeys = [
      const ValueKey('toolbox-exit-ip'),
      const ValueKey('toolbox-dns-lookup'),
      const ValueKey('toolbox-traffic'),
    ];
    final originalBounds = [
      for (final key in cardKeys) tester.getRect(find.byKey(key)),
    ];
    final stamp = RouteStamp(
      coreEpoch: _liveRoute.coreEpoch,
      routeVersion: _liveRoute.routeVersion,
      hostEpoch: _liveRoute.hostEpoch,
      proxied: _liveRoute.proxied,
      picks: _liveRoute.picks,
    );
    fixture.container
        .read(toolboxDnsSummaryProvider.notifier)
        .publish(
          ToolboxDnsQuerySummary(
            domain: longDomain,
            type: 'A',
            phase: DnsLookupPhase.complete,
            result: const DnsQueryResult(
              rcode: 0,
              questions: [],
              truncated: false,
              recursionDesired: true,
              recursionAvailable: true,
              authenticData: false,
              checkingDisabled: false,
              answers: [],
              authorities: [],
              additionals: [],
            ),
            checkedAt: DateTime(2026, 11, 28, 12, 30),
            elapsed: const Duration(milliseconds: 12),
            stamp: stamp,
            routeLive: true,
            routeSynced: true,
          ),
        );
    await tester.pumpAndSettle();

    final scrollable = tester.state<ScrollableState>(
      find.byType(Scrollable).first,
    );
    final contentBottom =
        scrollable.position.viewportDimension +
        scrollable.position.maxScrollExtent;
    final currentBounds = [
      for (final key in cardKeys) tester.getRect(find.byKey(key)),
    ];
    expect(currentBounds, originalBounds);
    expect(find.text(longDomain), findsOneWidget);
    expect(find.text(longApplication), findsOneWidget);
    for (var index = 0; index < currentBounds.length; index++) {
      final bounds = currentBounds[index];
      expect(bounds.left, greaterThanOrEqualTo(0));
      expect(bounds.top, greaterThanOrEqualTo(0));
      expect(bounds.right, lessThanOrEqualTo(320));
      expect(bounds.bottom, lessThanOrEqualTo(contentBottom));
      for (var other = index + 1; other < currentBounds.length; other++) {
        expect(bounds.overlaps(currentBounds[other]), isFalse);
      }
    }
    expect(tester.takeException(), isNull);
  });
}
