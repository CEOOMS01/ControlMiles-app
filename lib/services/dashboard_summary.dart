// Olympus Mont Systems LLC - ControlMiles
// lib/services/dashboard_summary.dart
//
// The figures of the home screen (2026-12-15, the "ring per app" dashboard): today's
// miles per app, and the miles of the chosen period (this week, month or year) for the
// header. One server read for all of them, and one place that counts. Trips are counted
// as My Trips shows them (one per app leg) and priced the same way (TripData.deduction:
// each leg at the rate of its own category and day), so the two screens always agree.

import 'package:supabase_flutter/supabase_flutter.dart';

import '../models/session_section.dart';
import '../widgets/trip_card.dart';

/// Miles driven for one app.
class AppMiles {
  final String appId;
  final double miles;
  const AppMiles(this.appId, this.miles);
}

/// Adds up legs per app, keeping the order in which each app first appears (a ring
/// segment keeps its place and color while it grows).
List<AppMiles> milesPerApp(Iterable<AppMiles> legs) {
  final sums = <String, double>{};
  for (final l in legs) {
    sums[l.appId] = (sums[l.appId] ?? 0) + l.miles;
  }
  return [for (final e in sums.entries) AppMiles(e.key, e.value)];
}

class DashboardTotals {
  final double miles;
  final double deduction;
  final int trips;
  const DashboardTotals({this.miles = 0, this.deduction = 0, this.trips = 0});

  static DashboardTotals of(Iterable<TripData> trips) {
    var miles = 0.0, deduction = 0.0, count = 0;
    for (final t in trips) {
      miles += t.miles;
      deduction += t.deduction;
      count++;
    }
    return DashboardTotals(miles: miles, deduction: deduction, trips: count);
  }
}

class DashboardSummary {
  /// 'week' (from Monday) | 'month' | 'year', chosen in Preferences.
  final String period;
  final double periodMiles;
  final List<AppMiles> todayByApp;
  final DashboardTotals today;

  /// Any finished trip, of any date.
  final bool hasTrips;

  const DashboardSummary({
    this.period = 'week',
    this.periodMiles = 0,
    this.todayByApp = const [],
    this.today = const DashboardTotals(),
    this.hasTrips = false,
  });

  static DateTime _midnight(DateTime d) => DateTime(d.year, d.month, d.day);

  /// First day of [period] in the phone's time.
  static DateTime periodStart(String period, DateTime now) => switch (period) {
        'month' => DateTime(now.year, now.month),
        'year' => DateTime(now.year),
        // By calendar, not by 24 h, so a clock change never shifts a day.
        _ => DateTime(now.year, now.month, now.day - (now.weekday - 1)),
      };

  factory DashboardSummary.fromRows(List<Map<String, dynamic>> rows, {required String period, required DateTime now}) {
    final trips = [
      for (final r in rows)
        if (r['is_closed'] == true) ...TripData.splitFromRow(r),
    ].where((t) => t.start != null).toList()
      ..sort((a, b) => a.start!.compareTo(b.start!));
    DateTime dayOf(TripData t) => _midnight(t.start!.toLocal());

    final today = _midnight(now);
    final from = periodStart(period, now);
    final todayTrips = trips.where((t) => dayOf(t) == today).toList();
    return DashboardSummary(
      period: period,
      todayByApp: milesPerApp([
        for (final t in todayTrips) AppMiles(t.sections.isEmpty ? 'custom' : t.sections.first.gigApp, t.miles),
      ]),
      today: DashboardTotals.of(todayTrips),
      periodMiles: trips.where((t) => !dayOf(t).isBefore(from)).fold<double>(0, (a, t) => a + t.miles),
      hasTrips: trips.isNotEmpty,
    );
  }

  static const _columns = 'id, user_id, start_time, end_time, total_miles, total_duration_seconds, is_closed, '
      'session_sections(id, session_id, user_id, gig_app, section_status, start_time, end_time, total_miles, '
      'total_duration_seconds, irs_purpose)';

  /// Reads the trips the home screen needs. Null without a signed-in user; a failed read
  /// throws, and the screen keeps what it already shows.
  static Future<DashboardSummary?> load(String period) async {
    final db = Supabase.instance.client;
    final user = db.auth.currentUser;
    if (user == null) return null;
    final now = DateTime.now();
    final from = periodStart(period, now); // never later than today

    PostgrestFilterBuilder<PostgrestList> closedTrips() => db
        .from('sessions')
        .select(_columns)
        .eq('user_id', user.id)
        // Personal trips only: fleet trips live in ControlMiles Fleet.
        .isFilter('organization_id', null)
        .eq('is_closed', true);

    final rows = <Map<String, dynamic>>[];
    // In pages: one answer brings 1,000 rows at most, and a year can have more.
    for (var at = 0;; at += 500) {
      final page = await closedTrips()
          .gte('start_time', from.toUtc().toIso8601String())
          .order('start_time', ascending: false)
          .range(at, at + 499);
      rows.addAll(page);
      if (page.length < 500) break;
    }
    // Nothing in this period: is there any trip at all?
    if (rows.isEmpty) rows.addAll(await closedTrips().order('start_time', ascending: false).limit(1));
    return DashboardSummary.fromRows(rows, period: period, now: now);
  }

  /// The finished legs (earlier apps) of the trip being recorded, oldest first.
  static Future<List<SessionSection>> finishedLegs(String sessionId) async {
    final rows = await Supabase.instance.client
        .from('session_sections')
        .select('id, session_id, user_id, gig_app, section_status, start_time, end_time, total_miles, '
            'total_duration_seconds, irs_purpose')
        .eq('session_id', sessionId)
        .order('start_time');
    return rows.map(SessionSection.fromMap).where((s) => s.isClosed).toList();
  }
}
