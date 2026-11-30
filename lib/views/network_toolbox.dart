import 'dart:math' as math;

import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/features/network_toolbox/module_card.dart';
import 'package:fl_clash/features/network_toolbox/motion.dart';
import 'package:fl_clash/features/network_toolbox/summaries.dart';
import 'package:fl_clash/features/network_toolbox/value_motion.dart';
import 'package:fl_clash/models/toolbox_layout.dart';
import 'package:fl_clash/providers/config.dart';
import 'package:fl_clash/providers/network_diagnostics.dart';
import 'package:fl_clash/providers/providers.dart' show appVisibleProvider;
import 'package:fl_clash/providers/route_state.dart';
import 'package:fl_clash/providers/toolbox_dns_summary.dart';
import 'package:fl_clash/providers/toolbox_tool_summary.dart';
import 'package:fl_clash/providers/traffic_history.dart';
import 'package:fl_clash/ui/icons/icons.dart';
import 'package:fl_clash/views/dns_lookup.dart';
import 'package:fl_clash/views/exit_ip.dart';
import 'package:fl_clash/views/iperf3.dart';
import 'package:fl_clash/views/local_ping.dart';
import 'package:fl_clash/views/mrs_lookup.dart';
import 'package:fl_clash/views/nat_detection.dart';
import 'package:fl_clash/views/network_diagnostics.dart';
import 'package:fl_clash/views/observed_dns.dart';
import 'package:fl_clash/views/route_trace.dart';
import 'package:fl_clash/views/speed_test.dart';
import 'package:fl_clash/views/traffic_statistics.dart';
import 'package:fl_clash/widgets/widgets.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

class NetworkToolboxView extends ConsumerStatefulWidget {
  const NetworkToolboxView({super.key});

  @override
  ConsumerState<NetworkToolboxView> createState() => _NetworkToolboxViewState();
}

class _NetworkToolboxViewState extends ConsumerState<NetworkToolboxView>
    with SingleTickerProviderStateMixin {
  ScrollController? _scroll;
  late final RouteTracker _routes;
  late final AnimationController _entrance;
  late final List<Animation<double>> _cardEntrances;
  _ResizeSession? _resize;
  ToolboxLayout? _draft;
  bool _pageActive = true;
  bool _ignoreUntilRelease = false;

  @override
  void initState() {
    super.initState();
    _routes = ref.read(routeTrackerProvider.notifier)..attach();
    _entrance = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 420),
    );
    _cardEntrances = [
      for (final module in ToolboxModuleId.values)
        _entrance.drive(
          CurveTween(
            curve: Interval(
              module.index * 0.042,
              0.62 + module.index * 0.042,
              curve: Curves.easeOutCubic,
            ),
          ),
        ),
    ];
    ref.listenManual(appVisibleProvider, (_, visible) {
      if (!visible) _cancelResize();
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _scroll ??= sheetScrollController(context);
    _pageActive =
        PageActivityScope.isActiveOf(context) &&
        TickerMode.valuesOf(context).enabled &&
        ModalRoute.isCurrentOf(context) != false;
    if (!_pageActive && _resize != null) _clearResize(interrupted: true);
    if (!_pageActive || MediaQuery.disableAnimationsOf(context)) {
      _entrance.value = 1;
    } else if (_entrance.isDismissed) {
      _entrance.forward();
    }
  }

  @override
  void dispose() {
    _entrance.dispose();
    _routes.detach();
    _scroll?.dispose();
    super.dispose();
  }

  ToolboxLayout _readLayout() =>
      ToolboxLayout.decode(ref.read(appSettingProvider).toolboxLayoutJson);

  void _save(ToolboxLayout layout) {
    if (layout == _readLayout()) return;
    ref
        .read(appSettingProvider.notifier)
        .update((state) => state.copyWith(toolboxLayoutJson: layout.encode()));
  }

  void _clearResize({bool interrupted = false}) {
    _resize = null;
    _draft = null;
    _ignoreUntilRelease = interrupted;
  }

  void _cancelResize() {
    if (_resize != null && mounted) {
      setState(() => _clearResize(interrupted: true));
    }
  }

  void _move(ToolboxCardPlacement placement, int columns, Offset delta) {
    if (!_pageActive || _ignoreUntilRelease) return;
    final module = placement.moduleId;
    final session = _resize ??= _ResizeSession(
      module,
      _readLayout(),
      growInward:
          placement.column > 0 &&
          placement.column + placement.columnSpan == columns,
    );
    if (session.module != module) return;
    final next = session.sizeFor(delta, allowExtraWide: columns >= 4);
    final draft = session.start.withSize(module, next);
    if (draft != (_draft ?? session.start)) {
      setState(() => _draft = draft);
    }
  }

  void _finish(ToolboxModuleId module, bool commit) {
    final session = _resize;
    if (session != null && session.module != module) return;
    final draft = _draft;
    final shouldSave =
        commit &&
        _pageActive &&
        session != null &&
        draft != null &&
        _readLayout() == session.start;
    setState(_clearResize);
    if (shouldSave) _save(draft);
  }

  void _next(ToolboxModuleId module, List<ToolboxCardSize> sizes) {
    if (_resize != null || !_pageActive || _ignoreUntilRelease) return;
    final layout = _readLayout();
    final sizesIndex = sizes.indexOf(layout.sizeOf(module));
    _save(layout.withSize(module, sizes[(sizesIndex + 1) % sizes.length]));
  }

  Widget _pageFor(ToolboxModuleId module) => switch (module) {
    ToolboxModuleId.exitIp => const ExitIpView(),
    ToolboxModuleId.dnsLookup => const DnsLookupView(),
    ToolboxModuleId.trafficStatistics => const TrafficStatisticsView(),
    ToolboxModuleId.routeTrace => const RouteTraceView(),
    ToolboxModuleId.localPing => const LocalPingView(),
    ToolboxModuleId.mrsLookup => const MrsLookupView(),
    ToolboxModuleId.iperf3 => const Iperf3View(),
    ToolboxModuleId.natDetection => const NatDetectionView(),
    ToolboxModuleId.speedTest => const SpeedTestView(),
  };

  Widget _additionalChecks(BuildContext context, bool canReset) {
    final l10n = context.appLocalizations;
    return generateSection(
      title: l10n.toolboxAdditionalChecks,
      items: [
        ListItem.open(
          key: const ValueKey('toolbox-node-delay'),
          leading: const GlyphIcon(AppGlyphs.proxies),
          title: Text(l10n.toolboxNodeDelay),
          widget: const NodeDelayTestView(),
        ),
        ListItem.open(
          key: const ValueKey('toolbox-observed-dns'),
          leading: const GlyphIcon(AppGlyphs.dns),
          title: Text(l10n.toolboxObservedDns),
          widget: const ObservedDnsView(),
        ),
        if (canReset)
          ListItem(
            key: const ValueKey('toolbox-reset-layout'),
            leading: const GlyphIcon(AppGlyphs.reset),
            title: Text(l10n.toolboxResetLayout),
            onTap: () => _save(ToolboxLayout.defaults()),
          ),
      ],
    );
  }

  Widget _summary(ToolboxModuleId module, ToolboxCardSize size) {
    return Consumer(
      builder: (context, ref, _) {
        switch (module) {
          case ToolboxModuleId.exitIp:
            return ToolboxExitSummary(
              size: size,
              route: ref.watch(routeTrackerProvider),
              state: ref.watch(networkDiagnosticsProvider),
              hideIp: ref.watch(
                appSettingProvider.select((state) => state.hideIp),
              ),
            );
          case ToolboxModuleId.dnsLookup:
            return ToolboxDnsSummaryCard(
              route: ref.watch(routeTrackerProvider),
              summary: ref.watch(toolboxDnsSummaryProvider),
            );
          case ToolboxModuleId.trafficStatistics:
            final store = ref.watch(trafficHistoryProvider);
            return ListenableBuilder(
              listenable: store,
              builder: (_, _) =>
                  ToolboxTrafficSummary(size: size, store: store),
            );
          default:
            final result = ref.watch(
              toolboxToolSummaryProvider.select((values) => values[module]),
            );
            return SizedBox.expand(
              child: ToolboxResultTransition(
                stateKey: result,
                child: Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: Text(
                    result ?? context.appLocalizations.diagnosticsNotRun,
                    key: ValueKey(result),
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: AppTextStyle.footnote
                        .of(context)
                        .copyWith(color: context.colorScheme.onSurfaceVariant),
                  ),
                ),
              ),
            );
        }
      },
    );
  }

  Widget _grid(ToolboxLayout layout) => LayoutBuilder(
    builder: (context, constraints) {
      const gap = 10.0;
      final scale = math.max(
        1.0,
        MediaQuery.textScalerOf(context).scale(15) / 15,
      );
      // Four logical tracks give two 1×2 cards per row; switch to one visual
      // column for narrow windows / large text without changing stored sizes.
      final columns = constraints.maxWidth >= (280 * scale + gap) ? 4 : 2;
      final useMotion = !MediaQuery.disableAnimationsOf(context);
      final cellWidth = math.max(
        1.0,
        (constraints.maxWidth - gap * (columns - 1)) / columns,
      );
      final rowHeight = 120 * scale;
      final placements = layout.pack(columnCount: columns);
      final rows = placements.fold(
        0,
        (int count, item) => math.max(count, item.row + item.rowSpan),
      );
      final active = _resize?.module;
      final ordered = [
        ...placements.where((item) => item.moduleId != active),
        ...placements.where((item) => item.moduleId == active),
      ];
      return ToolboxValueMotion<double>(
        key: const ValueKey('toolbox-grid'),
        duration: const Duration(milliseconds: 210),
        curve: Curves.easeOutCubic,
        value: rows * (rowHeight + gap) - gap,
        tween: (value) => Tween(begin: value),
        builder: (_, height, child) => SizedBox(height: height, child: child),
        child: Stack(
          clipBehavior: Clip.hardEdge,
          children: [
            for (final item in ordered)
              ToolboxValueMotion<Rect>(
                key: ValueKey('toolbox-placement-${item.moduleId.id}'),
                duration: const Duration(milliseconds: 210),
                curve: Curves.easeOutCubic,
                value: Rect.fromLTWH(
                  item.column * (cellWidth + gap),
                  item.row * (rowHeight + gap),
                  item.columnSpan * (cellWidth + gap) - gap,
                  item.rowSpan * (rowHeight + gap) - gap,
                ),
                tween: (value) => RectTween(begin: value),
                builder: (_, rect, child) =>
                    Positioned.fromRect(rect: rect, child: child!),
                child: RepaintBoundary(
                  child: LayoutBuilder(
                    builder: (context, currentBounds) {
                      final module = item.moduleId;
                      final sizes = [
                        for (final size in ToolboxCardSize.values)
                          if (module.allows(size) && size.columns <= columns)
                            size,
                      ];
                      final displayed =
                          item.size == ToolboxCardSize.large &&
                              currentBounds.maxHeight < rowHeight * 1.8
                          ? ToolboxCardSize.wide
                          : item.size == ToolboxCardSize.extraWide &&
                                currentBounds.maxWidth < 3.5 * cellWidth
                          ? ToolboxCardSize.wide
                          : item.size;
                      return ToolboxModuleCard(
                        module: module,
                        size: item.size,
                        summary: MemoBuilder(
                          inputs: [module, displayed],
                          builder: (_) => _summary(module, displayed),
                        ),
                        page: _pageFor(module),
                        entrance: useMotion
                            ? _cardEntrances[layout.moduleOrder.indexOf(module)]
                            : null,
                        onNextSize: sizes.length > 1
                            ? () => _next(module, sizes)
                            : null,
                        onResize: (delta) => _move(item, columns, delta),
                        onResizeFinished: (commit) => _finish(module, commit),
                      );
                    },
                  ),
                ),
              ),
          ],
        ),
      );
    },
  );

  @override
  Widget build(BuildContext context) {
    final l10n = context.appLocalizations;
    final saved = ToolboxLayout.decode(
      ref.watch(appSettingProvider.select((state) => state.toolboxLayoutJson)),
    );
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape): _cancelResize,
      },
      child: Focus(
        autofocus: true,
        onFocusChange: (focused) {
          if (!focused) _cancelResize();
        },
        child: Scaffold(
          title: l10n.networkToolbox,
          leadingTitleGap: 8,
          body: Builder(
            builder: (context) => PrismListView(
              key: const ValueKey('network-toolbox-list'),
              controller: _scroll,
              padding: context.listInsets.page(
                top: context.sectionsTopPadding + 12,
                bottom: 24 + context.bottomInset,
              ),
              itemCount: 1,
              itemBuilder: (context, _) => Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 840),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _grid(_draft ?? saved),
                      const SizedBox(height: 24),
                      _additionalChecks(
                        context,
                        saved != ToolboxLayout.defaults(),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ResizeSession {
  _ResizeSession(this.module, this.start, {required this.growInward});
  final ToolboxModuleId module;
  final ToolboxLayout start;
  final bool growInward;
  int _xDirection = 0;
  int _yDirection = 0;
  bool _horizontal = false;

  int _direction(double delta, int previous) {
    if (delta >= 38) return 1;
    if (delta <= -38) return -1;
    if (previous > 0 && delta > 24) return 1;
    if (previous < 0 && delta < -24) return -1;
    return 0;
  }

  ToolboxCardSize sizeFor(Offset delta, {required bool allowExtraWide}) {
    final from = start.sizeOf(module);
    final x = delta.dx;
    final y = delta.dy;
    _xDirection = _direction(x, _xDirection);
    _yDirection = _direction(y, _yDirection);
    _horizontal =
        _xDirection != 0 && x.abs() > y.abs() * (_horizontal ? 1 / 1.20 : 1.20);
    final canWiden = allowExtraWide && module.allows(ToolboxCardSize.extraWide);
    final outward = growInward ? _xDirection < 0 : _xDirection > 0;
    if (from == ToolboxCardSize.extraWide) {
      if (_yDirection > 0 &&
          !_horizontal &&
          module.allows(ToolboxCardSize.large)) {
        return ToolboxCardSize.large;
      }
      if ((_horizontal && _xDirection < 0) || _yDirection < 0) {
        return ToolboxCardSize.wide;
      }
    } else if (_horizontal && outward && canWiden) {
      return ToolboxCardSize.extraWide;
    } else if (_yDirection > 0 && module.allows(ToolboxCardSize.large)) {
      return ToolboxCardSize.large;
    } else if (from == ToolboxCardSize.large &&
        (_yDirection < 0 || (_horizontal && !outward))) {
      return ToolboxCardSize.wide;
    }
    return from;
  }
}
