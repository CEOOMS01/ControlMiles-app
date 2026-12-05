// Olympus Mont Systems LLC - ControlMiles
// lib/logic/trip_minimum.dart
//
// How short a whole trip may be before it is not saved (2026-11-25, owner's decision).
//
// A trip tied to a gig app from start to end is kept from half a mile: delivery legs
// are often short and every business mile counts. A General trip (or one that has any
// General part) keeps the old one-mile minimum, which protects against empty trips made
// by sitting in a parked car. The database applies the same rule when a trip closes
// (fn_discard_zero_mile_trip); this mirrors it so the app can tell the driver why a trip
// is not in the history. Keep both in step.

class TripMinimum {
  TripMinimum._();

  /// General trips, and any trip with a General part.
  static const double general = 1.0;

  /// A trip whose every part belongs to a gig app.
  static const double gigApp = 0.5;

  /// The gig app of a section in the database for "General".
  static const String generalApp = 'custom';

  /// The minimum for a trip whose parts belong to [gigApps] (one entry per section).
  static double forSections(Iterable<String?> gigApps) {
    var any = false;
    for (final app in gigApps) {
      any = true;
      if (app == null || app.isEmpty || app == generalApp) return general;
    }
    return any ? gigApp : general;
  }

  /// True when the trip is too short to keep: both the session total and the sum of its
  /// sections are under the minimum (same test as the database).
  static bool isTooShort({
    required double sessionMiles,
    required double sectionsMiles,
    required Iterable<String?> gigApps,
  }) {
    final min = forSections(gigApps);
    return sessionMiles < min && sectionsMiles < min;
  }
}
