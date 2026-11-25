import 'package:flutter_test/flutter_test.dart';
import 'package:controlmiles/logic/plan_grace.dart';

void main() {
  final now = DateTime(2026, 11, 25, 12);

  PlanVerdict decide({
    bool answered = true,
    bool? entitled,
    bool cached = false,
    DateTime? lapse,
  }) => PlanGrace.decide(
    answered: answered,
    entitled: entitled,
    cachedEntitled: cached,
    lapseSince: lapse,
    now: now,
  );

  test('Premium answer is allowed', () {
    expect(decide(entitled: true), PlanVerdict.allowed);
  });

  test('first "not Premium" answer starts the grace period, nothing turns off', () {
    expect(decide(entitled: false, cached: true), PlanVerdict.grace);
  });

  test('inside the grace period detection stays on', () {
    final lapse = now.subtract(const Duration(days: 2, hours: 23));
    expect(decide(entitled: false, lapse: lapse), PlanVerdict.grace);
  });

  test('after the grace period detection turns off', () {
    final lapse = now.subtract(const Duration(days: 3, minutes: 1));
    expect(decide(entitled: false, lapse: lapse), PlanVerdict.off);
  });

  test('a missing profile row never turns anything off', () {
    expect(decide(answered: false, cached: true), PlanVerdict.allowed);
    expect(decide(answered: false, cached: false), PlanVerdict.skipOnce);
  });

  test('an empty premium_entitled field is a doubt, not a lapse', () {
    expect(decide(entitled: null, cached: true), PlanVerdict.allowed);
    expect(decide(entitled: null, cached: false), PlanVerdict.skipOnce);
  });

  test('a doubt after a lapse started does not turn off either', () {
    final lapse = now.subtract(const Duration(days: 9));
    expect(decide(answered: false, cached: false, lapse: lapse), PlanVerdict.skipOnce);
  });
}
