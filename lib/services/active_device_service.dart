// Olympus Mont Systems LLC - ControlMiles
// lib/services/active_device_service.dart
//
// One phone at a time (owner's decision, 2026-12-15): an account may have several vehicles,
// but only one phone records its trips, so a plan is not shared by several drivers. The
// server keeps which phone is in use (claim_active_device) and refuses a new trip from any
// other (OTHER_DEVICE_ACTIVE); this class asks, remembers the answer and tells the screen
// (widgets/active_device_gate.dart).
//
// Never at the cost of a mile: no signal or a server error means "go on as before", and a
// phone that loses the account finishes the trip it is recording.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';

import 'diag_log.dart';
import 'notification_service.dart';
import 'permission_report_service.dart';

/// What the server said. [active]: this phone is the one in use. [tripElsewhere]: the other
/// phone is recording a trip right now.
typedef ActiveDeviceStatus = ({bool active, String? otherDevice, DateTime? otherSeenAt, bool tripElsewhere});

class ActiveDeviceService {
  ActiveDeviceService._();

  static const String header = 'x-cm-device';
  static const _kId = 'controlmiles_device_id';
  static const _kNoticeAt = 'controlmiles_other_device_notice_at';
  static const _noticeEvery = Duration(hours: 24);
  static const _recheckAfter = Duration(seconds: 60);

  /// Set while another phone has the account; null when this one does (or nobody knows).
  static final ValueNotifier<ActiveDeviceStatus?> blocked = ValueNotifier(null);

  static String? _id;
  static DateTime? _checkedAt;

  /// Random, made on the app's first run and kept across updates. Not a hardware id:
  /// reinstalling the app makes a new one.
  static Future<String> deviceId() async {
    if (_id != null) return _id!;
    final prefs = await SharedPreferences.getInstance();
    var id = prefs.getString(_kId);
    if (id == null) {
      id = const Uuid().v4();
      await prefs.setString(_kId, id);
    }
    return _id = id;
  }

  @visibleForTesting
  static ActiveDeviceStatus parse(Map<String, dynamic> row) => (
        active: row['active'] != false,
        otherDevice: (row['other_device'] as String?)?.trim(),
        otherSeenAt: DateTime.tryParse(row['other_seen_at'] as String? ?? ''),
        tripElsewhere: row['trip_elsewhere'] == true,
      );

  /// Asks the server. Null when nobody is signed in or there was no answer.
  static Future<ActiveDeviceStatus?> check({bool takeOver = false}) async {
    if (Supabase.instance.client.auth.currentUser == null) {
      blocked.value = null;
      return null;
    }
    try {
      final rows = await Supabase.instance.client.rpc('claim_active_device', params: {
        'p_device_id': await deviceId(),
        'p_device_name': await PermissionReportService.deviceModel(),
        'p_take_over': takeOver,
      }).timeout(const Duration(seconds: 8));
      final status = parse(Map<String, dynamic>.from((rows as List).first as Map));
      _checkedAt = DateTime.now();
      if (takeOver || status.active != (blocked.value == null)) {
        DiagLog.add(status.active ? 'this phone is the one in use' : 'another phone is in use', {'takeOver': takeOver});
      }
      blocked.value = status.active ? null : status;
      return status;
    } catch (e) {
      debugPrint('[ActiveDevice] no answer: $e');
      return null;
    }
  }

  /// For app resumes: asks at most once a minute.
  static Future<void> refresh() async {
    final at = _checkedAt;
    if (at != null && blocked.value == null && DateTime.now().difference(at) < _recheckAfter) return;
    await check();
  }

  /// Whether the phone may start a trip by itself. Tells the driver (once a day) when it
  /// may not, because with the app closed nothing else would.
  static Future<bool> mayStartByItself() async {
    final status = await check();
    if (status == null || status.active) return true;
    DiagLog.add('automatic start skipped: another phone is in use');
    final prefs = await SharedPreferences.getInstance();
    final last = prefs.getInt(_kNoticeAt) ?? 0;
    final now = DateTime.now().millisecondsSinceEpoch;
    if (now - last > _noticeEvery.inMilliseconds) {
      await prefs.setInt(_kNoticeAt, now);
      await NotificationService.instance.showOtherDeviceInUse(status.otherDevice);
    }
    return false;
  }

  /// Signing out frees the account for another phone.
  static Future<void> release() async {
    blocked.value = null;
    _checkedAt = null;
    try {
      await Supabase.instance.client
          .rpc('release_active_device', params: {'p_device_id': await deviceId()})
          .timeout(const Duration(seconds: 3));
    } catch (e) {
      debugPrint('[ActiveDevice] not released: $e');
    }
  }
}
