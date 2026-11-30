import 'dart:async';
import 'dart:io';

import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/models/toolbox_layout.dart';
import 'package:fl_clash/providers/providers.dart' show appVisibleProvider;
import 'package:fl_clash/providers/toolbox_tool_summary.dart';
import 'package:fl_clash/ui/icons/icons.dart';
import 'package:fl_clash/widgets/widgets.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import 'motion.dart';
import 'probe_run.dart';

String probeNumber(BuildContext context, num value, {int digits = 1}) =>
    (NumberFormat.decimalPattern(Localizations.localeOf(context).toString())
          ..minimumFractionDigits = digits
          ..maximumFractionDigits = digits)
        .format(value);

String probeFailureLabel(BuildContext context, ProbeFailure failure) {
  final l10n = context.appLocalizations;
  return switch (failure) {
    ProbeFailure.cancelled => l10n.diagnosticsCancelled,
    ProbeFailure.unavailable => l10n.diagnosticsUnavailable,
    ProbeFailure.timeout => l10n.timeout,
    ProbeFailure.network => l10n.diagnosticsConnectError,
  };
}

abstract class ToolboxProbeState<W extends ConsumerStatefulWidget, R>
    extends ConsumerState<W> {
  ProbeRun? _active;
  ScrollController? _scroll;
  R? result;
  String? message;
  bool get busy => _active != null;
  bool _front = true;

  @override
  void initState() {
    super.initState();
    ref.listenManual(appVisibleProvider, (_, visible) {
      if (!visible) _active?.cancel();
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _scroll ??= sheetScrollController(context);
    _front =
        PageActivityScope.isActiveOf(context) &&
        TickerMode.valuesOf(context).enabled &&
        ModalRoute.isCurrentOf(context) != false;
    if (!_front) _active?.cancel();
  }

  @override
  void dispose() {
    _active?.cancel();
    _scroll?.dispose();
    super.dispose();
  }

  Future<void> perform(
    ToolboxModuleId module,
    Future<R> Function(ProbeRun) probe,
    String Function(R) summary,
  ) async {
    if (busy || !_front || !ref.read(appVisibleProvider)) return;
    FocusManager.instance.primaryFocus?.unfocus();
    final run = ProbeRun();
    setState(() {
      _active = run;
      result = null;
      message = null;
    });
    final card = ref.read(toolboxToolSummaryProvider.notifier);
    card.setResult(module, null);
    R? value;
    ProbeFailure? failure;
    try {
      value = await run.wait(probe(run));
      run.check();
    } on ProbeException catch (error) {
      value = null;
      failure = error.failure;
    } on TimeoutException {
      failure = ProbeFailure.timeout;
    } on IOException {
      failure = ProbeFailure.network;
    } finally {
      if (mounted && identical(_active, run)) {
        setState(() {
          _active = null;
          result = value;
          message = failure == null
              ? null
              : probeFailureLabel(context, failure);
        });
        if (value != null) card.setResult(module, summary(value));
      }
    }
  }

  Widget toolPage({
    required String id,
    required String title,
    required String scope,
    required VoidCallback start,
    Widget? form,
    Widget? report,
    String? busyLabel,
    String? startLabel,
    bool canStart = true,
    Widget Function(Widget action)? hero,
    double maxWidth = 928,
  }) {
    final l10n = context.appLocalizations;
    final action = TonalButton(
      key: ValueKey('$id-${busy ? 'cancel' : 'run'}'),
      glyph: busy
          ? AppGlyphs.close
          : (hero == null ? AppGlyphs.search : AppGlyphs.bolt),
      label: busy ? l10n.cancel : startLabel ?? l10n.start,
      onPressed: busy ? () => _active?.cancel() : (canStart ? start : null),
    );
    final showStatus = message != null || (hero == null && busy);
    return Scaffold(
      title: title,
      leadingTitleGap: 8,
      body: Builder(
        builder: (bodyContext) => PrismListView(
          key: ValueKey('$id-list'),
          controller: _scroll,
          padding: bodyContext.listInsets.page(
            top: bodyContext.sectionsTopPadding + 12,
            bottom: 24 + bodyContext.bottomInset,
          ),
          itemCount: 1,
          itemBuilder: (context, _) => Center(
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: maxWidth),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: 16,
                children: [
                  if (hero == null) ...[
                    Text(scope, style: context.listCaptionStyle),
                    ?form,
                    Align(
                      alignment: AlignmentDirectional.centerEnd,
                      child: action,
                    ),
                  ] else ...[
                    ?form,
                    hero(action),
                  ],
                  ToolboxResultTransition(
                    key: ValueKey('$id-result-transition'),
                    stateKey: (busy, message, result != null),
                    animate: message == null,
                    child: report == null && !showStatus
                        ? null
                        : Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            spacing: 16,
                            children: [
                              ?report,
                              if (showStatus)
                                Card(
                                  key: ValueKey(
                                    '$id-${busy ? 'running' : 'message'}',
                                  ),
                                  inert: true,
                                  radius: AppCorner.lg,
                                  padding: const EdgeInsets.all(16),
                                  child: Row(
                                    spacing: 10,
                                    children: [
                                      if (busy)
                                        const RepaintBoundary(
                                          child: ActivityIndicator(size: 18),
                                        ),
                                      Expanded(
                                        child: Semantics(
                                          liveRegion: true,
                                          child: Text(
                                            busy
                                                ? busyLabel ??
                                                      l10n.diagnosticsChecking
                                                : message!,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                            ],
                          ),
                  ),
                  if (hero != null && scope.isNotEmpty)
                    Text(scope, style: context.listCaptionStyle),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class ToolboxProbeReport extends StatelessWidget {
  const ToolboxProbeReport({super.key, required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Card(
    inert: true,
    radius: AppCorner.lg,
    padding: const EdgeInsets.all(16),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          context.appLocalizations.result,
          style: AppTextStyle.headline.of(context),
        ),
        const SizedBox(height: 6),
        ...children,
      ],
    ),
  );
}
