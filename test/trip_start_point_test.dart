import 'package:controlmiles/tracking/trip_start_point.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  // Real case, 2026-11-10 5:55 AM: parked at 219 Allendale, first GPS point 162 m away.
  const parked = (39.2908245, -76.6779515);
  const firstFix = (39.2893914, -76.6782316);

  test('an automatic trip starts where the car was parked', () {
    expect(TripStartPoint.choose(parking: parked, lat: firstFix.$1, lng: firstFix.$2), parked);
  });

  test('the parking spot wins over the fence centre', () {
    const fence = (39.2900, -76.6790);
    expect(TripStartPoint.choose(parking: parked, fence: fence, lat: firstFix.$1, lng: firstFix.$2), parked);
  });

  test('the fence centre is used when there is no parking spot', () {
    expect(TripStartPoint.choose(fence: parked, lat: firstFix.$1, lng: firstFix.$2), parked);
  });

  test('the same place keeps the first GPS point', () {
    expect(TripStartPoint.choose(parking: parked, lat: 39.29085, lng: -76.67796), isNull);
  });

  test('a parking spot far away is not used', () {
    // About 50 km: the car was not where the phone last left it.
    expect(TripStartPoint.choose(parking: (39.124, -76.934), lat: firstFix.$1, lng: firstFix.$2), isNull);
  });

  test('a far parking spot falls back to a fence centre in range', () {
    expect(TripStartPoint.choose(parking: (39.124, -76.934), fence: parked, lat: firstFix.$1, lng: firstFix.$2), parked);
  });

  test('saved text reads back', () {
    expect(TripStartPoint.parse('39.2908245,-76.6779515,1762770000000'), parked);
    expect(TripStartPoint.parse('bad'), isNull);
    expect(TripStartPoint.parse(null), isNull);
  });
  group('after a drive check saw the car leave (2026-12-17)', () {
    // Parked, then the fence moved 1.9 km on while driving; the trip began 1.7 km past it.
    const parking = (39.2490, -76.6410);
    const movedFence = (39.2620, -76.6590);
    const fix = (39.2720, -76.6710);

    test('the parking spot wins over a fence that moved', () {
      expect(
        TripStartPoint.choose(
          parking: parking,
          fence: movedFence,
          lat: fix.$1,
          lng: fix.$2,
          sinceParkingLeft: const Duration(minutes: 5),
        ),
        parking,
      );
    });

    test('without that check the old rule keeps the fence', () {
      expect(TripStartPoint.choose(parking: parking, fence: movedFence, lat: fix.$1, lng: fix.$2), movedFence);
    });

    test('a distance the time does not allow keeps the fence', () {
      // 3.6 km in 0 s + the one-minute slack is over 45 m/s.
      expect(
        TripStartPoint.choose(
          parking: parking,
          fence: movedFence,
          lat: fix.$1,
          lng: fix.$2,
          sinceParkingLeft: Duration.zero,
        ),
        movedFence,
      );
    });

    test('never past 8 km', () {
      expect(
        TripStartPoint.choose(parking: (39.124, -76.934), lat: fix.$1, lng: fix.$2, sinceParkingLeft: const Duration(minutes: 14)),
        isNull,
      );
    });
  });
}
