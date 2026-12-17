// Walked away from the parking fence, then drove (2026-12-06): the trip begins where
// the walk ended, and only after a real walk.
import 'package:controlmiles/tracking/walk_before_drive.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  // ~11 m per 0.0001 degree of latitude.
  const lat0 = 30.0;
  const lng0 = -97.0;

  test('a walk of more than 40 m gives where it ended', () {
    final w = WalkBeforeDrive();
    for (var i = 0; i <= 6; i++) {
      w.add(lat: lat0 + i * 0.0001, lng: lng0, speedMps: 1.4, accuracy: 8);
    }
    // Into the car: driving fixes are not part of the walk.
    w.add(lat: lat0 + 0.0010, lng: lng0, speedMps: 9, accuracy: 8);
    final end = w.walkEnd;
    expect(end, isNotNull);
    expect(end!.$1, closeTo(lat0 + 0.0006, 1e-9));
  });

  test('a short walk keeps the fence as the start', () {
    final w = WalkBeforeDrive();
    for (var i = 0; i <= 2; i++) {
      w.add(lat: lat0 + i * 0.0001, lng: lng0, speedMps: 1.4, accuracy: 8);
    }
    expect(w.walkEnd, isNull);
  });

  test('a car that was already moving keeps the fence, even if it stops later', () {
    final w = WalkBeforeDrive();
    w.add(lat: lat0, lng: lng0, speedMps: 8, accuracy: 8);
    for (var i = 1; i <= 8; i++) {
      w.add(lat: lat0 + i * 0.0001, lng: lng0, speedMps: 1.5, accuracy: 8);
    }
    expect(w.walkEnd, isNull);
  });

  test('standing still does not count as walking', () {
    final w = WalkBeforeDrive();
    for (var i = 0; i <= 8; i++) {
      w.add(lat: lat0 + i * 0.0001, lng: lng0, speedMps: 0.1, accuracy: 8);
    }
    expect(w.walkEnd, isNull);
  });

  test('poor fixes are ignored', () {
    final w = WalkBeforeDrive();
    for (var i = 0; i <= 8; i++) {
      w.add(lat: lat0 + i * 0.0001, lng: lng0, speedMps: 1.4, accuracy: 60);
    }
    expect(w.walkEnd, isNull);
  });

  test('reset forgets the last check', () {
    final w = WalkBeforeDrive();
    for (var i = 0; i <= 6; i++) {
      w.add(lat: lat0 + i * 0.0001, lng: lng0, speedMps: 1.4, accuracy: 8);
    }
    w.reset();
    expect(w.walkEnd, isNull);
  });
}
