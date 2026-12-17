import 'package:controlmiles/data/irs_rates.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  tearDown(IrsRates.resetForTest);

  test('built-in 2026 rates split at July 1', () {
    expect(ratePerMileCentsForDate(DateTime(2026, 6, 30, 21)), 72.5);
    expect(ratePerMileCentsForDate(DateTime(2026, 7, 1, 8)), 76.0);
    expect(ratePerMileCentsForPurpose('medical', DateTime(2026, 3, 1)), 20.5);
    expect(ratePerMileCentsForPurpose('moving', DateTime(2026, 9, 1)), 23.5);
    expect(ratePerMileCentsForPurpose('charitable', DateTime(2026, 9, 1)), 14.0);
    expect(ratePerMileCentsForPurpose('personal', DateTime(2026, 9, 1)), 0.0);
  });

  test('a late-evening drive on June 30 keeps the June rate (local calendar day)', () {
    // 9:30 pm local on June 30 is already July 1 in UTC for US time zones.
    final evening = DateTime(2026, 6, 30, 21, 30);
    expect(ratePerMileCentsForDate(evening), 72.5);
  });

  test('2027 before the IRS publishes: last known rate, marked not published', () {
    final jan = DateTime(2027, 1, 15);
    expect(ratePerMileCentsForDate(jan), 76.0);
    expect(IrsRates.isPublishedFor(jan), isFalse);
    expect(IrsRates.isPublishedFor(DateTime(2026, 12, 7)), isTrue);
  });

  test('a server row for 2027 prices 2027 trips and leaves 2026 alone', () {
    IrsRates.setForTest([
      IrsRatePeriod.fromJson({
        'effective_from': '2027-01-01',
        'business_cents': '78.5',
        'medical_moving_cents': 24,
        'charitable_cents': 14,
      })!,
    ]);
    expect(ratePerMileCentsForDate(DateTime(2027, 1, 2)), 78.5);
    expect(ratePerMileCentsForPurpose('medical', DateTime(2027, 5, 2)), 24.0);
    expect(IrsRates.isPublishedFor(DateTime(2027, 1, 2)), isTrue);
    expect(ratePerMileCentsForDate(DateTime(2026, 12, 31, 23)), 76.0);
    expect(calculateIrsDeductionEstimate(10, DateTime(2027, 2, 1)), closeTo(7.85, 1e-9));
  });

  test('the server wins over a built-in period with the same date', () {
    IrsRates.setForTest([
      IrsRatePeriod.fromJson({
        'effective_from': '2026-07-01',
        'business_cents': 77,
        'medical_moving_cents': 23.5,
        'charitable_cents': 14,
      })!,
    ]);
    expect(IrsRates.periods.length, 2);
    expect(ratePerMileCentsForDate(DateTime(2026, 8, 1)), 77.0);
  });

  test('broken rows are ignored', () {
    expect(IrsRatePeriod.fromJson({'effective_from': 'x', 'business_cents': 70, 'medical_moving_cents': 1, 'charitable_cents': 14}), isNull);
    expect(IrsRatePeriod.fromJson({'effective_from': '2027-01-01', 'business_cents': 0, 'medical_moving_cents': 1, 'charitable_cents': 14}), isNull);
    expect(IrsRatePeriod.fromJson({'effective_from': '2027-01-01', 'business_cents': 7250, 'medical_moving_cents': 1, 'charitable_cents': 14}), isNull);
  });

  test('rate text keeps the decimals the rate really has', () {
    expect(formatRateDollars(72.5), '\$0.725');
    expect(formatRateDollars(76), '\$0.76');
    expect(formatRateDollars(14), '\$0.14');
    expect(formatRateDollars(0), '\$0.00');
  });
}
