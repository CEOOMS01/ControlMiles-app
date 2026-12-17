// Who ended or paused a trip (2026-12-06): the values the app writes must be the
// ones the database accepts (sessions_end_reason_check, session_sections_pause_reason_check
// in controlmiles-backend/supabase/pending/20261206_gig_trip_end_and_pause_reason.sql).
import 'package:controlmiles/tracking/tracking_controller.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('end reasons are the ones the database accepts', () {
    const allowed = {'manual', 'still', 'interrupted', 'abandoned'};
    for (final r in [TripEndReason.manual, TripEndReason.still, TripEndReason.interrupted]) {
      expect(allowed, contains(r));
    }
  });

  test('pause reasons are the ones the database accepts', () {
    const allowed = {'manual', 'gps_off', 'location_permission_off', 'resume_failed'};
    for (final r in [
      TripPauseReason.manual,
      TripPauseReason.gpsOff,
      TripPauseReason.locationPermissionOff,
      TripPauseReason.resumeFailed,
    ]) {
      expect(allowed, contains(r));
    }
  });
}
