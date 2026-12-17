// Olympus Mont Systems LLC - ControlMiles
// lib/tracking/trip_inactivity.dart
//
// A trip that stops moving (2026-11-07, explicit decision, same for every plan;
// 10 minutes until 2026-11-09, when the owner lowered it):
// after 5 minutes without movement the trip is closed by itself, ending when the
// car stopped, and a notice says so. Moving again starts a new trip. The driver
// can always end it sooner with End trip. Personal trips only: fleet trips are
// never touched.
//
// Why the clock lives in SharedPreferences: GPS fixes may be handled in the app
// or in another engine Android started while the app is closed, and a phone that
// sits still sends no fixes at all. The last-motion time is written by whichever
// isolate sees the movement and read back (with a reload) by the timer and by the
// next fix, so they all agree.
//
// What counts as motion: a valid fix at 2.5 m/s or faster, or a jump of 25 m or
// more since the previous one. GPS jitter while parked is smaller than both
// (2026-11-09: a parked phone read 1.5 m/s, the old limit, and restarted the clock).
//
// A phone with no signal, or whose position another app is faking, sends no usable fixes
// either, and that is not a parked car (2026-12-15): the trip waits for it to come back
// for up to [blindPatience], and then ends when the car was last seen moving.
//
// 2026-12-17 (owner: "cut the 5-minute close if it feels the car moving"): before a
// trip is closed for standing still, the phone takes one fresh position. If the car is
// moving (driving speed, or 150 m from where it was last seen) the trip stays open and
// the 5 minutes start again.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart' as geo;
import 'package:shared_preferences/shared_preferences.dart';

import '../services/diag_log.dart';
import '../services/notification_service.dart';
import 'first_trip.dart';
import 'gps_watchdog.dart';
import 'tracking_controller.dart';

class TripInactivity {
  TripInactivity._();

  static const Duration stillFor = Duration(minutes: 5);
  static const Duration blindPatience = Duration(minutes: 30);
  // After the position is back, time for a good fix to say whether the car moves.
  static const Duration _backGrace = Duration(seconds: 60);
  static const double movingSpeedMps = 2.5;
  static const double movingJumpMeters = 25.0;
  // The last look before closing: farther than this from the last point means the
  // car went somewhere (GPS drift while parked stays well under it).
  static const double lookMovedMeters = 150.0;
  static const double _lookMaxAccuracy = 50.0;

  static const _kLastMotion = 'trip_last_motion_ms';

  static Timer? _timer;
  static DateTime _lastWrite = DateTime.fromMillisecondsSinceEpoch(0);
  static DateTime _lastCheck = DateTime.fromMillisecondsSinceEpoch(0);
  static bool _acting = false;
  static DateTime? _blindUntil;

  /// Called for every valid GPS fix of a running trip.
  static Future<void> onFix({required double speedMps, required double jumpMeters}) async {
    ensureWatching();
    if (speedMps >= movingSpeedMps || jumpMeters >= movingJumpMeters) {
      await noteMotion();
    }
    // Checked at most every 20 s from the fix path: it only needs to run when
    // fixes are arriving but the phone has not really moved.
    final now = DateTime.now();
    if (now.difference(_lastCheck) >= const Duration(seconds: 20)) {
      _lastCheck = now;
      unawaited(check());
    }
  }

  /// Stamps "the phone moved just now" (written at most every 10 s).
  static Future<void> noteMotion({bool force = false}) async {
    final now = DateTime.now();
    if (!force && now.difference(_lastWrite) < const Duration(seconds: 10)) return;
    _lastWrite = now;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt(_kLastMotion, now.millisecondsSinceEpoch);
    } catch (e) {
      debugPrint('[TripInactivity] noteMotion failed: $e');
    }
  }

  /// A trip just started or resumed: the clock starts now.
  static Future<void> reset() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt(_kLastMotion, DateTime.now().millisecondsSinceEpoch);
    } catch (e) {
      debugPrint('[TripInactivity] reset failed: $e');
    }
    ensureWatching();
  }

  /// Timer for when no fixes arrive (the phone is still).
  static void ensureWatching() {
    if (_timer?.isActive ?? false) return;
    _timer = Timer.periodic(const Duration(seconds: 30), (_) => check());
  }

  /// The trip ended or paused: stop watching.
  static void clear() {
    _timer?.cancel();
    _timer = null;
    unawaited(() async {
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.remove(_kLastMotion);
      } catch (_) {}
    }());
  }

  /// When the trip should end: the moment the car stopped, once it has been
  /// still for [stillFor]; null while it is still a trip.
  static DateTime? endOfStillTrip({required DateTime lastMotion, required DateTime now}) =>
      now.difference(lastMotion) >= stillFor ? lastMotion : null;

  /// Nothing can be said about a car whose position is missing or faked, for a while.
  static bool waitsForPosition({required bool blind, required DateTime lastMotion, required DateTime now}) =>
      blind && now.difference(lastMotion) < blindPatience;

  /// The last look before closing: does a fresh position say the car is moving?
  @visibleForTesting
  static bool lookSaysMoving({required double speedMps, required double accuracy, double? metersFromLast}) {
    if (accuracy <= 0 || accuracy > _lookMaxAccuracy) return false;
    if (speedMps >= movingSpeedMps) return true;
    return metersFromLast != null && metersFromLast >= lookMovedMeters;
  }

  static Future<bool> _carMovesNow(SharedPreferences prefs) async {
    try {
      final pos = await geo.Geolocator.getCurrentPosition(
        locationSettings: const geo.LocationSettings(
          accuracy: geo.LocationAccuracy.high,
          timeLimit: Duration(seconds: 20),
        ),
      );
      final lat = prefs.getDouble('trip_last_fix_lat');
      final lng = prefs.getDouble('trip_last_fix_lng');
      final meters = lat == null || lng == null
          ? null
          : geo.Geolocator.distanceBetween(lat, lng, pos.latitude, pos.longitude);
      final moving = lookSaysMoving(speedMps: pos.speed, accuracy: pos.accuracy, metersFromLast: meters);
      if (moving && meters != null && meters >= lookMovedMeters) {
        // The next look measures from here, so a car that parked again does close.
        await prefs.setDouble('trip_last_fix_lat', pos.latitude);
        await prefs.setDouble('trip_last_fix_lng', pos.longitude);
      }
      return moving;
    } catch (_) {
      // No fresh position: the fixes already said the car stood still.
      return false;
    }
  }

  static Future<void> check() async {
    if (_acting) return;
    if (TrackingController.currentState != TrackingState.running ||
        TrackingController.activeSessionId == null) {
      return;
    }
    // Fleet trips keep their own rules.
    if (TrackingController.activeOrganizationId != null) return;

    _acting = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      final lastMs = prefs.getInt(_kLastMotion);
      if (lastMs == null) {
        await prefs.setInt(_kLastMotion, DateTime.now().millisecondsSinceEpoch);
        return;
      }
      final now = DateTime.now();
      final lastMotion = DateTime.fromMillisecondsSinceEpoch(lastMs);
      final endedAt = endOfStillTrip(lastMotion: lastMotion, now: now);
      if (GpsWatchdog.blind) _blindUntil = now.add(_backGrace);
      if (endedAt == null) return;
      final blindUntil = _blindUntil;
      if (waitsForPosition(
        blind: blindUntil != null && now.isBefore(blindUntil),
        lastMotion: lastMotion,
        now: now,
      )) {
        unawaited(DiagLog.addSampled('no position: trip kept open', const Duration(minutes: 10)));
        return;
      }
      if (await _carMovesNow(prefs)) {
        DiagLog.add('trip still for ${stillFor.inMinutes} minutes: the car moves, kept open');
        await noteMotion(force: true);
        return;
      }
      DiagLog.add('trip still for ${stillFor.inMinutes} minutes: closing it');
      if (await TrackingController.stopTracking(endedAt: endedAt, reason: TripEndReason.still)) {
        if (TrackingController.lastStopDiscarded || !await FirstTrip.congratulate()) {
          await NotificationService.instance.showTripAutoClosed();
        }
      }
    } catch (e) {
      debugPrint('[TripInactivity] check failed: $e');
    } finally {
      _acting = false;
    }
  }
}
