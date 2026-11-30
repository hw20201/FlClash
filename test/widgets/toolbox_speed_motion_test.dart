import 'package:fl_clash/features/network_toolbox/speed_panel.dart';
import 'package:fl_clash/features/network_toolbox/speed_probe.dart';
import 'package:fl_clash/ui/ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/test_app.dart';

const _value = ValueKey('toolbox-speed-gauge-value');
const _action = ValueKey('speed-motion-action');
const _download = SpeedProgress(SpeedPhase.download, 0, 1000, rate: 0);
const _sample = SpeedProgress(SpeedPhase.download, 500, 1000, rate: 80);

ToolboxSpeedHero _hero({
  bool busy = true,
  SpeedProgress? progress = _download,
  SpeedResult? result,
  bool failed = false,
}) => ToolboxSpeedHero(
  options: const SpeedOptions(),
  busy: busy,
  progress: progress,
  result: result,
  failed: failed,
  action: const SizedBox(key: _action, height: 32),
);

Future<void> _pump(
  WidgetTester tester,
  Widget child, {
  bool reducedMotion = false,
  bool tickers = true,
  Locale locale = const Locale('en'),
}) => tester.pumpWidget(
  TestApp(
    includeNavigatorKey: false,
    locale: locale,
    theme: ThemeData(platform: TargetPlatform.android),
    themeMode: ThemeMode.light,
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
    child: child,
  ),
);

double _rate(WidgetTester tester) =>
    double.parse(tester.widget<Text>(find.byKey(_value)).data!);

class _ArcCanvas implements Canvas {
  final sweeps = <double>[];

  @override
  void drawArc(
    Rect rect,
    double startAngle,
    double sweepAngle,
    bool useCenter,
    Paint paint,
  ) => sweeps.add(sweepAngle);

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

double _arcProgress(WidgetTester tester) {
  final tween = find
      .descendant(
        of: find.byType(ToolboxSpeedHero),
        matching: find.byType(TweenAnimationBuilder<double>),
      )
      .first;
  final paint = tester.widget<CustomPaint>(
    find.descendant(of: tween, matching: find.byType(CustomPaint)),
  );
  final canvas = _ArcCanvas();
  paint.painter!.paint(canvas, const Size(240, 180));
  return canvas.sweeps.length == 1 ? 0 : canvas.sweeps[1] / canvas.sweeps[0];
}

double _stageAlpha(WidgetTester tester, int index) {
  final stage = find
      .byWidgetPredicate(
        (widget) => widget is AnimatedContainer && widget.child is Row,
      )
      .at(index);
  final box = tester.widget<DecoratedBox>(
    find.descendant(of: stage, matching: find.byType(DecoratedBox)).first,
  );
  return (box.decoration as ShapeDecoration).color!.a;
}

void main() {
  testWidgets('rate and painted arc stay continuous on rapid retargets', (
    tester,
  ) async {
    await _pump(tester, _hero());
    await tester.pump(const Duration(milliseconds: 250));
    await _pump(tester, _hero(progress: _sample));
    await tester.pump(const Duration(milliseconds: 70));
    final firstRate = _rate(tester);
    final firstArc = _arcProgress(tester);
    expect(firstRate, inExclusiveRange(10, 80));
    expect(firstArc, inExclusiveRange(1 / 3, 0.5));

    const lower = SpeedProgress(SpeedPhase.download, 900, 1000, rate: 10);
    await _pump(tester, _hero(progress: lower));
    expect(_rate(tester), closeTo(firstRate, 0.1));
    expect(_arcProgress(tester), closeTo(firstArc, 0.000001));
    await tester.pump(const Duration(milliseconds: 35));
    expect(_rate(tester), inExclusiveRange(10, firstRate));
    expect(_arcProgress(tester), inExclusiveRange(firstArc, 1.9 / 3));

    final interrupted = _rate(tester);
    const higher = SpeedProgress(SpeedPhase.download, 950, 1000, rate: 100);
    await _pump(tester, _hero(progress: higher));
    expect(_rate(tester), closeTo(interrupted, 0.1));
    await tester.pump(const Duration(milliseconds: 250));
    expect(_rate(tester), 100);
    expect(_arcProgress(tester), closeTo(1.95 / 3, 0.000001));
    expect(tester.binding.transientCallbackCount, 0);
  });

  testWidgets('animated numbers reuse their resolved style each frame', (
    tester,
  ) async {
    await _pump(tester, _hero());
    await tester.pump(const Duration(milliseconds: 250));
    await _pump(tester, _hero(progress: _sample));
    await tester.pump(const Duration(milliseconds: 35));
    final first = tester.widget<Text>(find.byKey(_value));
    await tester.pump(const Duration(milliseconds: 35));
    final second = tester.widget<Text>(find.byKey(_value));
    expect(second.data, isNot(first.data));
    expect(identical(first.style, second.style), isTrue);
  });

  testWidgets('upload and result labels never inherit the previous rate', (
    tester,
  ) async {
    await _pump(tester, _hero(progress: _sample));
    await tester.pump(const Duration(milliseconds: 250));
    final downloadArc = _arcProgress(tester);
    const upload = SpeedProgress(SpeedPhase.upload, 0, 1000, rate: 2);
    await _pump(tester, _hero(progress: upload));
    expect(_rate(tester), 2);
    expect(find.text('Upload'), findsNWidgets(2));
    expect(_arcProgress(tester), closeTo(downloadArc, 0.000001));

    await tester.pump(const Duration(milliseconds: 70));
    final uploadArc = _arcProgress(tester);
    const result = SpeedResult(
      SpeedSample(1000000, Duration(seconds: 1)),
      SpeedSample(500000, Duration(seconds: 1)),
    );
    await _pump(tester, _hero(busy: false, result: result));
    expect(_rate(tester), 8);
    expect(find.text('Result'), findsOneWidget);
    expect(_arcProgress(tester), closeTo(uploadArc, 0.000001));
  });

  testWidgets('runtime reduced motion snaps all gauge motion without replay', (
    tester,
  ) async {
    await _pump(
      tester,
      _hero(progress: const SpeedProgress(SpeedPhase.response, 0, 3)),
    );
    await tester.pump(const Duration(milliseconds: 250));
    await _pump(tester, _hero(progress: _sample));
    await tester.pump(const Duration(milliseconds: 70));
    expect(_rate(tester), inExclusiveRange(0, 80));
    expect(_arcProgress(tester), inExclusiveRange(0, 0.5));
    expect(_stageAlpha(tester, 1), inExclusiveRange(0, 0.14));
    final action = tester.element(find.byKey(_action));

    await _pump(tester, _hero(progress: _sample), reducedMotion: true);
    expect(_rate(tester), 80);
    expect(_arcProgress(tester), closeTo(0.5, 0.000001));
    expect(_stageAlpha(tester, 1), closeTo(0.15, 0.005));
    expect(identical(action, tester.element(find.byKey(_action))), isTrue);
    await tester.pump(const Duration(milliseconds: 250));
    expect(tester.binding.transientCallbackCount, 0);

    await _pump(tester, _hero(progress: _sample));
    expect(_rate(tester), 80);
    expect(_arcProgress(tester), closeTo(0.5, 0.000001));
    await tester.pump(const Duration(milliseconds: 35));
    expect(_rate(tester), 80);
    expect(_stageAlpha(tester, 1), closeTo(0.15, 0.005));
  });

  testWidgets(
    'TickerMode snaps updates while hidden and resumes at latest value',
    (tester) async {
      await _pump(tester, _hero());
      await tester.pump(const Duration(milliseconds: 250));
      await _pump(tester, _hero(progress: _sample));
      await tester.pump(const Duration(milliseconds: 70));
      expect(_rate(tester), inExclusiveRange(0, 80));
      await _pump(tester, _hero(progress: _sample), tickers: false);
      expect(_rate(tester), 80);
      expect(_arcProgress(tester), closeTo(0.5, 0.000001));

      const latest = SpeedProgress(SpeedPhase.download, 900, 1000, rate: 120);
      await _pump(tester, _hero(progress: latest), tickers: false);
      expect(_rate(tester), 120);
      expect(_arcProgress(tester), closeTo(1.9 / 3, 0.000001));
      await tester.pump(const Duration(milliseconds: 250));
      expect(tester.binding.transientCallbackCount, 0);

      await _pump(tester, _hero(progress: latest));
      expect(_rate(tester), 120);
      expect(_arcProgress(tester), closeTo(1.9 / 3, 0.000001));
      await tester.pump(const Duration(milliseconds: 35));
      expect(_rate(tester), 120);
      expect(_arcProgress(tester), closeTo(1.9 / 3, 0.000001));
    },
  );

  testWidgets(
    'reduced motion follows every sample and current locale immediately',
    (tester) async {
      const first = SpeedProgress(SpeedPhase.download, 500, 1000, rate: 12.5);
      await _pump(tester, _hero(progress: first), reducedMotion: true);
      expect(find.text('12.5'), findsOneWidget);
      expect(_arcProgress(tester), closeTo(0.5, 0.000001));

      await _pump(
        tester,
        _hero(progress: first),
        reducedMotion: true,
        locale: const Locale('fr'),
      );
      await tester.pump();
      expect(find.text('12,5'), findsOneWidget);
      const next = SpeedProgress(SpeedPhase.download, 750, 1000, rate: 3.5);
      await _pump(
        tester,
        _hero(progress: next),
        reducedMotion: true,
        locale: const Locale('fr'),
      );
      expect(find.text('3,5'), findsOneWidget);
      expect(_arcProgress(tester), closeTo(1.75 / 3, 0.000001));
    },
  );

  testWidgets(
    'error and cancel semantics replace a moving sample immediately',
    (tester) async {
      final semantics = tester.ensureSemantics();
      try {
        final errorLabel = RegExp(r'^Error(?:\n|$)');
        await _pump(tester, _hero(progress: _sample));
        await tester.pump(const Duration(milliseconds: 70));
        await _pump(tester, _hero(busy: false, failed: true));
        expect(find.byKey(_value), findsNothing);
        expect(find.text('Error'), findsOneWidget);
        expect(find.bySemanticsLabel(errorLabel), findsOneWidget);
        expect(find.text('speed.cloudflare.com'), findsOneWidget);
        expect(find.text('Upload'), findsOneWidget);

        await _pump(tester, _hero(busy: false));
        expect(find.text('Error'), findsNothing);
        expect(find.bySemanticsLabel(errorLabel), findsNothing);
        expect(find.text('Ready to test'), findsOneWidget);
        expect(find.byKey(_value), findsNothing);
      } finally {
        semantics.dispose();
      }
    },
  );

  testWidgets(
    'settings resize smoothly and remove interactive controls immediately',
    (tester) async {
      ToolboxSpeedContext panel(bool busy) => ToolboxSpeedContext(
        options: const SpeedOptions(),
        busy: busy,
        onChange: (_) {},
      );
      final contextPanel = find.byType(ToolboxSpeedContext);
      const source = ValueKey('toolbox-speed-source');
      await _pump(tester, panel(true));
      final compact = tester.getSize(contextPanel).height;
      await _pump(tester, panel(false));
      expect(find.byKey(source), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 250));
      final expanded = tester.getSize(contextPanel).height;
      expect(expanded, isNot(compact));
      final sourceElement = tester.element(find.byKey(source));
      await _pump(tester, panel(false), reducedMotion: true);
      expect(
        identical(sourceElement, tester.element(find.byKey(source))),
        isTrue,
      );
      await _pump(tester, panel(false));

      await _pump(tester, panel(true));
      expect(find.byKey(source), findsNothing);
      await tester.pump(const Duration(milliseconds: 60));
      final intermediate = tester.getSize(contextPanel).height;
      final bounds = [compact, expanded]..sort();
      expect(intermediate, inExclusiveRange(bounds[0], bounds[1]));
      await _pump(tester, panel(true), reducedMotion: true);
      expect(tester.getSize(contextPanel).height, closeTo(compact, 0.01));
      expect(tester.takeException(), isNull);
    },
  );
}
