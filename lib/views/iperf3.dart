import 'dart:async';

import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/features/form/form_row.dart';
import 'package:fl_clash/features/network_toolbox/iperf3_client.dart';
import 'package:fl_clash/features/network_toolbox/motion.dart';
import 'package:fl_clash/models/toolbox_layout.dart';
import 'package:fl_clash/providers/providers.dart' show appVisibleProvider;
import 'package:fl_clash/providers/toolbox_tool_summary.dart';
import 'package:fl_clash/ui/icons/icons.dart';
import 'package:fl_clash/widgets/widgets.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

class Iperf3View extends ConsumerStatefulWidget {
  const Iperf3View({super.key});

  @override
  ConsumerState<Iperf3View> createState() => _Iperf3ViewState();
}

class _Iperf3ViewState extends ConsumerState<Iperf3View> {
  final _host = TextEditingController();
  final _port = TextEditingController(text: '${Iperf3Request.defaultPort}');
  ScrollController? _scroll;
  Iperf3Direction _direction = Iperf3Direction.upload;
  int _seconds = 5;
  Iperf3Run? _active;
  Iperf3Result? _result;
  Iperf3Failure? _failure;
  bool _front = true;
  bool _invalidHost = false;
  bool _invalidPort = false;

  bool get _busy => _active != null;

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
    _host.dispose();
    _port.dispose();
    _scroll?.dispose();
    super.dispose();
  }

  void _configure(VoidCallback change) {
    if (_busy) return;
    setState(() {
      change();
      _result = null;
      _failure = null;
    });
  }

  Future<void> _start() async {
    if (_busy || !_front || !ref.read(appVisibleProvider)) return;
    final host = Iperf3Request.normalizeHost(_host.text);
    final port = int.tryParse(_port.text);
    final invalidPort = port == null || port < 1 || port > 65535;
    if (host == null || invalidPort) {
      setState(() {
        _invalidHost = host == null;
        _invalidPort = invalidPort;
        _failure = null;
        _result = null;
      });
      return;
    }
    FocusManager.instance.primaryFocus?.unfocus();
    final run = const Iperf3Client().start(
      Iperf3Request(
        host: host,
        port: port,
        direction: _direction,
        seconds: _seconds,
      ),
    );
    setState(() {
      _active = run;
      _failure = null;
      _result = null;
      _invalidHost = false;
      _invalidPort = false;
    });
    final summary = ref.read(toolboxToolSummaryProvider.notifier);
    summary.setResult(ToolboxModuleId.iperf3, null);

    Iperf3Result? result;
    Iperf3Failure? failure;
    try {
      result = await run.result;
    } on Iperf3Exception catch (error) {
      failure = error.kind;
    }
    if (!mounted || !identical(_active, run)) return;
    if (!_front || !ref.read(appVisibleProvider)) {
      result = null;
      failure = Iperf3Failure.cancelled;
    }
    setState(() {
      _active = null;
      _result = result;
      _failure = failure;
    });
    if (result != null) {
      summary.setResult(
        ToolboxModuleId.iperf3,
        _speed(context, result.receiver),
      );
    }
  }

  String? _message(BuildContext context) {
    final l10n = context.appLocalizations;
    if (_busy) return l10n.toolboxIperfRunning;
    if (_invalidHost) return l10n.toolboxIperfInvalidServer;
    if (_invalidPort) return l10n.toolboxIperfInvalidPort;
    return switch (_failure) {
      Iperf3Failure.cancelled => l10n.diagnosticsCancelled,
      Iperf3Failure.connection => l10n.toolboxIperfConnectionFailed,
      Iperf3Failure.protocol => l10n.toolboxIperfProtocolError,
      Iperf3Failure.timeout => l10n.toolboxIperfTimedOut,
      null => null,
    };
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.appLocalizations;
    return Scaffold(
      title: l10n.toolboxIperf3,
      leadingTitleGap: 8,
      resizeToAvoidBottomInset: true,
      body: Builder(
        builder: (context) => PrismListView(
          key: const ValueKey('iperf3-list'),
          controller: _scroll,
          padding: context.listInsets.page(
            top: context.contentTopPadding,
            bottom: 24 + context.bottomInset,
          ),
          itemCount: 1,
          itemBuilder: (_, _) => Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 928),
              child: _form(context),
            ),
          ),
        ),
      ),
    );
  }

  Widget _form(BuildContext context) {
    final l10n = context.appLocalizations;
    final message = _message(context);
    final result = _result;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 16,
      children: [
        Text(l10n.toolboxIperfNote, style: context.listCaptionStyle),
        ToolboxResultTransition(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 16,
            children: [
              generateSection(
                items: [
                  FormRow(
                    title: l10n.server,
                    invalid: _invalidHost,
                    trailing: _busy
                        ? Text(_host.text.trim())
                        : FormRowTextField(
                            key: const ValueKey('iperf3-host'),
                            controller: _host,
                            hintText: l10n.toolboxIperfServerHint,
                            keyboardType: TextInputType.url,
                            textInputAction: TextInputAction.next,
                            autocorrect: false,
                            inputFormatters: [
                              LengthLimitingTextInputFormatter(254),
                            ],
                            onChanged: (_) =>
                                _configure(() => _invalidHost = false),
                          ),
                  ),
                  FormRow(
                    title: l10n.port,
                    invalid: _invalidPort,
                    trailing: _busy
                        ? Text(_port.text)
                        : FormRowTextField(
                            key: const ValueKey('iperf3-port'),
                            controller: _port,
                            keyboardType: TextInputType.number,
                            textInputAction: TextInputAction.done,
                            autocorrect: false,
                            inputFormatters: [
                              FilteringTextInputFormatter.digitsOnly,
                              LengthLimitingTextInputFormatter(5),
                            ],
                            onChanged: (_) =>
                                _configure(() => _invalidPort = false),
                          ),
                  ),
                  if (_busy)
                    FormRow(
                      title: l10n.duration,
                      trailing: Text(l10n.secondsCount(_seconds)),
                    )
                  else
                    ListItem<int>.options(
                      title: Text(l10n.duration),
                      value: _seconds,
                      options: const [3, 5, 10],
                      textBuilder: l10n.secondsCount,
                      onChanged: (value) => _configure(() => _seconds = value),
                    ),
                ],
                footer: l10n.toolboxIperfLimits,
              ),
              Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: 8,
                children: [
                  Text(
                    l10n.toolboxIperfDirection,
                    style: context.listCaptionStyle,
                  ),
                  if (_busy)
                    generateSection(
                      items: [
                        ListItem(
                          title: Text(_directionLabel(context, _direction)),
                        ),
                      ],
                    )
                  else
                    SegmentedControl<Iperf3Direction>(
                      key: const ValueKey('iperf3-direction'),
                      size: TonalButtonSize.section,
                      stretches: true,
                      segments: [
                        for (final direction in Iperf3Direction.values)
                          (direction, _directionLabel(context, direction)),
                      ],
                      value: _direction,
                      onChanged: (value) =>
                          _configure(() => _direction = value),
                    ),
                ],
              ),
            ],
          ),
        ),
        Align(
          alignment: AlignmentDirectional.centerEnd,
          child: TonalButton(
            key: ValueKey(_busy ? 'iperf3-cancel' : 'iperf3-run'),
            glyph: _busy ? AppGlyphs.close : AppGlyphs.speed,
            label: _busy ? l10n.cancel : l10n.start,
            onPressed: _busy ? _active!.cancel : () => unawaited(_start()),
          ),
        ),
        ToolboxResultTransition(
          stateKey: (
            _busy,
            _failure,
            _invalidHost,
            _invalidPort,
            result != null,
          ),
          animate: !_invalidHost && !_invalidPort && _failure == null,
          child: result != null
              ? _Iperf3ResultCard(result: result)
              : message != null
              ? _status(context, message)
              : null,
        ),
      ],
    );
  }

  Widget _status(BuildContext context, String message) {
    final error =
        _invalidHost ||
        _invalidPort ||
        (_failure != null && _failure != Iperf3Failure.cancelled);
    return Card(
      key: ValueKey(_busy ? 'iperf3-running' : 'iperf3-message'),
      radius: AppCorner.xxl,
      inert: true,
      isError: error,
      padding: const EdgeInsets.all(16),
      child: Row(
        spacing: 10,
        children: [
          if (_busy && !MediaQuery.disableAnimationsOf(context))
            const RepaintBoundary(child: ActivityIndicator(size: 18))
          else if (_busy)
            const GlyphIcon(AppGlyphs.speed, size: 18),
          Expanded(child: Semantics(liveRegion: true, child: Text(message))),
        ],
      ),
    );
  }
}

String _directionLabel(BuildContext context, Iperf3Direction direction) =>
    direction == Iperf3Direction.upload
    ? context.appLocalizations.upload
    : context.appLocalizations.download;

String _number(BuildContext context, num value, int digits) =>
    (NumberFormat.decimalPattern(Localizations.localeOf(context).toString())
          ..minimumFractionDigits = digits
          ..maximumFractionDigits = digits)
        .format(value);

String _speed(BuildContext context, Iperf3Measurement measurement) => context
    .appLocalizations
    .toolboxIperfMbps(_number(context, measurement.megabitsPerSecond, 1));

class _Iperf3ResultCard extends StatelessWidget {
  const _Iperf3ResultCard({required this.result});

  final Iperf3Result result;

  @override
  Widget build(BuildContext context) {
    final l10n = context.appLocalizations;
    final colors = context.colorScheme;
    final glyph = result.direction == Iperf3Direction.upload
        ? AppGlyphs.arrowUp
        : AppGlyphs.arrowDown;
    return Semantics(
      liveRegion: true,
      child: Card(
        key: const ValueKey('iperf3-result'),
        inert: true,
        radius: AppCorner.xxl,
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 8,
          children: [
            Row(
              spacing: 8,
              children: [
                GlyphIcon(glyph, color: colors.primary, size: 18),
                Expanded(
                  child: Text(
                    '${l10n.toolboxIperfResult} · ${_directionLabel(context, result.direction)}',
                    style: AppTextStyle.headline.of(context),
                  ),
                ),
              ],
            ),
            Text(l10n.toolboxIperfReceiver, style: context.listCaptionStyle),
            Text(
              _speed(context, result.receiver),
              style: AppTextStyle.largeTitle
                  .of(context, emphasized: true)
                  .toTabular
                  .copyWith(color: colors.primary),
            ),
            Row(
              spacing: 12,
              children: [
                Expanded(child: Text(l10n.toolboxIperfSender)),
                Flexible(
                  child: Text(
                    _speed(context, result.sender),
                    textAlign: TextAlign.end,
                    style: AppTextStyle.headline.of(context).toTabular,
                  ),
                ),
              ],
            ),
            Text(
              l10n.toolboxIperfElapsed(
                _number(context, result.elapsed.inMicroseconds / 1000000, 2),
              ),
              style: context.listCaptionStyle.toTabular,
            ),
          ],
        ),
      ),
    );
  }
}
