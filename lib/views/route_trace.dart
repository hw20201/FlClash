import 'dart:async';

import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/core/core.dart';
import 'package:fl_clash/features/form/form_row.dart';
import 'package:fl_clash/features/network_toolbox/rule_tools/page.dart';
import 'package:fl_clash/features/network_toolbox/rule_tools/route_probe.dart';
import 'package:fl_clash/features/network_toolbox/rule_tools/target.dart';
import 'package:fl_clash/models/toolbox_layout.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/providers/toolbox_tool_summary.dart';
import 'package:fl_clash/ui/icons/icons.dart';
import 'package:fl_clash/widgets/widgets.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

class RouteTraceView extends ConsumerStatefulWidget {
  const RouteTraceView({super.key});

  @override
  ConsumerState<RouteTraceView> createState() => _RouteTraceViewState();
}

class _RouteTraceViewState extends ConsumerState<RouteTraceView> {
  final _host = TextEditingController();
  final _port = TextEditingController(text: '443');
  late final RouteTracker _routes;
  CoreCancellationToken? _request;
  RouteProbeOutcome? _outcome;
  bool _pageActive = true;
  bool _invalid = false;
  bool _stale = false;

  static final _mixedPort = patchClashConfigProvider.select(
    (config) => config.mixedPort,
  );

  @override
  void initState() {
    super.initState();
    _routes = ref.read(routeTrackerProvider.notifier)..attach();
    ref.listenManual(routeTrackerProvider, (previous, next) {
      if (previous != null && previous != next) _invalidate();
    });
    ref.listenManual(_mixedPort, (previous, next) {
      if (previous != next) _invalidate();
    });
    ref.listenManual(appVisibleProvider, (_, visible) {
      if (!visible) _request?.cancel();
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _pageActive =
        PageActivityScope.isActiveOf(context) &&
        TickerMode.valuesOf(context).enabled;
    if (!_pageActive) _request?.cancel();
  }

  @override
  void dispose() {
    _request?.cancel();
    _routes.detach();
    _host.dispose();
    _port.dispose();
    super.dispose();
  }

  bool get _available {
    final route = ref.read(routeTrackerProvider);
    final port = ref.read(_mixedPort);
    return _pageActive &&
        ref.read(appVisibleProvider) &&
        !ref.read(safeModeProvider) &&
        !ref.read(coreStateSyncProvider).applying &&
        route.live &&
        route.synced &&
        route.proxied &&
        port > 0 &&
        port <= 65535;
  }

  void _publish(String? value) => ref
      .read(toolboxToolSummaryProvider.notifier)
      .setResult(ToolboxModuleId.routeTrace, value);

  void _invalidate() {
    if (!mounted || (_request == null && _outcome?.connection == null)) return;
    _request?.cancel();
    _publish(null);
    setState(() {
      _stale = true;
      _outcome = null;
    });
  }

  void _resetInput(String _) {
    _request?.cancel();
    if (!_invalid && !_stale && _outcome == null) return;
    setState(() {
      _invalid = false;
      _stale = false;
      _outcome = null;
    });
  }

  Future<void> _run() async {
    if (_request != null || !_available) return;
    FocusManager.instance.primaryFocus?.unfocus();
    final target = RuleToolTarget.parse(_host.text);
    final port = parseRoutePort(_port.text);
    if (target == null || port == null) {
      setState(() {
        _invalid = true;
        _outcome = null;
        _stale = false;
      });
      return;
    }
    final token = CoreCancellationToken();
    final route = ref.read(routeTrackerProvider);
    final mixedPort = ref.read(_mixedPort);
    bool isCurrent() =>
        mounted &&
        !token.isCancelled &&
        _available &&
        ref.read(routeTrackerProvider) == route &&
        ref.read(_mixedPort) == mixedPort;

    _publish(null);
    setState(() {
      _request = token;
      _invalid = false;
      _stale = false;
      _outcome = null;
    });
    try {
      final outcome = await observeToolboxRoute(
        core: ref.read(coreHandlerProvider).api,
        target: target,
        targetPort: port,
        mixedPort: mixedPort,
        credential: ref.read(hostCredentialProvider),
        cancellation: token,
        isCurrent: isCurrent,
      );
      if (!mounted || token.isCancelled) return;
      if (!isCurrent()) {
        _invalidate();
        return;
      }
      setState(() => _outcome = outcome);
      if (outcome.connection case ConnectionInfo(failure: null)) {
        _publish(context.appLocalizations.toolboxRouteObserved);
      }
    } finally {
      if (mounted) setState(() => _request = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.appLocalizations;
    ref.watch(routeTrackerProvider);
    ref.watch(appVisibleProvider);
    ref.watch(_mixedPort);
    final request = _request;
    final observation = _outcome?.connection;
    final headline = switch ((request, _invalid, _stale, _outcome?.status)) {
      (final _?, _, _, _) => l10n.loading,
      (_, true, _, _) => l10n.toolboxRouteInvalidTarget,
      (_, _, true, _) => l10n.toolboxSummaryStale,
      (_, _, _, RouteProbeStatus.noEvidence) => l10n.toolboxRouteNoEvidence,
      (_, _, _, RouteProbeStatus.observed) =>
        observation?.failure == null
            ? l10n.toolboxRouteObserved
            : l10n.toolboxRouteDialFailed,
      (_, _, _, RouteProbeStatus.unavailable) => l10n.diagnosticsUnavailable,
      _ => _available ? null : l10n.diagnosticsUnavailable,
    };
    return RuleToolPage(
      title: l10n.toolboxRouteTrace,
      sections: [
        generateSection(
          title: l10n.target,
          footer: l10n.toolboxRouteScope,
          items: [
            FormRow(
              title: l10n.host,
              invalid: _invalid && RuleToolTarget.parse(_host.text) == null,
              trailing: FormRowTextField(
                key: const ValueKey('route-trace-host'),
                controller: _host,
                hintText: 'example.com',
                autocorrect: false,
                keyboardType: TextInputType.url,
                textInputAction: TextInputAction.next,
                onChanged: _resetInput,
              ),
            ),
            FormRow(
              title: l10n.port,
              invalid: _invalid && parseRoutePort(_port.text) == null,
              trailing: FormRowTextField(
                key: const ValueKey('route-trace-port'),
                controller: _port,
                keyboardType: TextInputType.number,
                textInputAction: TextInputAction.go,
                onChanged: _resetInput,
                onFieldSubmitted: (_) => unawaited(_run()),
              ),
            ),
          ],
        ),
        Align(
          alignment: AlignmentDirectional.centerEnd,
          child: TonalButton(
            key: ValueKey(
              request == null ? 'route-trace-run' : 'route-trace-cancel',
            ),
            glyph: request == null ? AppGlyphs.link : AppGlyphs.close,
            label: request == null ? l10n.start : l10n.cancel,
            onPressed: request != null
                ? request.cancel
                : _available
                ? () => unawaited(_run())
                : null,
          ),
        ),
      ],
      result: headline == null
          ? null
          : RuleToolResultCard(
              key: const ValueKey('route-trace-result'),
              headline: headline,
              busy: request != null,
              positive: observation != null && observation.failure == null,
              error: _invalid || observation?.failure != null,
              fields: [
                if (observation != null) ...[
                  (
                    label: l10n.rule,
                    value: observation.rule.isEmpty
                        ? l10n.diagnosticsUnavailable
                        : [
                            observation.rule,
                            if (observation.rulePayload.isNotEmpty)
                              observation.rulePayload,
                          ].join(' · '),
                  ),
                  (
                    label: l10n.toolboxRouteChain,
                    value: observation.chains.isEmpty
                        ? l10n.diagnosticsUnavailable
                        : observation.chains.reversed.join(' → '),
                  ),
                  if (observation.destinationIp case final ip?)
                    (label: l10n.ipAddress, value: ip),
                ],
              ],
            ),
    );
  }
}
