// Olympus Mont Systems LLC - ControlMiles
// lib/widgets/greeting_icon.dart
//
// The small picture beside the greeting: a cup of hot coffee in the morning, the sun in
// the afternoon, the moon at night.

import 'package:flutter/material.dart';

import '../theme/greeting_style.dart';

class GreetingIcon extends StatelessWidget {
  final GreetingMoment moment;
  final Color color;
  final double size;
  const GreetingIcon({super.key, required this.moment, required this.color, this.size = 28});

  @override
  Widget build(BuildContext context) => SizedBox.square(
        dimension: size,
        child: switch (moment) {
          GreetingMoment.morning => CustomPaint(painter: _CoffeePainter(color)),
          GreetingMoment.afternoon => Icon(Icons.wb_sunny_rounded, size: size * 0.92, color: color),
          GreetingMoment.evening => Icon(Icons.nightlight_round, size: size * 0.92, color: color),
        },
      );
}

/// Cup, handle, saucer and three wisps of steam, on a 30 x 30 drawing.
class _CoffeePainter extends CustomPainter {
  final Color color;
  const _CoffeePainter(this.color);

  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(size.width / 30);
    final fill = Paint()..color = color;
    Paint stroke(double width, [double alpha = 1]) => Paint()
      ..color = color.withValues(alpha: color.a * alpha)
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeWidth = width;

    canvas.drawPath(
      Path()
        ..moveTo(4, 13)
        ..lineTo(21, 13)
        ..lineTo(21, 17)
        ..cubicTo(21, 22.5, 18, 25, 14.5, 25)
        ..lineTo(10.5, 25)
        ..cubicTo(7, 25, 4, 22.5, 4, 17)
        ..close(),
      fill,
    );
    canvas.drawPath(
      Path()
        ..moveTo(20.5, 15)
        ..cubicTo(27.5, 13.6, 27.5, 21.8, 19.6, 21),
      stroke(2.1),
    );
    canvas.drawRRect(RRect.fromRectAndRadius(const Rect.fromLTWH(2, 26.7, 21, 2), const Radius.circular(1)), fill);
    for (final (x, top) in const [(8.0, 4.0), (12.5, 1.8), (17.0, 4.0)]) {
      final h = 10.3 - top;
      canvas.drawPath(
        Path()
          ..moveTo(x, 10.3)
          ..cubicTo(x - 2.6, 10.3 - h * 0.35, x + 2.6, 10.3 - h * 0.65, x, top),
        stroke(1.7, 0.75),
      );
    }
  }

  @override
  bool shouldRepaint(_CoffeePainter old) => old.color != color;
}
