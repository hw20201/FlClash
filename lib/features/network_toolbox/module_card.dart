import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/features/network_toolbox/decorations.dart';
import 'package:fl_clash/features/network_toolbox/value_motion.dart';
import 'package:fl_clash/models/toolbox_layout.dart';
import 'package:fl_clash/widgets/widgets.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

String toolboxSizeLabel(BuildContext context, ToolboxCardSize size) {
  final l10n = context.appLocalizations;
  return switch (size) {
    ToolboxCardSize.wide => l10n.toolboxSizeWide,
    ToolboxCardSize.large => l10n.toolboxSizeLarge,
    ToolboxCardSize.extraWide => l10n.toolboxSizeExtraWide,
  };
}

class ToolboxModuleCard extends StatelessWidget {
  const ToolboxModuleCard({
    super.key,
    required this.module,
    required this.size,
    required this.summary,
    required this.page,
    this.entrance,
    this.onResize,
    this.onResizeFinished,
    this.onNextSize,
  });

  final ToolboxModuleId module;
  final ToolboxCardSize size;
  final Widget summary;
  final Widget page;
  final Animation<double>? entrance;
  final ValueChanged<Offset>? onResize;
  final ValueChanged<bool>? onResizeFinished;
  final VoidCallback? onNextSize;

  String _title(BuildContext context) {
    final l10n = context.appLocalizations;
    return switch (module) {
      ToolboxModuleId.exitIp => l10n.toolboxExitIp,
      ToolboxModuleId.dnsLookup => l10n.dnsLookup,
      ToolboxModuleId.trafficStatistics => l10n.toolboxTrafficStatistics,
      ToolboxModuleId.routeTrace => l10n.toolboxRouteTrace,
      ToolboxModuleId.localPing => l10n.toolboxLocalPing,
      ToolboxModuleId.mrsLookup => l10n.toolboxMrsLookup,
      ToolboxModuleId.iperf3 => l10n.toolboxIperf3,
      ToolboxModuleId.natDetection => l10n.toolboxNatDetection,
      ToolboxModuleId.speedTest => l10n.toolboxSpeedTest,
    };
  }

  String get _cardKey => switch (module) {
    ToolboxModuleId.exitIp => 'toolbox-exit-ip',
    ToolboxModuleId.dnsLookup => 'toolbox-dns-lookup',
    ToolboxModuleId.trafficStatistics => 'toolbox-traffic',
    ToolboxModuleId.routeTrace => 'toolbox-route-trace',
    ToolboxModuleId.localPing => 'toolbox-local-ping',
    ToolboxModuleId.mrsLookup => 'toolbox-mrs-lookup',
    ToolboxModuleId.iperf3 => 'toolbox-iperf3',
    ToolboxModuleId.natDetection => 'toolbox-nat-detection',
    ToolboxModuleId.speedTest => 'toolbox-speed-test',
  };

  Widget _card(BuildContext context, VoidCallback open) => Card(
    key: ValueKey(_cardKey),
    shape: AppShape.lg,
    onPressed: open,
    child: ToolboxCardArt(
      module: module,
      shape: AppShape.lg,
      child: Padding(
        padding: Card.paddingOf(context, const EdgeInsets.all(12)),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 28),
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: Text(
                  _title(context),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: AppTextStyle.subheadline.of(context, emphasized: true),
                ),
              ),
            ),
            const SizedBox(height: 6),
            Expanded(
              child: Padding(
                padding: EdgeInsets.only(right: onNextSize == null ? 0 : 18),
                child: summary,
              ),
            ),
          ],
        ),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final content = Stack(
      fit: StackFit.expand,
      children: [
        if (context.isMobileView)
          OpenContainer<void>(
            closedShape: AppShape.lg,
            closedBuilder: (context, open) => _card(context, open),
            openBuilder: (_, _) => page,
          )
        else
          _card(
            context,
            () => showNestedExtend<void>(context, builder: (_) => page),
          ),
        if (onNextSize case final next?)
          Positioned(
            right: 0,
            bottom: 0,
            child: _ResizeHandle(
              key: ValueKey('toolbox-resize-handle-${module.id}'),
              tooltip:
                  '${_title(context)} · '
                  '${context.appLocalizations.toolboxCardSize}',
              value: toolboxSizeLabel(context, size),
              onTap: next,
              onMove: onResize!,
              onFinish: onResizeFinished!,
            ),
          ),
      ],
    );
    final animation = entrance ?? const AlwaysStoppedAnimation<double>(1);
    return FadeTransition(
      opacity: animation,
      child: SlideTransition(
        position: Tween(
          begin: const Offset(0, 0.05),
          end: Offset.zero,
        ).animate(animation),
        child: content,
      ),
    );
  }
}

class _ResizeHandle extends StatefulWidget {
  const _ResizeHandle({
    super.key,
    required this.tooltip,
    required this.value,
    required this.onTap,
    required this.onMove,
    required this.onFinish,
  });

  final String tooltip;
  final String value;
  final VoidCallback onTap;
  final ValueChanged<Offset> onMove;
  final ValueChanged<bool> onFinish;

  @override
  State<_ResizeHandle> createState() => _ResizeHandleState();
}

class _ResizeHandleState extends State<_ResizeHandle> {
  int? _pointer;
  Offset _origin = Offset.zero;
  bool _moved = false;
  bool _focused = false;

  void _finish(bool commit) {
    if (_pointer == null) return;
    final moved = _moved;
    setState(() {
      _pointer = null;
      _moved = false;
    });
    if (moved) {
      widget.onFinish(commit);
    } else if (commit) {
      widget.onTap();
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colorScheme;
    final active = _pointer != null || _focused;
    return Semantics(
      button: true,
      label: widget.tooltip,
      value: widget.value,
      onTap: widget.onTap,
      child: FocusableActionDetector(
        onShowFocusHighlight: (focused) => setState(() => _focused = focused),
        shortcuts: {
          const SingleActivator(LogicalKeyboardKey.enter):
              const ActivateIntent(),
          const SingleActivator(LogicalKeyboardKey.space):
              const ActivateIntent(),
        },
        actions: {
          ActivateIntent: CallbackAction<ActivateIntent>(
            onInvoke: (_) {
              widget.onTap();
              return null;
            },
          ),
        },
        child: MouseRegion(
          cursor: SystemMouseCursors.resizeDownRight,
          // The hit target alone owns its drag, including vertical/diagonal
          // movement. The surrounding list and card body continue to scroll.
          child: RawGestureDetector(
            behavior: HitTestBehavior.opaque,
            excludeFromSemantics: true,
            gestures: {
              EagerGestureRecognizer:
                  GestureRecognizerFactoryWithHandlers<EagerGestureRecognizer>(
                    () => EagerGestureRecognizer(
                      allowedButtonsFilter: (buttons) =>
                          buttons == kPrimaryButton,
                    ),
                    (_) {},
                  ),
            },
            child: Listener(
              behavior: HitTestBehavior.opaque,
              onPointerDown: (event) {
                if (_pointer != null || event.buttons != kPrimaryButton) return;
                setState(() {
                  _pointer = event.pointer;
                  _origin = event.position;
                });
              },
              onPointerMove: (event) {
                if (_pointer != event.pointer) return;
                final delta = event.position - _origin;
                if (!_moved && delta.distance < kTouchSlop) return;
                _moved = true;
                widget.onMove(delta);
              },
              onPointerCancel: (_) => _finish(false),
              onPointerUp: (event) {
                if (_pointer == event.pointer) _finish(true);
              },
              child: Tooltip(
                message: '${widget.tooltip} · ${widget.value}',
                excludeFromSemantics: true,
                child: SizedBox.square(
                  dimension: 44,
                  child: Align(
                    alignment: const Alignment(0.26, 0.26),
                    child: ToolboxValueMotion<double>(
                      duration: const Duration(milliseconds: 130),
                      value: active ? 1.08 : 1,
                      tween: (value) => Tween(begin: value),
                      builder: (_, scale, child) =>
                          Transform.scale(scale: scale, child: child),
                      child: CustomPaint(
                        size: const Size.square(15),
                        painter: _HandlePainter(
                          active ? colors.primary : colors.onSurfaceVariant,
                        ),
                      ),
                    ),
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

class _HandlePainter extends CustomPainter {
  const _HandlePainter(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..strokeCap = StrokeCap.round
      ..strokeWidth = 1.6;
    final edge = size.width - 2;
    canvas.drawLine(Offset(2, edge), Offset(edge, 2), paint);
    canvas.drawLine(Offset(8, edge), Offset(edge, 8), paint);
  }

  @override
  bool shouldRepaint(covariant _HandlePainter oldDelegate) =>
      oldDelegate.color != color;
}
