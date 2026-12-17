// Olympus Mont Systems LLC - ControlMiles
// lib/services/notification_service.dart
//
// 2026-11-06: ControlMiles keeps four notifications, no more:
//   1. the trip-recording notice (the tracking engine's foreground service, in
//      tracelet_engine.dart -- Android requires it while a trip records);
//   2. "Checking your drive..." while the phone wakes up for a detected drive
//      (packages/cm_drive_wake, a short-lived foreground service);
//   3. "Did you finish your trip?" after 5 minutes without moving (this file);
//   4. "Trip finished" when the app closed a trip that sat still (this file). The first
//      trip of an account gets a congratulation instead, once (2026-12-16, first_trip.dart).
// 2026-12-15, the owner's decision: also when the phone's location goes off and comes
// back (one notice that replaces itself; with no trip open the native side shows it,
// LocationSwitch.kt) and when another app fakes the position.
// Everything else that used to live here (forgotten-trip and pause reminders,
// the weekly summary, work-hours and work-place reminders, GPS alerts, app-switch
// and auto-start notices...) was removed. Alarms scheduled by older versions are
// cancelled in [_cancelOldNotifications] so they never fire after an update.
//
// Only LOCAL notifications, raised by the app's own process. No push backend.

import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../i18n/app_texts.dart';
import '../theme/app_colors.dart';
import '../tracking/gps_watchdog.dart';
import '../tracking/tracking_notification.dart';

class NotificationService {
  NotificationService._internal();
  static final NotificationService instance = NotificationService._internal();

  final FlutterLocalNotificationsPlugin _plugin = FlutterLocalNotificationsPlugin();

  bool _initialized = false;

  static const int _tripInfoId = 1045;
  // Location off / back: shared with the native side (LocationSwitch.kt).
  static const int _locationId = 1046;
  static const int _mockId = 1047;
  static const String _settingsPayload = 'location_settings';

  static const String _channelId = 'controlmiles_trip_alerts';
  static const String _channelName = 'Trip alerts';
  static const String _channelDescription = 'Tells you when a trip that stopped moving was closed';

  // Ids and channels of the notifications that no longer exist: cancelled and
  // removed once on startup so an update leaves nothing behind (scheduled alarms
  // included).
  static const List<int> _oldIds = [
    1044, // "did you end your trip?" (2026-11-07: closed without asking now)
    1001, 1002, 1004, 1005, 1006, // forgotten trip, weekly summary, app switch, auto start, auto failed
    1007, 1008, 1009, 1010, 1011, 1012, // pause reminder ladder
    1013, 1014, // paused status, GPS alert
    1020, 1021, 1022, 1023, 1024, 1025, 1026, // work-hours start
    1030, 1031, 1032, 1033, 1034, 1035, 1036, // work-hours end
    1040, 1041, 1042, 1043, // work places
  ];
  static const List<String> _oldChannels = [
    'controlmiles_reminders',
    'controlmiles_switch_confirm',
    'controlmiles_pause_reminder',
    'controlmiles_paused_status',
    'controlmiles_work_schedule',
    'controlmiles_gps_alert',
  ];

  // The app's navigator, set from main.dart (work places use it to open the app).
  GlobalKey<NavigatorState>? navigatorKey;

  // ============================================================
  // INIT
  // ============================================================
  Future<void> init({GlobalKey<NavigatorState>? navigatorKey}) async {
    if (_initialized) return;
    this.navigatorKey = navigatorKey;
    await _lightInit();
    await _requestPermissions();
  }

  /// Setup that is safe from the background isolate too (it never opens system
  /// settings screens).
  Future<bool> _lightInit() async {
    if (_initialized) return true;
    try {
      // The white silhouette icon: Android keeps only the alpha channel of a small
      // icon, so the full-colour launcher icon would show as a solid white square.
      await _plugin.initialize(
        const InitializationSettings(
          android: AndroidInitializationSettings('@drawable/ic_stat_tracking'),
          iOS: DarwinInitializationSettings(
            requestAlertPermission: false,
            requestBadgePermission: false,
            requestSoundPermission: false,
          ),
        ),
        onDidReceiveNotificationResponse: _onNotificationTapped,
      );
      final android = _plugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
      await android?.createNotificationChannel(const AndroidNotificationChannel(
        _channelId,
        _channelName,
        description: _channelDescription,
        importance: Importance.high,
      ));
      await _cancelOldNotifications(android);
      _initialized = true;
      // The tap that opened the app when it was closed does not reach the callback.
      final launch = await _plugin.getNotificationAppLaunchDetails();
      final tapped = launch?.notificationResponse;
      if ((launch?.didNotificationLaunchApp ?? false) && tapped != null) _onNotificationTapped(tapped);
      return true;
    } catch (e) {
      debugPrint('[NotificationService] init failed: $e');
      return false;
    }
  }

  Future<void> _cancelOldNotifications(AndroidFlutterLocalNotificationsPlugin? android) async {
    try {
      for (final id in _oldIds) {
        await _plugin.cancel(id);
      }
      for (final c in _oldChannels) {
        await android?.deleteNotificationChannel(c);
      }
    } catch (e) {
      debugPrint('[NotificationService] cleaning old notifications failed: $e');
    }
  }

  Future<void> _requestPermissions() async {
    try {
      // Android asks for the notification permission on the step-by-step
      // permissions page, with an explanation. Only iOS asks here.
      if (!Platform.isAndroid) {
        await _plugin
            .resolvePlatformSpecificImplementation<IOSFlutterLocalNotificationsPlugin>()
            ?.requestPermissions(alert: true, badge: true, sound: true);
      }
    } catch (e) {
      debugPrint('[NotificationService] Permission request failed: $e');
    }
  }

  void _onNotificationTapped(NotificationResponse response) {
    // Every notice opens the app; those about the location go on to its settings.
    if (response.payload == _settingsPayload || response.actionId == _settingsPayload) {
      unawaited(GpsWatchdog.openSettings());
    }
  }

  // The language comes straight from SharedPreferences (same key as AppState),
  // because this can run in the background with no BuildContext.
  Future<String> _tr(String key) async {
    final prefs = await SharedPreferences.getInstance();
    final langCode = prefs.getString('controlmiles_lang') ?? 'en';
    return AppTexts.get(key, langCode);
  }

  /// The Settings switch: turning notifications off clears what is showing.
  Future<void> setEnabled(bool enabled) async {
    if (!enabled) await cancelAll();
  }

  Future<void> cancelAll() async {
    await _plugin.cancelAll();
  }

  // ============================================================
  // A TRIP THAT STOPPED MOVING (see TripInactivity): a plain notice of what
  // the app just did.
  // ============================================================
  /// Automatic detection switched itself off because the plan lapsed (see PlanGrace).
  Future<void> showAutoTrackingOff() async {
    if (!await _lightInit()) return;
    final title = await _tr('auto_off_title');
    final body = await _tr('auto_off_body');
    await _plugin.show(
      _tripInfoId,
      title,
      body,
      const NotificationDetails(
        android: AndroidNotificationDetails(
          _channelId,
          _channelName,
          channelDescription: _channelDescription,
          importance: Importance.high,
          priority: Priority.high,
          color: kBrandSeed,
        ),
      ),
      payload: 'trip_info',
    );
  }

  /// The car moved, but the account is in use on another phone, so this one recorded
  /// nothing (2026-12-15, see ActiveDeviceService).
  Future<void> showOtherDeviceInUse(String? device) async {
    if (!await _lightInit()) return;
    final title = await _tr('other_device_notice_title');
    final body = (await _tr('other_device_notice_body'))
        .replaceFirst('{device}', device == null || device.isEmpty ? await _tr('other_device_unknown') : device);
    await _plugin.show(
      _tripInfoId,
      title,
      body,
      NotificationDetails(
        android: AndroidNotificationDetails(
          _channelId,
          _channelName,
          channelDescription: _channelDescription,
          importance: Importance.high,
          priority: Priority.high,
          color: kBrandSeed,
          styleInformation: BigTextStyleInformation(body),
        ),
      ),
      payload: 'trip_info',
    );
  }

  /// The app closed a trip that sat still for too long.
  Future<void> showTripAutoClosed() async {
    if (!await _lightInit()) return;
    final title = await _tr('trip_autoclosed_title');
    final body = await _tr('trip_autoclosed_body');
    await _plugin.show(
      _tripInfoId,
      title,
      body,
      const NotificationDetails(
        android: AndroidNotificationDetails(
          _channelId,
          _channelName,
          channelDescription: _channelDescription,
          importance: Importance.high,
          priority: Priority.high,
          color: kBrandSeed,
        ),
      ),
      payload: 'trip_info',
    );
  }

  /// The account's first saved trip (see FirstTrip), in place of [showTripAutoClosed].
  Future<bool> showFirstTrip(double miles) async {
    if (!await _lightInit()) return false;
    final prefs = await SharedPreferences.getInstance();
    final metric = prefs.getBool('controlmiles_unit_system') ?? false;
    final title = await _tr('first_trip_title');
    final body = (await _tr('first_trip_body'))
        .replaceFirst('{miles}', trackingNotificationText(miles: miles, metric: metric));
    await _plugin.show(
      _tripInfoId,
      title,
      body,
      NotificationDetails(
        android: AndroidNotificationDetails(
          _channelId,
          _channelName,
          channelDescription: _channelDescription,
          importance: Importance.high,
          priority: Priority.high,
          color: kBrandSeed,
          styleInformation: BigTextStyleInformation(body),
        ),
      ),
      payload: 'trip_info',
    );
    return true;
  }

  // ============================================================
  // THE PHONE'S LOCATION (see GpsWatchdog)
  // ============================================================
  Future<void> _showLocation(int id, String titleKey, String bodyKey, {bool settings = false}) async {
    try {
      if (!((await SharedPreferences.getInstance()).getBool('notifications_enabled') ?? true)) return;
      if (!await _lightInit()) return;
      final title = await _tr(titleKey);
      final body = await _tr(bodyKey);
      await _plugin.show(
        id,
        title,
        body,
        NotificationDetails(
          android: AndroidNotificationDetails(
            _channelId,
            _channelName,
            channelDescription: _channelDescription,
            importance: Importance.high,
            priority: Priority.high,
            color: kBrandSeed,
            styleInformation: BigTextStyleInformation(body),
            actions: [
              if (settings)
                AndroidNotificationAction(
                  _settingsPayload,
                  await _tr('gps_open_settings'),
                  showsUserInterface: true,
                ),
            ],
          ),
        ),
        payload: settings ? _settingsPayload : 'location_info',
      );
    } catch (e) {
      debugPrint('[NotificationService] location notice failed: $e');
    }
  }

  /// The trip is paused: the phone's location went off, or the app lost its permission.
  Future<void> showLocationOff({required bool permission}) => permission
      ? _showLocation(_locationId, 'gps_perm_title', 'gps_perm_body', settings: true)
      : _showLocation(_locationId, 'gps_off_title', 'gps_off_body', settings: true);

  /// The location is off and there is no trip (the paused one was just ended).
  Future<void> showLocationOffIdle() =>
      _showLocation(_locationId, 'gps_off_idle_title', 'gps_off_idle_body', settings: true);

  /// The location is back: the same trip goes on, or the old one closed.
  Future<void> showLocationBack({required bool sameTrip}) => sameTrip
      ? _showLocation(_locationId, 'gps_resumed_title', 'gps_resumed_body')
      : _showLocation(_locationId, 'gps_restarted_title', 'gps_restarted_body');

  /// The location is back but the trip could not go on by itself.
  Future<void> showLocationNeedsResume() => _showLocation(_locationId, 'gps_back_title', 'gps_back_body');

  Future<void> cancelLocationNotice() => _cancel(_locationId);

  Future<void> showMockLocation() => _showLocation(_mockId, 'gps_mock_title', 'gps_mock_body');

  Future<void> cancelMockNotice() => _cancel(_mockId);

  Future<void> _cancel(int id) async {
    try {
      if (await _lightInit()) await _plugin.cancel(id);
    } catch (e) {
      debugPrint('[NotificationService] cancel failed: $e');
    }
  }
}
