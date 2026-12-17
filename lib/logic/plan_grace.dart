// Olympus Mont Systems LLC - ControlMiles
// lib/logic/plan_grace.dart
//
// When may automatic detection turn itself off for a plan problem (2026-11-25).
//
// Before, any answer from the server that was not exactly "premium_entitled = true" (a
// missing profile row, an empty field, a plan that lapsed a minute ago, Play's fast test
// subscriptions) switched detection off, erased the phone's saved "Premium" and kept it
// off until the driver turned it back on. Testers saw "something got unset" after an
// update and lost trips without a word. Now only a clear "not Premium" answer counts,
// only after a grace period, and the driver is told when it happens.

/// What to do with automatic detection after asking the server about the plan.
enum PlanVerdict {
  /// The plan is fine: detect.
  allowed,

  /// The server says the plan lapsed, but the grace period has not run out: detect.
  grace,

  /// The answer is unclear (no signal, no profile row, empty field) and the phone has
  /// no Premium on record: skip this wake-up, change nothing.
  skipOnce,

  /// The plan lapsed and the grace period is over: turn detection off.
  off,
}

class PlanGrace {
  PlanGrace._();

  /// How long automatic trips keep working after the server first reports no Premium.
  static const Duration grace = Duration(days: 3);

  /// [answered]: the server returned the profile row. [entitled]: whether it has a plan with
  /// automatic trips, Basic or Premium since 2026-12-15 (null when the row does not say).
  /// [cachedEntitled]: what the phone last saw. [lapseSince]: when the server first
  /// said "not Premium" (null while it has not).
  static PlanVerdict decide({
    required bool answered,
    required bool? entitled,
    required bool cachedEntitled,
    required DateTime? lapseSince,
    required DateTime now,
  }) {
    if (answered && entitled == true) return PlanVerdict.allowed;
    if (answered && entitled == false) {
      if (lapseSince == null) return PlanVerdict.grace;
      return now.difference(lapseSince) < grace
          ? PlanVerdict.grace
          : PlanVerdict.off;
    }
    // No answer, or an answer that says nothing: the phone's copy decides, and a doubt
    // never turns anything off.
    return cachedEntitled ? PlanVerdict.allowed : PlanVerdict.skipOnce;
  }
}
