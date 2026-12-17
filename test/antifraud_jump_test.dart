import 'package:controlmiles/tracking/antifraud_engine.dart';
import 'package:flutter_test/flutter_test.dart';

// 2026-12-15: a jump the phone does not flag as fake was rejected at first and then
// accepted as time passed, adding the whole distance (5 mi after 200 s).
void main() {
  setUp(AntifraudEngine.reset);
  const perMeter = 1 / 111320;
  final t0 = DateTime.utc(2026, 12, 15, 12);

  AntifraudResult at(double meters, int second, {double speed = 15}) => AntifraudEngine.evaluate(
        latitude: 39.30 + meters * perMeter,
        longitude: -76.60,
        speed: speed,
        accuracy: 8,
        timestamp: t0.add(Duration(seconds: second)),
      );

  /// Meters counted between valid points, as the trip adds them.
  double drive(Iterable<(double, int)> points) {
    var total = 0.0;
    for (final (m, s) in points) {
      final prev = AntifraudEngine.lastLat;
      if (at(m, s).isValid && prev != null) total += (39.30 + m * perMeter - prev).abs() / perMeter;
    }
    return total;
  }

  for (final miles in [1.0, 3.0, 5.0, 7.0]) {
    test('a $miles mi jump is never added to the trip', () {
      final jump = miles * 1609.34;
      final total = drive([
        for (var i = 0; i < 30; i++) (15.0 * i, i),
        for (var i = 30; i < 630; i++) (jump + 15.0 * i, i),
      ]);
      // 630 s at 15 m/s = 9.4 km really driven; only the confirmation time is missing.
      expect(total, lessThan(15.0 * 630));
      expect(total, greaterThan(15.0 * 560));
    });
  }

  test('a single wild point does not stop the count', () {
    final total = drive([
      for (var i = 0; i < 20; i++) (15.0 * i, i),
      (8000, 20),
      for (var i = 21; i < 60; i++) (15.0 * i, i),
    ]);
    expect(total, closeTo(15.0 * 59, 1));
  });

  test('wild points and then back to the road: the road counts', () {
    final total = drive([
      for (var i = 0; i < 20; i++) (15.0 * i, i),
      for (var i = 20; i < 35; i++) (8000, i),
      for (var i = 35; i < 80; i++) (15.0 * i, i),
    ]);
    expect(total, closeTo(15.0 * 79, 1));
  });

  test('a silence (tunnel) still counts the straight line', () {
    expect(at(0, 0).isValid, isTrue);
    expect(at(40, 2).isValid, isTrue);
    expect(at(4000, 202).isValid, isTrue);
  });

  test('a wild point before a long tunnel does not cost the tunnel', () {
    expect(at(0, 0).isValid, isTrue);
    expect(at(9000, 2).isValid, isFalse);
    expect(at(4000, 200).isValid, isTrue);
  });
}
