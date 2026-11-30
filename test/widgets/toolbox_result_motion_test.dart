import 'package:fl_clash/features/network_toolbox/motion.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

Widget _host({
  Object? stateKey = 'result',
  String? text = 'current result',
  Key? resultKey = const ValueKey('result-probe'),
  double height = 80,
  double? boxHeight,
  bool disabled = false,
  bool ticker = true,
  bool animate = true,
  FocusNode? focusNode,
}) {
  return MediaQuery(
    data: MediaQueryData(disableAnimations: disabled),
    child: Directionality(
      textDirection: TextDirection.ltr,
      child: TickerMode(
        enabled: ticker,
        child: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: 240,
            height: boxHeight,
            child: ToolboxResultTransition(
              stateKey: stateKey,
              animate: animate,
              child: text == null
                  ? null
                  : _ResultProbe(
                      key: resultKey,
                      text: text,
                      height: height,
                      focusNode: focusNode,
                    ),
            ),
          ),
        ),
      ),
    ),
  );
}

double _opacity(WidgetTester tester) {
  final fade = find.descendant(
    of: find.byType(ToolboxResultTransition),
    matching: find.byType(FadeTransition),
  );
  return tester.widget<FadeTransition>(fade).opacity.value;
}

double _height(WidgetTester tester) {
  return tester.getSize(find.byType(ToolboxResultTransition)).height;
}

class _ResultProbe extends StatefulWidget {
  const _ResultProbe({
    super.key,
    required this.text,
    required this.height,
    this.focusNode,
  });

  final String text;
  final double height;
  final FocusNode? focusNode;

  @override
  State<_ResultProbe> createState() => _ResultProbeState();
}

class _ResultProbeState extends State<_ResultProbe> {
  @override
  Widget build(BuildContext context) {
    return Focus(
      focusNode: widget.focusNode,
      child: SizedBox(height: widget.height, child: Text(widget.text)),
    );
  }
}

class _ProgressProbe extends StatefulWidget {
  const _ProgressProbe({super.key});

  @override
  State<_ProgressProbe> createState() => _ProgressProbeState();
}

class _ProgressProbeState extends State<_ProgressProbe>
    with SingleTickerProviderStateMixin {
  late final _ticker = createTicker((_) => frames++);
  int frames = 0;

  @override
  void initState() {
    super.initState();
    _ticker.start();
  }

  @override
  void dispose() {
    _ticker.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => const SizedBox(height: 80);
}

void main() {
  testWidgets(
    'new results fade in and remove the previous result immediately',
    (tester) async {
      await tester.pumpWidget(_host(stateKey: 'first', text: 'private first'));
      expect(_opacity(tester), 1);

      await tester.pumpWidget(_host(stateKey: 'second', text: 'public second'));
      expect(find.text('private first', skipOffstage: false), findsNothing);
      expect(find.text('public second'), findsOneWidget);
      expect(_opacity(tester), lessThan(1));
      await tester.pump(const Duration(milliseconds: 45));
      expect(_opacity(tester), inExclusiveRange(0, 1));
      await tester.pump(const Duration(milliseconds: 200));
      expect(_opacity(tester), 1);
      expect(tester.binding.transientCallbackCount, 0);
    },
  );

  for (final mode in ['reduced motion', 'ticker mode', 'animate flag']) {
    testWidgets('$mode snaps an active fade without replay or remount', (
      tester,
    ) async {
      final focus = FocusNode(debugLabel: mode);
      addTearDown(focus.dispose);
      Widget host({bool enabled = true, String state = 'second'}) {
        return _host(
          stateKey: state,
          text: state,
          disabled: !enabled && mode == 'reduced motion',
          ticker: enabled || mode != 'ticker mode',
          animate: enabled || mode != 'animate flag',
          focusNode: focus,
        );
      }

      await tester.pumpWidget(host(state: 'first'));
      await tester.pumpWidget(host());
      await tester.pump(const Duration(milliseconds: 45));
      expect(_opacity(tester), inExclusiveRange(0, 1));
      focus.requestFocus();
      await tester.pump();
      expect(focus.hasFocus, isTrue);
      final state = tester.state<_ResultProbeState>(find.byType(_ResultProbe));

      await tester.pumpWidget(host(enabled: false));
      expect(_opacity(tester), 1);
      expect(tester.binding.transientCallbackCount, 0);
      expect(tester.state(find.byType(_ResultProbe)), same(state));
      expect(focus.hasFocus, isTrue);
      await tester.pump(const Duration(milliseconds: 10));
      await tester.pumpWidget(host());
      expect(_opacity(tester), 1);
      expect(tester.state(find.byType(_ResultProbe)), same(state));
      expect(focus.hasFocus, isTrue);
      await tester.pump(const Duration(milliseconds: 40));
      expect(_opacity(tester), 1);

      await tester.pumpWidget(host(state: 'third'));
      expect(_opacity(tester), lessThan(1));
      await tester.pump(const Duration(milliseconds: 200));
      expect(_opacity(tester), 1);
    });

    testWidgets('$mode snaps an active resize without restoring its old size', (
      tester,
    ) async {
      Widget host({bool enabled = true, double height = 200}) {
        return _host(
          height: height,
          disabled: !enabled && mode == 'reduced motion',
          ticker: enabled || mode != 'ticker mode',
          animate: enabled || mode != 'animate flag',
        );
      }

      await tester.pumpWidget(host(height: 80));
      final state = tester.state<_ResultProbeState>(find.byType(_ResultProbe));
      await tester.pumpWidget(host());
      await tester.pump(const Duration(milliseconds: 45));
      expect(_height(tester), inExclusiveRange(80, 200));
      await tester.pumpWidget(host(enabled: false));
      expect(_height(tester), closeTo(200, 0.001));
      expect(tester.binding.transientCallbackCount, 0);
      await tester.pump(const Duration(milliseconds: 10));
      await tester.pumpWidget(host());
      expect(_height(tester), closeTo(200, 0.001));
      expect(tester.state(find.byType(_ResultProbe)), same(state));
      await tester.pump(const Duration(milliseconds: 200));
      expect(_height(tester), closeTo(200, 0.001));
      expect(tester.binding.transientCallbackCount, 0);
      await tester.pumpWidget(host(height: 260));
      await tester.pump(const Duration(milliseconds: 45));
      expect(_height(tester), inExclusiveRange(200, 260));
    });

    testWidgets('$mode follows size changes while initially disabled', (
      tester,
    ) async {
      Widget host(
        double height, {
        bool enabled = false,
        String state = 'result',
      }) {
        return _host(
          stateKey: state,
          height: height,
          disabled: !enabled && mode == 'reduced motion',
          ticker: enabled || mode != 'ticker mode',
          animate: enabled || mode != 'animate flag',
        );
      }

      await tester.pumpWidget(host(80));
      final state = tester.state<_ResultProbeState>(find.byType(_ResultProbe));
      await tester.pumpWidget(host(200));
      expect(_height(tester), closeTo(200, 0.001));
      expect(tester.state(find.byType(_ResultProbe)), same(state));
      await tester.pumpWidget(host(120, state: 'latest'));
      expect(_height(tester), closeTo(120, 0.001));
      expect(_opacity(tester), 1);
      expect(tester.binding.transientCallbackCount, 0);
      await tester.pumpWidget(host(120, enabled: true, state: 'latest'));
      expect(_height(tester), closeTo(120, 0.001));
      expect(_opacity(tester), 1);
      await tester.pump(const Duration(milliseconds: 40));
      expect(_height(tester), closeTo(120, 0.001));
      expect(tester.binding.transientCallbackCount, 0);
    });
  }

  testWidgets('tight viewport constraints are not replayed as result sizes', (
    tester,
  ) async {
    await tester.pumpWidget(_host(boxHeight: 320));
    expect(_height(tester), 320);
    final state = tester.state<_ResultProbeState>(find.byType(_ResultProbe));
    await tester.pumpWidget(_host());
    expect(_height(tester), closeTo(80, 0.001));
    expect(tester.state(find.byType(_ResultProbe)), same(state));
    expect(tester.binding.transientCallbackCount, 0);
    await tester.pump(const Duration(milliseconds: 20));
    expect(_height(tester), closeTo(80, 0.001));
    await tester.pumpWidget(_host(height: 200));
    await tester.pump(const Duration(milliseconds: 45));
    expect(_height(tester), inExclusiveRange(80, 200));
  });

  testWidgets('child keys still start a fresh fade after reduced motion', (
    tester,
  ) async {
    Widget host(String value, {bool disabled = false}) {
      return _host(
        stateKey: null,
        resultKey: ValueKey(value),
        text: value,
        disabled: disabled,
      );
    }

    await tester.pumpWidget(host('first', disabled: true));
    await tester.pumpWidget(host('second', disabled: true));
    expect(_opacity(tester), 1);
    await tester.pumpWidget(host('second'));
    expect(_opacity(tester), 1);
    await tester.pumpWidget(host('third'));
    expect(_opacity(tester), lessThan(1));
    await tester.pump(const Duration(milliseconds: 45));
    expect(_opacity(tester), inExclusiveRange(0, 1));
  });

  testWidgets('fresh result keys do not revive a snapped resize', (
    tester,
  ) async {
    await tester.pumpWidget(_host(height: 80));
    await tester.pumpWidget(_host(height: 200));
    await tester.pump(const Duration(milliseconds: 45));
    await tester.pumpWidget(_host(height: 200, disabled: true));
    expect(_height(tester), closeTo(200, 0.001));
    await tester.pumpWidget(_host(height: 200));
    await tester.pumpWidget(_host(stateKey: 'fresh', height: 200));
    expect(_height(tester), closeTo(200, 0.001));
    expect(_opacity(tester), lessThan(1));
    await tester.pump(const Duration(milliseconds: 40));
    expect(_height(tester), closeTo(200, 0.001));
  });

  testWidgets('stopping result interpolation leaves child progress running', (
    tester,
  ) async {
    final progress = GlobalKey<_ProgressProbeState>();
    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(),
        child: Directionality(
          textDirection: TextDirection.ltr,
          child: ToolboxResultTransition(
            animate: false,
            child: _ProgressProbe(key: progress),
          ),
        ),
      ),
    );
    final frames = progress.currentState!.frames;
    await tester.pump(const Duration(milliseconds: 45));
    expect(progress.currentState!.frames, greaterThan(frames));
    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.binding.transientCallbackCount, 0);
  });

  testWidgets('unmounting an active result stops every local animation', (
    tester,
  ) async {
    await tester.pumpWidget(_host(stateKey: 'first', height: 80));
    await tester.pumpWidget(_host(stateKey: 'second', height: 200));
    await tester.pump(const Duration(milliseconds: 45));
    expect(_height(tester), inExclusiveRange(80, 200));
    expect(_opacity(tester), inExclusiveRange(0, 1));
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 200));
    expect(tester.binding.transientCallbackCount, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('clearing during a fade unmounts every previous private result', (
    tester,
  ) async {
    await tester.pumpWidget(_host(stateKey: 'first', text: 'private first'));
    await tester.pumpWidget(_host(stateKey: 'second', text: 'private second'));
    await tester.pump(const Duration(milliseconds: 45));
    final state = tester.state<_ResultProbeState>(find.byType(_ResultProbe));
    await tester.pumpWidget(_host(stateKey: 'cleared', text: null));
    expect(find.text('private first', skipOffstage: false), findsNothing);
    expect(find.text('private second', skipOffstage: false), findsNothing);
    expect(find.byType(_ResultProbe, skipOffstage: false), findsNothing);
    expect(state.mounted, isFalse);
    await tester.pumpWidget(_host(stateKey: 'public', text: 'public result'));
    expect(find.text('public result'), findsOneWidget);
    expect(find.text('private second', skipOffstage: false), findsNothing);
  });
}
