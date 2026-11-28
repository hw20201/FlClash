import 'dart:math' as math;

import 'package:fl_clash/models/toolbox_layout.dart';
import 'package:flutter/widgets.dart';
import 'package:prism_ui/prism_ui.dart' show Theme;

class ToolboxCardArt extends StatelessWidget {
  const ToolboxCardArt({
    super.key,
    required this.module,
    required this.shape,
    required this.child,
  });

  final ToolboxModuleId module;
  final ShapeBorder shape;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final mark = switch (module) {
      ToolboxModuleId.routeTrace => _CornerMark.route,
      ToolboxModuleId.speedTest => _CornerMark.speed,
      _ => null,
    };
    if (mark == null) return child;
    final theme = Theme.of(context);
    final color = theme.colorScheme.onSurface.withValues(
      alpha: theme.brightness == Brightness.dark ? 0.065 : 0.055,
    );
    return Stack(
      children: [
        Positioned.fill(
          child: IgnorePointer(
            child: ExcludeSemantics(
              child: ClipPath(
                clipper: ShapeBorderClipper(
                  shape: shape,
                  textDirection: Directionality.of(context),
                ),
                child: CustomPaint(
                  key: ValueKey('toolbox-watermark-${module.id}'),
                  painter: _CornerWatermarkPainter(mark: mark, color: color),
                ),
              ),
            ),
          ),
        ),
        child,
      ],
    );
  }
}

enum _CornerMark {
  route(104.0, 103.0),
  speed(127.0, 115.0);

  const _CornerMark(this.trailingInset, this.artHeight);

  final double trailingInset;
  final double artHeight;
}

class _CornerWatermarkPainter extends CustomPainter {
  const _CornerWatermarkPainter({required this.mark, required this.color});

  final _CornerMark mark;
  final Color color;

  static final Path _route = Path()
    ..moveTo(34, 29)
    ..lineTo(34, 37)
    ..cubicTo(34, 50, 42, 55, 54, 55)
    ..lineTo(96, 55)
    ..cubicTo(109, 55, 115, 47, 115, 35)
    ..lineTo(115, 22)
    ..moveTo(73, 55)
    ..lineTo(73, 76)
    ..addOval(Rect.fromCircle(center: const Offset(34, 19), radius: 10))
    ..addOval(Rect.fromCircle(center: const Offset(115, 12), radius: 10))
    ..addOval(Rect.fromCircle(center: const Offset(73, 87), radius: 11));

  static final Path _speed = Path()
    ..moveTo(16, 109)
    ..cubicTo(16, 75, 38, 46, 68, 39)
    ..cubicTo(100, 31, 129, 49, 143, 79)
    ..cubicTo(147, 88, 149, 98, 149, 109)
    ..close()
    ..moveTo(79, 108)
    ..lineTo(111, 62)
    ..moveTo(83, 38)
    ..lineTo(83, 49);

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    // Use the current painted bounds so retargeting a resize never snaps the mark.
    final wideFraction = ((size.width - 180) / 192).clamp(0.0, 1.0);
    final scale = math.min(
      0.76 + 0.24 * wideFraction,
      math.min(
        size.width * 0.64 / mark.trailingInset,
        size.height / mark.artHeight,
      ),
    );
    final isSpeed = mark == _CornerMark.speed;
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 7
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    canvas.save();
    canvas.translate(
      size.width - mark.trailingInset * scale,
      isSpeed ? size.height - mark.artHeight * scale : -2 * scale,
    );
    canvas.scale(scale, scale);
    canvas.drawPath(isSpeed ? _speed : _route, paint);
    canvas.restore();
  }

  @override
  bool shouldRepaint(_CornerWatermarkPainter old) =>
      old.mark != mark || old.color != color;
}
