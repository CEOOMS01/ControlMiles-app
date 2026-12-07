// Olympus Mont Systems LLC - ControlMiles
// lib/tracking/walk_before_drive.dart
//
// Walked away from the parking fence, then drove (owner, 2026-12-06): the fence
// wakes the app, the GPS check sees walking, and the driver gets into a car a few
// hundred meters away while the check is still listening. The trip used to begin
// at the fence centre, so the walk was drawn as a straight line and counted as
// driven miles. This watches the fixes of one drive check and, when the phone
// clearly walked first, gives the last walking point (where the car was) as the
// real start.
//
// "Clearly walked" needs all three, so a car that stops at a corner right after
// leaving the fence, or creeps out of a parking lot, keeps the fence centre:
//   * the first good fix of the check was at walking pace (a car that woke the
//     fence is usually already moving),
//   * the phone covered at least [minWalkMeters] at walking pace, and
//   * Android said the phone was on foot after the fence was set (checked by the
//     caller, see AutoTripDetectionService).

import 'dart:math' as math;

class WalkBeforeDrive {
  /// Walking or a slow jog; a car leaving a spot passes this in a few meters.
  static const double maxWalkSpeedMps = 2.5;
  static const double minWalkSpeedMps = 0.5;
  static const double minWalkMeters = 40;
  static const double maxAccuracyMeters = 30;

  bool? _startedOnFoot;
  double _walked = 0;
  double? _lastLat;
  double? _lastLng;

  void reset() {
    _startedOnFoot = null;
    _walked = 0;
    _lastLat = null;
    _lastLng = null;
  }

  /// One GPS fix of the check, before any trip started.
  void add({required double lat, required double lng, required double speedMps, required double accuracy}) {
    if (accuracy > maxAccuracyMeters) return;
    final onFoot = speedMps >= minWalkSpeedMps && speedMps <= maxWalkSpeedMps;
    _startedOnFoot ??= speedMps <= maxWalkSpeedMps;
    if (_startedOnFoot != true || !onFoot) return;
    if (_lastLat != null && _lastLng != null) {
      _walked += metersBetween(_lastLat!, _lastLng!, lat, lng);
    }
    _lastLat = lat;
    _lastLng = lng;
  }

  /// Where the walk ended (the car), or null when the check did not see a real walk.
  (double, double)? get walkEnd {
    if (_startedOnFoot != true || _walked < minWalkMeters) return null;
    if (_lastLat == null || _lastLng == null) return null;
    return (_lastLat!, _lastLng!);
  }

  static double metersBetween(double lat1, double lng1, double lat2, double lng2) {
    const r = 6371000.0;
    final dLat = (lat2 - lat1) * math.pi / 180;
    final dLng = (lng2 - lng1) * math.pi / 180;
    final a = math.sin(dLat / 2) * math.sin(dLat / 2) +
        math.cos(lat1 * math.pi / 180) * math.cos(lat2 * math.pi / 180) * math.sin(dLng / 2) * math.sin(dLng / 2);
    return 2 * r * math.asin(math.min(1.0, math.sqrt(a)));
  }
}
