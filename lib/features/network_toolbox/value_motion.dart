import 'package:flutter/widgets.dart';

class ToolboxValueMotion<T extends Object> extends ImplicitlyAnimatedWidget {
  const ToolboxValueMotion({
    super.key,
    required super.duration,
    super.curve,
    required this.value,
    required this.tween,
    required this.builder,
    required this.child,
  });

  final T value;
  final Tween<T?> Function(T value) tween;
  final ValueWidgetBuilder<T> builder;
  final Widget child;

  @override
  ImplicitlyAnimatedWidgetState<ToolboxValueMotion<T>> createState() =>
      _ToolboxValueMotionState<T>();
}

class _ToolboxValueMotionState<T extends Object>
    extends AnimatedWidgetBaseState<ToolboxValueMotion<T>> {
  Tween<T?>? _value;
  bool _motionEnabled = true;

  @override
  void initState() {
    super.initState();
    if (_value!.begin != _value!.end) controller.forward();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _motionEnabled =
        !MediaQuery.disableAnimationsOf(context) &&
        TickerMode.valuesOf(context).enabled;
    if (!_motionEnabled) controller.value = 1;
  }

  @override
  void didUpdateWidget(covariant ToolboxValueMotion<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_motionEnabled) controller.value = 1;
  }

  @override
  void forEachTween(TweenVisitor<dynamic> visitor) {
    _value =
        visitor(_value, widget.value, (value) => widget.tween(value as T))
            as Tween<T?>?;
  }

  @override
  Widget build(BuildContext context) =>
      widget.builder(context, _value!.evaluate(animation)!, widget.child);
}
