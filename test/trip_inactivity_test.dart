import 'package:controlmiles/tracking/trip_inactivity.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final now = DateTime(2026, 11, 7, 15, 30);

  test('a trip still for less than 5 minutes keeps going', () {
    expect(TripInactivity.endOfStillTrip(lastMotion: now.subtract(const Duration(minutes: 4, seconds: 59)), now: now), isNull);
  });

  test('after 5 still minutes it ends when the car stopped', () {
    final stopped = now.subtract(const Duration(minutes: 5));
    expect(TripInactivity.endOfStillTrip(lastMotion: stopped, now: now), stopped);
  });

  test('a trip left open for hours ends at its last movement', () {
    final stopped = now.subtract(const Duration(hours: 3));
    expect(TripInactivity.endOfStillTrip(lastMotion: stopped, now: now), stopped);
  });
  group('the last look before closing (2026-12-17)', () {
    test('a car at driving speed keeps the trip open', () {
      expect(TripInactivity.lookSaysMoving(speedMps: 8, accuracy: 10), isTrue);
    });

    test('a car 150 m or more from its last point keeps the trip open', () {
      expect(TripInactivity.lookSaysMoving(speedMps: 0, accuracy: 10, metersFromLast: 400), isTrue);
    });

    test('a parked car closes as before', () {
      expect(TripInactivity.lookSaysMoving(speedMps: 0.4, accuracy: 12, metersFromLast: 20), isFalse);
    });

    test('a vague position says nothing', () {
      expect(TripInactivity.lookSaysMoving(speedMps: 9, accuracy: 120, metersFromLast: 900), isFalse);
      expect(TripInactivity.lookSaysMoving(speedMps: 9, accuracy: 0), isFalse);
    });
  });
}
