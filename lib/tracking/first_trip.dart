// Olympus Mont Systems LLC - ControlMiles
// lib/tracking/first_trip.dart
//
// The first trip of an account gets a congratulation instead of the plain "Trip ended"
// notice (2026-12-16, owner's decision). Once: from the second trip on, the usual notice.
//
// "First" is asked to the database (the only closed trip of the account), not to this
// phone: a driver with months of trips who updates or reinstalls is not congratulated.
// A trip cannot close without a connection, so the answer is there when it is needed; if
// it is not, the usual notice shows. Trips too short to keep do not count: the first one
// that is saved does.

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../services/notification_service.dart';

class FirstTrip {
  FirstTrip._();

  static String _key(String userId) => 'first_trip_notice_done_$userId';

  /// Congratulates if the trip just saved is the first of the account. True when the
  /// congratulation was shown, so the usual notice is not.
  static Future<bool> congratulate() async {
    try {
      final client = Supabase.instance.client;
      final userId = client.auth.currentUser?.id;
      if (userId == null) return false;
      return await congratulateWith(
        userId: userId,
        savedTripMiles: () async {
          final rows = await client
              .from('sessions')
              .select('total_miles')
              .eq('user_id', userId)
              .eq('is_closed', true)
              .limit(2);
          return [for (final r in rows) (r['total_miles'] as num?)?.toDouble() ?? 0];
        },
        show: NotificationService.instance.showFirstTrip,
      );
    } catch (e) {
      debugPrint('[FirstTrip] $e');
      return false;
    }
  }

  /// [savedTripMiles]: the miles of the account's saved trips, two at most.
  @visibleForTesting
  static Future<bool> congratulateWith({
    required String userId,
    required Future<List<double>> Function() savedTripMiles,
    required Future<bool> Function(double miles) show,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload(); // the trip may close in the app or in the background engine
    if (prefs.getBool(_key(userId)) ?? false) return false;
    final miles = await savedTripMiles();
    if (miles.isEmpty) return false;
    // Before showing it: twice would be worse than never.
    await prefs.setBool(_key(userId), true);
    return miles.length == 1 && await show(miles.single);
  }
}
