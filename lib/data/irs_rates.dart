// Olympus Mont Systems LLC - ControlMiles
// lib/data/irs_rates.dart
//
// The one source of the IRS standard mileage rates: the PDF, the CSV, the dashboard
// badge, the trip cards and the Rates screen all read them from here.
//
// The rate that applies depends on the date you drove, not the date you file
// (irs.gov/tax-professionals/standard-mileage-rates); the IRS even split 2026 at July 1
// (72.5c, then 76c). So rates are a list of periods, and every call passes the drive date.
//
// Rates as data (2026-12-07): the periods come from the server table
// public.irs_mileage_rates (gig database), kept on the phone, with the 2026 rates below
// built in for a first start offline. When the IRS publishes a new rate (the 2027 one is due
// mid/late December 2026) one insert in that table reaches every phone at its next start, with
// no new build. A drive date after the last known period keeps the last known rate until then
// (isPublishedFor says so, and the Rates screen shows it).

import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// One IRS rate period: from [from] (a calendar day) until the next period starts.
@immutable
class IrsRatePeriod {
  const IrsRatePeriod({
    required this.from,
    required this.businessCents,
    required this.medicalMovingCents,
    required this.charitableCents,
  });

  /// First day the rates apply (UTC midnight of that calendar day).
  final DateTime from;
  final double businessCents;
  final double medicalMovingCents;
  final double charitableCents;

  static IrsRatePeriod? fromJson(Map<String, dynamic> j) {
    final from = DateTime.tryParse('${j['effective_from']}');
    final business = _num(j['business_cents']);
    final medical = _num(j['medical_moving_cents']);
    final charity = _num(j['charitable_cents']);
    if (from == null || business == null || medical == null || charity == null) return null;
    // Same limits as the table's checks: a broken row never prices a trip.
    if (business <= 0 || business >= 500 || medical < 0 || medical >= 500 || charity < 0 || charity >= 500) {
      return null;
    }
    return IrsRatePeriod(
      from: DateTime.utc(from.year, from.month, from.day),
      businessCents: business,
      medicalMovingCents: medical,
      charitableCents: charity,
    );
  }

  Map<String, dynamic> toJson() => {
        'effective_from':
            '${from.year.toString().padLeft(4, '0')}-${from.month.toString().padLeft(2, '0')}-${from.day.toString().padLeft(2, '0')}',
        'business_cents': businessCents,
        'medical_moving_cents': medicalMovingCents,
        'charitable_cents': charitableCents,
      };

  static double? _num(Object? v) => v is num ? v.toDouble() : double.tryParse('$v');
}

class IrsRates {
  IrsRates._();

  static const _prefsKey = 'irs_mileage_rates_v1';

  /// Shipped with the app: 2026 (irs.gov, confirmed 2026-08-28). Charitable is 14c by law.
  static final List<IrsRatePeriod> builtIn = List.unmodifiable([
    IrsRatePeriod(from: DateTime.utc(2026, 1, 1), businessCents: 72.5, medicalMovingCents: 20.5, charitableCents: 14),
    IrsRatePeriod(from: DateTime.utc(2026, 7, 1), businessCents: 76.0, medicalMovingCents: 23.5, charitableCents: 14),
  ]);

  static List<IrsRatePeriod> _periods = builtIn;

  /// Known periods, oldest first.
  static List<IrsRatePeriod> get periods => _periods;

  /// Built-in periods plus [extra]; a date in both keeps the [extra] one (the server wins).
  static List<IrsRatePeriod> merge(Iterable<IrsRatePeriod> extra) {
    final byDay = {for (final p in builtIn) p.from: p};
    for (final p in extra) {
      byDay[p.from] = p;
    }
    final list = byDay.values.toList()..sort((a, b) => a.from.compareTo(b.from));
    return List.unmodifiable(list);
  }

  @visibleForTesting
  static void setForTest(Iterable<IrsRatePeriod> extra) => _periods = merge(extra);

  @visibleForTesting
  static void resetForTest() => _periods = builtIn;

  /// The calendar day the driver drove on (phone's time zone), as UTC midnight.
  static DateTime _day(DateTime driveDate) {
    final l = driveDate.toLocal();
    return DateTime.utc(l.year, l.month, l.day);
  }

  /// The period in effect on [driveDate]. Before the first known period: the first one.
  static IrsRatePeriod periodFor(DateTime driveDate) {
    final day = _day(driveDate);
    var found = _periods.first;
    for (final p in _periods) {
      if (p.from.isAfter(day)) break;
      found = p;
    }
    return found;
  }

  /// False when [driveDate] falls in a year the IRS rate is not known for yet (for example
  /// January 2027 before the 2027 row is added): the last known rate is being used.
  static bool isPublishedFor(DateTime driveDate) {
    final day = _day(driveDate);
    return _periods.any((p) => p.from.year == day.year && !p.from.isAfter(day));
  }

  /// The copy saved on the phone (from the last server read). Called once before the first
  /// screen; a small preferences read.
  static Future<void> loadCached() async {
    try {
      final raw = (await SharedPreferences.getInstance()).getString(_prefsKey);
      if (raw == null) return;
      _periods = merge(_parse(jsonDecode(raw)));
    } catch (e) {
      debugPrint('[IrsRates] cached rates unreadable: $e');
    }
  }

  /// Reads public.irs_mileage_rates and keeps it on the phone. Offline, or before the table
  /// exists, nothing changes. Returns true when the known rates changed.
  static Future<bool> refresh() async {
    _lastRefresh = DateTime.now();
    try {
      final rows = await Supabase.instance.client
          .from('irs_mileage_rates')
          .select('effective_from, business_cents, medical_moving_cents, charitable_cents')
          .order('effective_from')
          .timeout(const Duration(seconds: 15));
      final fromServer = _parse(rows);
      if (fromServer.isEmpty) return false;
      final next = merge(fromServer);
      final changed = jsonEncode(next.map((p) => p.toJson()).toList()) !=
          jsonEncode(_periods.map((p) => p.toJson()).toList());
      _periods = next;
      await (await SharedPreferences.getInstance())
          .setString(_prefsKey, jsonEncode(fromServer.map((p) => p.toJson()).toList()));
      return changed;
    } catch (e) {
      debugPrint('[IrsRates] refresh skipped: $e');
      return false;
    }
  }

  static DateTime? _lastRefresh;

  /// [refresh], at most every 12 hours: called when the app comes back to the front, since
  /// a driver's app can stay alive for days behind the tracking notification.
  static Future<void> refreshIfStale() async {
    final last = _lastRefresh;
    if (last != null && DateTime.now().difference(last) < const Duration(hours: 12)) return;
    await refresh();
  }

  static List<IrsRatePeriod> _parse(Object? data) {
    if (data is! List) return const [];
    final out = <IrsRatePeriod>[];
    for (final row in data) {
      if (row is! Map) continue;
      final p = IrsRatePeriod.fromJson(Map<String, dynamic>.from(row));
      if (p != null) out.add(p);
    }
    return out;
  }
}

/// Business rate in effect on [driveDate], in cents per mile.
double ratePerMileCentsForDate(DateTime driveDate) => IrsRates.periodFor(driveDate).businessCents;

/// Rate in cents per mile by trip purpose on [driveDate] (2026-11-05, the "Rates"
/// screen). Business-group purposes (and gig trips, saved as business) use the business
/// rate; personal ones are not deductible.
double ratePerMileCentsForPurpose(String? purpose, DateTime driveDate) {
  final p = IrsRates.periodFor(driveDate);
  switch (purpose) {
    case 'medical':
    case 'moving':
      return p.medicalMovingCents;
    case 'charitable':
      return p.charitableCents;
    case 'work':
    case 'education':
    case 'personal':
      return 0.0;
    default:
      return p.businessCents;
  }
}

/// Estimated deduction for a single trip/session, using the rate that
/// actually applied on [driveDate] -- never a flat year-round rate.
double calculateIrsDeductionEstimate(double miles, DateTime driveDate) =>
    (miles * ratePerMileCentsForDate(driveDate)) / 100.0;

/// Sums the deduction across many dated trips, each priced at the rate
/// that applied on ITS OWN drive date.
double calculateIrsDeductionEstimateForTrips(
  Iterable<({double miles, DateTime date})> trips,
) {
  double total = 0.0;
  for (final t in trips) {
    total += calculateIrsDeductionEstimate(t.miles, t.date);
  }
  return total;
}

/// "$0.725" / "$0.76": as many decimals as the rate really has.
String formatRateDollars(double cents) {
  final text = (cents / 100).toStringAsFixed(3);
  return '\$${text.endsWith('0') ? text.substring(0, text.length - 1) : text}';
}
