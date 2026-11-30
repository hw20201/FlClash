import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

class ToolboxResultTransition extends StatefulWidget {
  const ToolboxResultTransition({
    super.key,
    this.stateKey,
    this.animate = true,
    required this.child,
  });

  final Object? stateKey;
  final bool animate;
  final Widget? child;

  @override
  State<ToolboxResultTransition> createState() =>
      _ToolboxResultTransitionState();
}

class _ToolboxResultTransitionState extends State<ToolboxResultTransition>
    with TickerProviderStateMixin {
  static const _duration = Duration(milliseconds: 180);
  late final _fadeController = AnimationController(
    duration: _duration,
    vsync: this,
    value: 1,
  );
  late final _sizeController = AnimationController(
    duration: _duration,
    vsync: this,
    value: 1,
  );
  late final _opacity = _fadeController.drive(
    CurveTween(curve: Curves.easeOutCubic),
  );
  bool _enabled = false;

  Object? _resultKey(ToolboxResultTransition value) {
    final child = value.child;
    return child == null
        ? null
        : value.stateKey ?? child.key ?? child.runtimeType;
  }

  void _syncMotion() {
    final enabled =
        widget.animate &&
        !MediaQuery.disableAnimationsOf(context) &&
        TickerMode.valuesOf(context).enabled;
    if (!enabled) {
      if (_fadeController.isAnimating || _fadeController.value != 1) {
        _fadeController.value = 1;
      }
      if (_sizeController.isAnimating || _sizeController.value != 1) {
        _sizeController.value = 1;
      }
    }
    _enabled = enabled;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncMotion();
  }

  @override
  void didUpdateWidget(ToolboxResultTransition oldWidget) {
    super.didUpdateWidget(oldWidget);
    final wasEnabled = _enabled;
    _syncMotion();
    if (_enabled && wasEnabled && _resultKey(widget) != _resultKey(oldWidget)) {
      _fadeController.forward(from: 0);
    }
  }

  @override
  void dispose() {
    _fadeController.dispose();
    _sizeController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return _ResultSize(
      controller: _sizeController,
      enabled: _enabled,
      child: FadeTransition(
        opacity: _opacity,
        alwaysIncludeSemantics: true,
        child: KeyedSubtree(
          key: ValueKey(_resultKey(widget)),
          child: widget.child ?? const SizedBox.shrink(),
        ),
      ),
    );
  }
}

class _ResultSize extends SingleChildRenderObjectWidget {
  const _ResultSize({
    required this.controller,
    required this.enabled,
    required super.child,
  });

  final AnimationController controller;
  final bool enabled;

  @override
  _RenderResultSize createRenderObject(BuildContext context) {
    return _RenderResultSize(
      controller: controller,
      enabled: enabled,
      textDirection: Directionality.of(context),
    );
  }

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderResultSize renderObject,
  ) {
    renderObject
      ..enabled = enabled
      ..textDirection = Directionality.of(context);
  }
}

class _RenderResultSize extends RenderAligningShiftedBox {
  _RenderResultSize({
    required AnimationController controller,
    required bool enabled,
    required TextDirection textDirection,
  }) : _controller = controller,
       _enabled = enabled,
       super(
         alignment: AlignmentDirectional.topStart,
         textDirection: textDirection,
       ) {
    _controller.addListener(_updateSize);
  }

  final AnimationController _controller;
  final _clipLayer = LayerHandle<ClipRectLayer>();
  bool _enabled;
  bool _layingOut = false;
  Size? _begin;
  Size? _target;

  set enabled(bool value) {
    if (_enabled == value) return;
    _enabled = value;
    markNeedsLayout();
  }

  void _updateSize() {
    if (!_layingOut) markNeedsLayout();
  }

  Size _currentSize(Size fallback) {
    final begin = _begin;
    final target = _target;
    if (!_enabled || begin == null || target == null) return fallback;
    return Size.lerp(
      begin,
      target,
      Curves.easeOutCubic.transform(_controller.value),
    )!;
  }

  @override
  Size computeDryLayout(BoxConstraints constraints) {
    if (constraints.isTight) return constraints.smallest;
    final childSize = child?.getDryLayout(constraints) ?? constraints.smallest;
    return constraints.constrain(_currentSize(childSize));
  }

  @override
  double? computeDryBaseline(
    BoxConstraints constraints,
    TextBaseline baseline,
  ) {
    return child?.getDryBaseline(constraints, baseline);
  }

  @override
  void performLayout() {
    _layingOut = true;
    try {
      final child = this.child;
      if (child == null) {
        _controller.stop();
        _begin = _target = null;
        size = constraints.smallest;
        return;
      }
      child.layout(constraints, parentUsesSize: true);
      final target = constraints.constrain(child.size);
      if (constraints.isTight) {
        _controller.stop();
        _begin = _target = null;
      } else if (!_enabled || _target == null) {
        _controller.stop();
        _begin = _target = target;
      } else if (target != _target) {
        _begin = hasSize ? constraints.constrain(size) : target;
        _target = target;
        _controller.forward(from: 0);
      }
      size = constraints.constrain(_currentSize(target));
      alignChild();
    } finally {
      _layingOut = false;
    }
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final child = this.child;
    if (child != null &&
        (child.size.width > size.width || child.size.height > size.height)) {
      _clipLayer.layer = context.pushClipRect(
        needsCompositing,
        offset,
        Offset.zero & size,
        super.paint,
        oldLayer: _clipLayer.layer,
      );
    } else {
      _clipLayer.layer = null;
      super.paint(context, offset);
    }
  }

  @override
  void dispose() {
    _controller.removeListener(_updateSize);
    _clipLayer.layer = null;
    super.dispose();
  }
}
