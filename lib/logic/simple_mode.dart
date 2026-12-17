// Olympus Mont Systems LLC - ControlMiles
// lib/logic/simple_mode.dart
//
// Simple mode (owner's decision, 2026-12-05). After the 15-day Premium trial,
// or when the plan (Basic or Premium) lapses, the app is not blocked: it drops to Simple mode,
// which is limited on purpose so the driver misses Premium. It is never
// called "free".
//   * manual trips only (Start/Stop)
//   * at most [monthlyTrips] trips a month, counted from the day the trial ended
//   * 1 vehicle
//   * no export in the app
//   * the last [historyDays] days of history on screen (every trip stays saved)
//   * one report in total, emailed to the account's address
// The database is the real floor (fn_enforce_trial_or_subscription,
// check_and_log_pdf_export, edge function email-simple-report); these helpers
// only let the app say it before the server does.

class SimpleMode {
  SimpleMode._();

  static const int monthlyTrips = 40;
  static const int historyDays = 30;
  static const int trialDays = 15;

  /// Trips counted toward this month's limit start here: the first day of the
  /// month (UTC, as the server counts) or the end of the trial, whichever is later.
  static DateTime tripCountSince({required DateTime? accountCreatedAt, required DateTime now}) {
    final utc = now.toUtc();
    final monthStart = DateTime.utc(utc.year, utc.month);
    if (accountCreatedAt == null) return monthStart;
    final trialEnd = accountCreatedAt.toUtc().add(const Duration(days: trialDays));
    return trialEnd.isAfter(monthStart) ? trialEnd : monthStart;
  }

  /// The oldest day Simple mode shows: midnight, [historyDays] days back.
  static DateTime historyFloor(DateTime now) =>
      DateTime(now.year, now.month, now.day).subtract(const Duration(days: historyDays));

  /// [start] moved up to [floor] when it is older; null floor = no limit.
  static DateTime clampStart(DateTime start, DateTime? floor) =>
      floor != null && start.isBefore(floor) ? floor : start;
}
