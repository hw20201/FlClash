import 'dart:async';

import 'package:fl_clash/common/preferences.dart';
import 'package:fl_clash/features/network_toolbox/probe_run.dart';
import 'package:fl_clash/features/network_toolbox/speed_options.dart';
import 'package:fl_clash/features/network_toolbox/speed_panel.dart';
import 'package:fl_clash/features/network_toolbox/speed_probe.dart';
import 'package:fl_clash/models/toolbox_layout.dart';
import 'package:fl_clash/providers/providers.dart'
    show AppVisible, appVisibleProvider;
import 'package:fl_clash/providers/toolbox_tool_summary.dart';
import 'package:fl_clash/state.dart';
import 'package:fl_clash/ui/ui.dart';
import 'package:fl_clash/views/speed_test.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/test_app.dart';

class _Visible extends AppVisible {
  @override
  bool build() => true;

  void hide() => state = false;
}

const _run = ValueKey('toolbox-speed-run');
const _cancel = ValueKey('toolbox-speed-cancel');
const _download = SpeedSample(1000000, Duration(seconds: 1), windows: [5, 11]);
const _upload = SpeedSample(500000, Duration(seconds: 1));
const _timing = SpeedResponseTiming(28.1, 1.2);

Future<ProviderContainer> _pumpPage(
  WidgetTester tester,
  SpeedProbe probe, {
  String? storedOptions,
}) async {
  await tester.runAsync(() async {
    SharedPreferences.setMockInitialValues({
      'toolboxSpeedOptions': ?storedOptions,
    });
    await preferences.rebind();
  });
  tester.view.physicalSize = const Size(330, 880);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final container = ProviderContainer(
    overrides: [appVisibleProvider.overrideWith(_Visible.new)],
  );
  globalState.container = container;
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
    container.dispose();
  });
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: TestApp(
        locale: const Locale('en'),
        theme: ThemeData(platform: TargetPlatform.android),
        themeMode: ThemeMode.dark,
        homeBuilder: (child) => MediaQuery(
          data: const MediaQueryData(
            size: Size(330, 880),
            textScaler: TextScaler.linear(1.35),
            disableAnimations: true,
          ),
          child: child,
        ),
        child: SpeedTestView(probe: probe),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return container;
}

Future<void> _tapStart(WidgetTester tester) async {
  final start = find.byKey(_run);
  // The Prism sliver can mount its whole column before the button is visible.
  // Scroll like a user rather than relying on ensureVisible on a sliver child.
  for (
    var attempt = 0;
    attempt < 4 && start.hitTestable().evaluate().isEmpty;
    attempt++
  ) {
    await tester.drag(
      find.byKey(const ValueKey('toolbox-speed-list')),
      const Offset(0, -280),
    );
    await tester.pumpAndSettle();
  }
  expect(start.hitTestable(), findsOneWidget);
  await tester.tap(start);
}

void main() {
  testWidgets('only explicit start publishes measured phases and results', (
    tester,
  ) async {
    final result = Completer<SpeedResult>();
    late void Function(SpeedProgress) progress;
    var calls = 0;
    final container = await _pumpPage(tester, (
      _, {
      required options,
      required onProgress,
    }) {
      calls++;
      progress = onProgress;
      return result.future;
    });
    final hero = find.byType(ToolboxSpeedHero);
    final results = find.byType(ToolboxSpeedResults);
    expect(calls, 0);
    expect(tester.widget<ToolboxSpeedResults>(results).result, isNull);
    expect(tester.takeException(), isNull);
    await _tapStart(tester);
    await tester.pump();
    expect(calls, 1);
    expect(find.byKey(_cancel), findsOneWidget);
    progress(const SpeedProgress(SpeedPhase.response, 2, 4));
    await tester.pump();
    expect(
      tester.widget<ToolboxSpeedHero>(hero).progress?.phase,
      SpeedPhase.response,
    );
    progress(const SpeedProgress(SpeedPhase.download, 10, 30, rate: 5));
    await tester.pump();
    progress(const SpeedProgress(SpeedPhase.download, 20, 30, rate: 11));
    await tester.pump();
    expect(tester.widget<ToolboxSpeedResults>(results).liveSamples, [5, 11]);
    progress(const SpeedProgress(SpeedPhase.upload, 30, 30));
    await tester.pump();
    expect(tester.widget<ToolboxSpeedHero>(hero).progress?.rate, isNull);
    result.complete(const SpeedResult(_download, _upload, timing: _timing));
    await tester.pumpAndSettle();
    expect(
      tester.widget<ToolboxSpeedResults>(results).result?.upload,
      same(_upload),
    );
    expect(
      tester.widget<ToolboxSpeedResults>(results).result?.timing,
      same(_timing),
    );
    expect(
      container.read(toolboxToolSummaryProvider)[ToolboxModuleId.speedTest],
      '↓ 8.0 Mbps · ↑ 4.0 Mbps',
    );
    expect(find.byKey(_run), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('partial upload failure does not publish an uplink rate', (
    tester,
  ) async {
    final container = await _pumpPage(
      tester,
      (_, {required options, required onProgress}) async => const SpeedResult(
        _download,
        null,
        timing: _timing,
        uploadFailure: ProbeFailure.timeout,
      ),
    );
    await _tapStart(tester);
    await tester.pumpAndSettle();
    final state = tester.widget<ToolboxSpeedResults>(
      find.byType(ToolboxSpeedResults),
    );
    expect(state.result?.upload, isNull);
    expect(state.result?.uploadFailure, ProbeFailure.timeout);
    expect(
      container.read(toolboxToolSummaryProvider)[ToolboxModuleId.speedTest],
      '↓ 8.0 Mbps',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('app hidden cancels and discards late samples and results', (
    tester,
  ) async {
    final finish = Completer<SpeedResult>();
    late ProbeRun handle;
    late void Function(SpeedProgress) progress;
    final container = await _pumpPage(tester, (
      run, {
      required options,
      required onProgress,
    }) {
      handle = run;
      progress = onProgress;
      return finish.future;
    });
    await _tapStart(tester);
    await tester.pump();
    (container.read(appVisibleProvider.notifier) as _Visible).hide();
    await tester.pump();
    expect(handle.cancelled, isTrue);
    progress(const SpeedProgress(SpeedPhase.download, 10, 20, rate: 10));
    finish.complete(const SpeedResult(_download, _upload));
    await tester.pumpAndSettle();
    expect(container.read(toolboxToolSummaryProvider), isEmpty);
    expect(
      tester
          .widget<ToolboxSpeedResults>(find.byType(ToolboxSpeedResults))
          .result,
      isNull,
    );
    expect(find.byKey(_run), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('choosing a source and duration changes the next run', (
    tester,
  ) async {
    final done = Completer<SpeedResult>();
    var calls = 0;
    late SpeedOptions chosen;
    final container = await _pumpPage(tester, (
      _, {
      required options,
      required onProgress,
    }) {
      calls++;
      chosen = options;
      return done.future;
    });
    final source = find.byKey(const ValueKey('toolbox-speed-source'));
    final duration = find.byKey(const ValueKey('toolbox-speed-duration'));
    await tester.tap(
      find
          .descendant(of: source, matching: find.text('CacheFly'))
          .hitTestable(),
    );
    await tester.pumpAndSettle();
    expect(find.text('cachefly.cachefly.net'), findsWidgets);
    await tester.tap(
      find.descendant(of: duration, matching: find.text('15 s')).hitTestable(),
    );
    await tester.pumpAndSettle();
    expect(calls, 0);
    expect(find.byKey(const ValueKey('toolbox-speed-upload')), findsNothing);
    await _tapStart(tester);
    await tester.pump();
    expect(calls, 1);
    expect(chosen.source, SpeedSource.cacheFly);
    expect(chosen.duration, SpeedDuration.long);
    expect(chosen.includesUpload, isFalse);
    expect(source, findsNothing);
    expect(duration, findsNothing);
    done.complete(const SpeedResult(_download, null));
    await tester.pumpAndSettle();
    expect(find.text('Partial result'), findsNothing);
    expect(
      container.read(toolboxSpeedOptionsProvider).requireValue.source,
      SpeedSource.cacheFly,
    );
    expect(await preferences.getToolboxSpeedOptions(), '1:cacheFly:15:0');
    expect(tester.takeException(), isNull);
  });

  testWidgets('restores download-only mode on the selected source', (
    tester,
  ) async {
    late SpeedOptions chosen;
    await _pumpPage(tester, (_, {required options, required onProgress}) async {
      chosen = options;
      return const SpeedResult(_download, null);
    }, storedOptions: '1:cloudflare:5:1');
    expect(find.text('5 s'), findsOneWidget);
    expect(find.byKey(const ValueKey('toolbox-speed-upload')), findsNothing);
    await _tapStart(tester);
    await tester.pumpAndSettle();
    expect(chosen.source, SpeedSource.cloudflare);
    expect(chosen.duration, SpeedDuration.short);
    expect(chosen.downloadOnly, isTrue);
    expect(tester.takeException(), isNull);
  });

  test('invalid and old speed settings have safe defaults', () {
    final malformed = decodeSpeedOptions('oops');
    expect(malformed.source, SpeedSource.cloudflare);
    expect(malformed.duration, SpeedDuration.standard);
    final unknown = decodeSpeedOptions('1:third-party:999:bad');
    expect(unknown.source, SpeedSource.cloudflare);
    expect(unknown.duration, SpeedDuration.standard);
    expect(unknown.includesUpload, isTrue);
  });
}
