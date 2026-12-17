// Olympus Mont Systems LLC - ControlMiles
// lib/tracking/gps_watchdog.dart
//
// Watches the phone's location and tells apart what can go wrong with it (2026-10-28;
// cases and automatic resume 2026-12-15, the owner's decisions):
//
//  * LOCATION SWITCHED OFF (or its permission taken away) during a trip: after a few
//    seconds the trip is PAUSED -- no clock, no miles -- and a phone notice says so, not
//    only the banner inside the app. The GPS engine stays on (with the location off it
//    uses nothing), so nothing has to be started from the background afterwards.
//  * LOCATION BACK ON: recording carries on by itself, at once. Within [sameTripWithin]
//    it is the same trip; later than that, and with automatic detection on, the old trip
//    closes at the moment the location went off and a new one starts with the next drive.
//    The stretch driven with the location off has no evidence, so it is never counted:
//    it is written to the audit trail and shown in the trip. (Until 1.3.43 the trip
//    stayed paused until the driver opened the app: 7.9 miles lost on 2026-12-14.)
//  * LOCATION OFF WITH NO TRIP: the native side (LocationSwitch.kt) tells the driver and,
//    when it is back, puts the wake-ups back and checks for a drive, app open or not.
//  * NO SIGNAL (location on, no position: tunnel, garage, bad sky view): the trip keeps
//    running, the banner says so and TripInactivity does not take it for a parked car.
//  * ANOTHER APP FAKES THE POSITION: those points are never counted, a notice says so,
//    and the count starts again from the first real point.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart' as geo;
import 'package:shared_preferences/shared_preferences.dart';

import '../services/audit_service.dart';
import '../services/diag_log.dart';
import '../services/notification_service.dart';
import 'auto_trip_detection_service.dart';
import 'drive_wake.dart';
import 'tracking_controller.dart';

enum GpsIssue { none, gpsOff, permissionOff, gpsBackOn, noSignal, mockLocation, gpsOffIdle }

enum GpsVerdict { ok, gpsOff, permissionOff }

class GpsWatchdog {
  static const Duration checkEvery = Duration(seconds: 5);
  // GPS toggles quickly when the driver fiddles with the quick settings: wait before pausing.
  static const Duration offDebounce = Duration(seconds: 8);
  static const Duration noSignalAfter = Duration(minutes: 3);
  // The location came back this soon: it is still the same trip.
  static const Duration sameTripWithin = Duration(minutes: 30);
  static const Duration _retryEvery = Duration(seconds: 15);
  static const Duration _mockNoticeEvery = Duration(hours: 1);
  static const String _prefsKey = 'gps_watchdog_paused_by_gps';
  static const String _prefsPausedAtKey = 'gps_watchdog_paused_at_ms';

  static final ValueNotifier<GpsIssue> issue = ValueNotifier(GpsIssue.none);

  static Timer? _timer;
  static Future<void>? _loaded;
  static bool _busy = false;
  static bool _pausedByGps = false;
  static DateTime? _pausedAt;
  static DateTime? _nextTryAt;
  static bool _failNoticeShown = false;
  static bool? _lastEnabled;
  static DateTime? _offSince;
  static DateTime? _runningSince;
  static DateTime? _lastProbeAt;
  static DateTime? _lastProbeOkAt;
  static DateTime? _noSignalSince;
  static TrackingState _prevState = TrackingState.idle;

  static bool _mock = false;
  static DateTime? _lastMockAt;
  static DateTime? _lastMockNoticeAt;

  // ---------------------------------------------------------------
  // Pure decisions (unit tested)
  // ---------------------------------------------------------------
  static GpsVerdict verdict({
    required bool serviceEnabled,
    required geo.LocationPermission permission,
  }) {
    if (!serviceEnabled) return GpsVerdict.gpsOff;
    if (permission == geo.LocationPermission.denied ||
        permission == geo.LocationPermission.deniedForever) {
      return GpsVerdict.permissionOff;
    }
    return GpsVerdict.ok;
  }

  /// True once nothing (no tick, no successful probe, no trip start) has shown the phone
  /// alive for [noSignalAfter] and no probe ran in that same window.
  static bool shouldProbe({
    required DateTime now,
    required DateTime? lastAlive,
    required DateTime? lastProbe,
  }) {
    if (lastAlive == null) return false;
    if (now.difference(lastAlive) < noSignalAfter) return false;
    if (lastProbe != null && now.difference(lastProbe) < noSignalAfter) return false;
    return true;
  }

  /// The location is back: carry on with the same trip, or close it and detect a new one.
  /// With no automatic detection nothing would start the new one, so it is always the
  /// same trip then (TripInactivity closes it if the car is parked).
  static bool continuesSameTrip({
    required DateTime? pausedAt,
    required DateTime now,
    required bool autoDetect,
  }) =>
      !autoDetect || pausedAt == null || now.difference(pausedAt) <= sameTripWithin;

  /// The position cannot be trusted or is missing, which is not the same as a parked car.
  static bool get blind => issue.value == GpsIssue.noSignal || issue.value == GpsIssue.mockLocation;

  // ---------------------------------------------------------------
  // Lifecycle
  // ---------------------------------------------------------------
  static void start() {
    if (_timer != null) return;
    _loaded = _load();
    _timer = Timer.periodic(checkEvery, (_) => _check());
    try {
      geo.Geolocator.getServiceStatusStream().listen((_) => _check(), onError: (_) {});
    } catch (e) {
      debugPrint('[GpsWatchdog] service status stream: $e');
    }
    unawaited(_check());
  }

  @visibleForTesting
  static void stopForTest() {
    _timer?.cancel();
    _timer = null;
  }

  static Future<void> _load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      _pausedByGps = prefs.getBool(_prefsKey) ?? false;
      final ms = prefs.getInt(_prefsPausedAtKey);
      _pausedAt = ms == null ? null : DateTime.fromMillisecondsSinceEpoch(ms);
    } catch (e) {
      debugPrint('[GpsWatchdog] load paused flag: $e');
    }
  }

  static Future<void> _persist(bool v, {DateTime? pausedAt}) async {
    _pausedByGps = v;
    _pausedAt = v ? pausedAt : null;
    _nextTryAt = null;
    _failNoticeShown = false;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_prefsKey, v);
      if (_pausedAt == null) {
        await prefs.remove(_prefsPausedAtKey);
      } else {
        await prefs.setInt(_prefsPausedAtKey, _pausedAt!.millisecondsSinceEpoch);
      }
    } catch (e) {
      debugPrint('[GpsWatchdog] persist paused flag: $e');
    }
  }

  static Future<void> _clear() async {
    _offSince = null;
    _noSignalSince = null;
    if (_pausedByGps) await _persist(false);
    _setIssue(_mock ? GpsIssue.mockLocation : GpsIssue.none);
  }

  static void _setIssue(GpsIssue v) {
    if (issue.value != v) issue.value = v;
  }

  // ---------------------------------------------------------------
  // Check
  // ---------------------------------------------------------------
  static Future<void> _check() async {
    if (_busy) return;
    _busy = true;
    try {
      await _loaded;
      final state = TrackingController.currentState;
      final enabled = await geo.Geolocator.isLocationServiceEnabled();
      if (enabled != _lastEnabled) {
        _lastEnabled = enabled;
        await DriveWake.locationSwitched(on: enabled, tripOpen: state != TrackingState.idle);
      }

      if (state == TrackingState.idle) {
        _prevState = state;
        _forgetOldMock();
        if (_pausedByGps) {
          // The driver ended the paused trip: its notice is over too. With automatic
          // trips on and the location still off, the next one cannot start: say that.
          await _persist(false);
          if (!enabled && await AutoTripDetectionService.instance.isArmedNow()) {
            await NotificationService.instance.showLocationOffIdle();
          } else {
            await NotificationService.instance.cancelLocationNotice();
          }
        }
        _offSince = null;
        _noSignalSince = null;
        _setIssue(!enabled ? GpsIssue.gpsOffIdle : (_mock ? GpsIssue.mockLocation : GpsIssue.none));
        return;
      }

      final permission = await geo.Geolocator.checkPermission();
      final v = verdict(serviceEnabled: enabled, permission: permission);
      final now = DateTime.now();

      if (state == TrackingState.running) {
        if (_prevState != TrackingState.running) _runningSince = now;
        // Running again after a pause this watchdog made: the driver resumed.
        if (_pausedByGps) {
          await _clear();
          await NotificationService.instance.cancelLocationNotice();
        }

        if (v != GpsVerdict.ok) {
          _offSince ??= now;
          if (now.difference(_offSince!) >= offDebounce) {
            await _pauseBecause(v == GpsVerdict.gpsOff ? GpsIssue.gpsOff : GpsIssue.permissionOff);
          }
        } else {
          _offSince = null;
          if (issue.value == GpsIssue.gpsOffIdle) _setIssue(GpsIssue.none);
          await _checkSignal(now);
        }
      } else {
        // paused
        _offSince = null;
        if (_pausedByGps) {
          if (v == GpsVerdict.ok) {
            await _restore(now);
          } else {
            _setIssue(v == GpsVerdict.gpsOff ? GpsIssue.gpsOff : GpsIssue.permissionOff);
          }
        }
      }
      _prevState = TrackingController.currentState;
    } catch (e) {
      debugPrint('[GpsWatchdog] check failed: $e');
    } finally {
      _busy = false;
    }
  }

  static Future<void> _pauseBecause(GpsIssue why) async {
    final sessionId = TrackingController.activeSessionId;
    final sectionId = TrackingController.activeSection?.id;
    final miles = TrackingController.activeSection?.totalMiles ?? 0;
    final since = _offSince ?? DateTime.now();
    final gpsOff = why == GpsIssue.gpsOff;
    final ok = await TrackingController.pauseTracking(
      reason: gpsOff ? TripPauseReason.gpsOff : TripPauseReason.locationPermissionOff,
      automatic: true,
      keepEngine: gpsOff,
    );
    if (!ok) return; // try again on the next check
    await _persist(true, pausedAt: since);
    _setIssue(why);
    unawaited(DiagLog.add(gpsOff ? 'location off: trip paused' : 'location permission off: trip paused'));
    await NotificationService.instance.showLocationOff(permission: !gpsOff);
    try {
      if (sessionId != null) {
        await AuditService.logEvent(
          sessionId: sessionId,
          sectionId: sectionId,
          eventType: gpsOff ? 'GPS_OFF_PAUSE' : 'LOCATION_PERMISSION_OFF_PAUSE',
          payload: {'miles': miles},
        );
      }
    } catch (e) {
      debugPrint('[GpsWatchdog] side effect failed: $e');
    }
  }

  /// The location works again and this watchdog had paused the trip: carry on.
  static Future<void> _restore(DateTime now) async {
    final next = _nextTryAt;
    if (next != null && now.isBefore(next)) return;
    final pausedAt = _pausedAt;
    final minutes = pausedAt == null ? 0 : now.difference(pausedAt).inMinutes;
    final auto = DriveWake.isSupported && await AutoTripDetectionService.instance.isArmedNow();

    if (!continuesSameTrip(pausedAt: pausedAt, now: now, autoDetect: auto)) {
      final app = TrackingController.currentGigApp;
      final closed = await TrackingController.closeAfterLocationOff(offSince: pausedAt!);
      if (closed) {
        await _clear();
        unawaited(DiagLog.add('location back after $minutes min: old trip closed, checking for a drive'));
        await NotificationService.instance.showLocationBack(sameTrip: false);
        unawaited(TripHost.holdFor(() => AutoTripDetectionService.instance.onLocationRestored(app)));
        return;
      }
      // It could not be closed (no connection): never leave the driver unrecorded.
    }

    final ok = await TrackingController.resumeTracking(locationOffSince: pausedAt ?? now);
    if (ok) {
      await _clear();
      _runningSince = now;
      unawaited(DiagLog.add('location back after $minutes min: trip resumed'));
      await NotificationService.instance.showLocationBack(sameTrip: true);
      return;
    }
    _nextTryAt = now.add(_retryEvery);
    _setIssue(GpsIssue.gpsBackOn);
    if (!_failNoticeShown) {
      _failNoticeShown = true;
      unawaited(DiagLog.add('location back, but the trip could not resume by itself'));
      await NotificationService.instance.showLocationNeedsResume();
    }
  }

  static Future<void> _checkSignal(DateTime now) async {
    if (_mock) return;
    final lastTick = TrackingController.lastGpsTickAt;

    // A fresh point after a "no signal" notice: the signal is back.
    if (issue.value == GpsIssue.noSignal &&
        lastTick != null &&
        _noSignalSince != null &&
        lastTick.isAfter(_noSignalSince!)) {
      unawaited(DiagLog.add('signal back'));
      await _clear();
    }

    final alive = [lastTick, _lastProbeOkAt, _runningSince].whereType<DateTime>().fold<DateTime?>(
          null,
          (a, b) => a == null || b.isAfter(a) ? b : a,
        );
    if (!shouldProbe(now: now, lastAlive: alive, lastProbe: _lastProbeAt)) return;

    _lastProbeAt = now;
    try {
      await geo.Geolocator.getCurrentPosition(
        locationSettings: const geo.LocationSettings(
          accuracy: geo.LocationAccuracy.low,
          timeLimit: Duration(seconds: 20),
        ),
      );
      _lastProbeOkAt = DateTime.now();
      if (issue.value == GpsIssue.noSignal) await _clear();
    } on TimeoutException {
      if (issue.value != GpsIssue.noSignal) {
        _noSignalSince = now;
        unawaited(DiagLog.add('no signal: location on but no position'));
        _setIssue(GpsIssue.noSignal);
      }
    } catch (_) {
      // Location errors that are not a timeout are handled by the on/off check above.
    }
  }

  // ---------------------------------------------------------------
  // Another app faking the position (fed by the location engine)
  // ---------------------------------------------------------------
  /// A point Android marked as faked.
  static void onMockFix() {
    final now = DateTime.now();
    _lastMockAt = now;
    if (_mock) return;
    _mock = true;
    _setIssue(GpsIssue.mockLocation);
    unawaited(DiagLog.add('position faked by another app'));
    final noticed = _lastMockNoticeAt;
    if (noticed == null || now.difference(noticed) >= _mockNoticeEvery) {
      _lastMockNoticeAt = now;
      unawaited(NotificationService.instance.showMockLocation());
    }
    _auditMock('MOCK_LOCATION_START');
  }

  /// A real point. True when it ends a faked stretch: the count starts again from here.
  static bool onRealFix() {
    if (!_mock) return false;
    _endMock();
    unawaited(DiagLog.add('position real again'));
    _auditMock('MOCK_LOCATION_END');
    return true;
  }

  static void _endMock() {
    _mock = false;
    if (issue.value == GpsIssue.mockLocation) _setIssue(GpsIssue.none);
    unawaited(NotificationService.instance.cancelMockNotice());
  }

  /// No trip and no faked point for a while: nothing is known any more.
  static void _forgetOldMock() {
    final at = _lastMockAt;
    if (_mock && at != null && DateTime.now().difference(at) > const Duration(minutes: 2)) _endMock();
  }

  static void _auditMock(String event) {
    final sessionId = TrackingController.activeSessionId;
    if (sessionId == null) return;
    unawaited(() async {
      try {
        await AuditService.logEvent(
          sessionId: sessionId,
          sectionId: TrackingController.activeSection?.id,
          eventType: event,
          payload: {'miles': TrackingController.activeDistance},
        );
      } catch (e) {
        debugPrint('[GpsWatchdog] audit failed: $e');
      }
    }());
  }

  // ---------------------------------------------------------------
  // For the UI
  // ---------------------------------------------------------------
  /// True when a trip can be resumed (GPS on and location permission granted).
  static Future<bool> locationReady() async {
    final v = verdict(
      serviceEnabled: await geo.Geolocator.isLocationServiceEnabled(),
      permission: await geo.Geolocator.checkPermission(),
    );
    return v == GpsVerdict.ok;
  }

  static Future<void> openSettings() async {
    try {
      if (!await geo.Geolocator.isLocationServiceEnabled()) {
        await geo.Geolocator.openLocationSettings();
      } else {
        await geo.Geolocator.openAppSettings();
      }
    } catch (e) {
      debugPrint('[GpsWatchdog] open location settings: $e');
    }
  }
}
