// Olympus Mont Systems LLC - ControlMiles
// lib/widgets/miles_ring.dart
//
// The ring of the home screen: one rounded segment per app, sized by its miles, and the
// same colors in the list under it. Colors checked for color blindness and contrast in
// light and dark; every segment also has its name and miles written next to its dot.

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../theme/cm_colors.dart';

class RingColors {
  RingColors._();
  static const _light = [CmColors.blue, CmColors.amber, Color(0xFFAE9C74), Color(0xFF7A4E8A)];
  static const _dark = [CmColors.blueBright, Color(0xFFC8662F), Color(0xFFB0A384), Color(0xFFA06BB0)];

  /// How many apps get a color of their own; the rest share [other].
  static const int slots = 4;

  static Color at(int index, bool dark) => index < slots ? (dark ? _dark : _light)[index] : other(dark);
  static Color other(bool dark) => dark ? const Color(0xFF6B6250) : const Color(0xFF8C8371);
  static Color track(bool dark) => dark ? const Color(0xFF2A241B) : const Color(0xFFEDE5D4);
}

class RingSegment {
  final double value;
  final Color color;
  const RingSegment(this.value, this.color);
}

class MilesRing extends StatelessWidget {
  final double size;
  final double stroke;
  final List<RingSegment> segments;
  final Widget child;

  /// A short wash of color inside the ring when a trip starts or ends by itself.
  final Color? flash;

  const MilesRing({
    super.key,
    required this.size,
    required this.segments,
    required this.child,
    this.stroke = 16,
    this.flash,
  });

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return SizedBox.square(
      dimension: size,
      child: CustomPaint(
        painter: _RingPainter(segments, stroke, RingColors.track(dark)),
        child: Stack(
          alignment: Alignment.center,
          children: [
            Positioned.fill(
              child: IgnorePointer(
                child: Padding(
                  padding: EdgeInsets.all(stroke),
                  child: AnimatedOpacity(
                    duration: const Duration(milliseconds: 250),
                    opacity: flash == null ? 0 : 0.18,
                    child: DecoratedBox(decoration: BoxDecoration(shape: BoxShape.circle, color: flash ?? Colors.transparent)),
                  ),
                ),
              ),
            ),
            // Room for the corners of the text inside the circle, at any size.
            Padding(padding: EdgeInsets.all(size * 0.145), child: child),
          ],
        ),
      ),
    );
  }
}

/// How each segment is laid on the circle: (start, sweep) in radians. Every segment keeps
/// at least [minSweep] so a very short leg is still visible, and the longer ones give up
/// the difference.
List<(double, double)> ringArcs(List<double> values, {double minSweep = 0}) {
  final total = values.fold<double>(0, (a, v) => a + v);
  if (total <= 0) return const [];
  const full = 2 * math.pi;
  final min = math.min(minSweep, full / values.length);
  final raw = [for (final v in values) v / total * full];
  final small = raw.where((s) => s < min).length;
  final big = raw.where((s) => s >= min).fold<double>(0, (a, s) => a + s);
  final scale = big <= 0 ? 1.0 : (full - small * min) / big;
  final out = <(double, double)>[];
  var at = 0.0;
  for (final s in raw) {
    final sweep = s < min ? min : s * scale;
    out.add((at, sweep));
    at += sweep;
  }
  return out;
}

/// Lets the ring take the height that is left on the screen: it asks for [min] and grows
/// up to what it is given.
class RingSpace extends SingleChildRenderObjectWidget {
  final double min;
  const RingSpace({super.key, required this.min, super.child});

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderRingSpace(min);

  @override
  void updateRenderObject(BuildContext context, covariant RenderObject renderObject) =>
      (renderObject as _RenderRingSpace).min = min;
}

class _RenderRingSpace extends RenderProxyBox {
  _RenderRingSpace(this._min);
  double _min;
  set min(double v) {
    if (v == _min) return;
    _min = v;
    markNeedsLayout();
  }

  @override
  double computeMinIntrinsicHeight(double width) => _min;
  @override
  double computeMaxIntrinsicHeight(double width) => _min;
}

class _RingPainter extends CustomPainter {
  final List<RingSegment> segments;
  final double stroke;
  final Color track;
  _RingPainter(this.segments, this.stroke, this.track);

  @override
  void paint(Canvas canvas, Size size) {
    final radius = (size.shortestSide - stroke) / 2;
    final rect = Rect.fromCircle(center: size.center(Offset.zero), radius: radius);
    Paint brush(Color c) => Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke
      ..strokeCap = StrokeCap.round
      ..color = c;

    final parts = segments.where((s) => s.value > 0).toList();
    if (parts.length < 2) {
      canvas.drawCircle(rect.center, radius, brush(parts.isEmpty ? track : parts.single.color));
      return;
    }
    // The round ends stick out half a stroke on each side, plus 6 px of air.
    final gap = (stroke + 6) / radius;
    final arcs = ringArcs([for (final p in parts) p.value], minSweep: gap + 0.06);
    for (var i = 0; i < parts.length; i++) {
      final (start, sweep) = arcs[i];
      canvas.drawArc(rect, -math.pi / 2 + start + gap / 2, math.max(0.01, sweep - gap), false, brush(parts[i].color));
    }
  }

  @override
  bool shouldRepaint(_RingPainter old) {
    if (old.stroke != stroke || old.track != track || old.segments.length != segments.length) return true;
    for (var i = 0; i < segments.length; i++) {
      if (old.segments[i].value != segments[i].value || old.segments[i].color != segments[i].color) return true;
    }
    return false;
  }
}
