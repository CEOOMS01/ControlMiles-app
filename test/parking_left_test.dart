import 'package:controlmiles/tracking/auto_trip_detection_service.dart';
import 'package:controlmiles/tracking/tracking_controller.dart';
import 'package:flutter_test/flutter_test.dart';

// 2026-12-17: a drive check saw the car leave (42 mph) but started nothing; the trip
// that began minutes later must still start at the parking spot.
void main() {
  group('the check saw the car leave', () {
    test('two fixes at driving speed', () {
      expect(AutoTripDetectionService.carLeft(movingFixes: 2, topSpeedMps: 5), isTrue);
    });

    test('one fast fix', () {
      expect(AutoTripDetectionService.carLeft(movingFixes: 1, topSpeedMps: 18.9), isTrue);
    });

    test('one slow fix is not a drive', () {
      expect(AutoTripDetectionService.carLeft(movingFixes: 1, topSpeedMps: 5), isFalse);
      expect(AutoTripDetectionService.carLeft(movingFixes: 0, topSpeedMps: 0), isFalse);
    });
  });

  group('how long ago the car left its parking spot', () {
    const parkedAt = 1000000;
    const leftAt = parkedAt + 240000;

    test('minutes after the check', () {
      expect(
        TrackingController.parkingLeftAge(leftAtMs: leftAt, parkedAtMs: parkedAt, nowMs: leftAt + 300000),
        const Duration(minutes: 5),
      );
    });

    test('too old', () {
      expect(TrackingController.parkingLeftAge(leftAtMs: leftAt, parkedAtMs: parkedAt, nowMs: leftAt + 16 * 60000), isNull);
    });

    test('the car was parked again after the check', () {
      expect(TrackingController.parkingLeftAge(leftAtMs: leftAt, parkedAtMs: leftAt + 1, nowMs: leftAt + 60000), isNull);
    });

    test('nothing saved', () {
      expect(TrackingController.parkingLeftAge(leftAtMs: null, parkedAtMs: parkedAt, nowMs: leftAt), isNull);
      expect(TrackingController.parkingLeftAge(leftAtMs: leftAt, parkedAtMs: null, nowMs: leftAt), isNull);
    });
  });
}
