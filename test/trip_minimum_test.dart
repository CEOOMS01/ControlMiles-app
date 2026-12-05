import 'package:flutter_test/flutter_test.dart';
import 'package:controlmiles/logic/trip_minimum.dart';

void main() {
  test('a trip tied to one gig app is kept from half a mile', () {
    expect(TripMinimum.forSections(['doordash']), 0.5);
    expect(
      TripMinimum.isTooShort(sessionMiles: 0.6, sectionsMiles: 0.6, gigApps: ['doordash']),
      isFalse,
    );
    expect(
      TripMinimum.isTooShort(sessionMiles: 0.4, sectionsMiles: 0.4, gigApps: ['doordash']),
      isTrue,
    );
  });

  test('a trip that switched between gig apps keeps the half-mile rule', () {
    expect(TripMinimum.forSections(['uber', 'doordash']), 0.5);
  });

  test('a General trip keeps the one-mile minimum', () {
    expect(TripMinimum.forSections(['custom']), 1.0);
    expect(
      TripMinimum.isTooShort(sessionMiles: 0.8, sectionsMiles: 0.8, gigApps: ['custom']),
      isTrue,
    );
    expect(
      TripMinimum.isTooShort(sessionMiles: 1.2, sectionsMiles: 1.2, gigApps: ['custom']),
      isFalse,
    );
  });

  test('any General part puts the whole trip back on one mile', () {
    expect(TripMinimum.forSections(['doordash', 'custom']), 1.0);
    expect(
      TripMinimum.isTooShort(sessionMiles: 0.7, sectionsMiles: 0.7, gigApps: ['doordash', 'custom']),
      isTrue,
    );
  });

  test('no sections or an unknown app falls back to one mile', () {
    expect(TripMinimum.forSections(const []), 1.0);
    expect(TripMinimum.forSections([null]), 1.0);
    expect(TripMinimum.forSections(['']), 1.0);
  });

  test('either total over the minimum keeps the trip', () {
    expect(
      TripMinimum.isTooShort(sessionMiles: 0.2, sectionsMiles: 0.7, gigApps: ['lyft']),
      isFalse,
    );
    expect(
      TripMinimum.isTooShort(sessionMiles: 0.7, sectionsMiles: 0.2, gigApps: ['lyft']),
      isFalse,
    );
  });
}
