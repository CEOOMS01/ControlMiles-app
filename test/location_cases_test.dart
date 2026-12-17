import 'package:controlmiles/i18n/app_texts.dart';
import 'package:controlmiles/services/diag_report.dart';
import 'package:controlmiles/tracking/gps_watchdog.dart';
import 'package:controlmiles/tracking/trip_inactivity.dart';
import 'package:controlmiles/tracking/trip_start_point.dart';
import 'package:flutter_test/flutter_test.dart';

// 2026-12-15, the owner's decisions: what happens when the phone's location goes off and
// comes back, when there is no signal, and when a trip starts late.
void main() {
  final now = DateTime(2026, 12, 15, 12);

  group('location back on', () {
    bool same(int minutes, {bool auto = true}) => GpsWatchdog.continuesSameTrip(
          pausedAt: now.subtract(Duration(minutes: minutes)),
          now: now,
          autoDetect: auto,
        );

    test('up to 30 minutes it is the same trip', () {
      expect(same(1), isTrue);
      expect(same(30), isTrue);
    });
    test('later, the old trip closes', () => expect(same(31), isFalse));
    test('without automatic detection nothing else would record: same trip', () {
      expect(same(240, auto: false), isTrue);
    });
    test('unknown pause time (an older version paused it): same trip', () {
      expect(GpsWatchdog.continuesSameTrip(pausedAt: null, now: now, autoDetect: true), isTrue);
    });
  });

  group('no signal or a faked position is not a parked car', () {
    bool waits(int minutes, {bool blind = true}) => TripInactivity.waitsForPosition(
          blind: blind,
          lastMotion: now.subtract(Duration(minutes: minutes)),
          now: now,
        );
    test('waits up to 30 minutes', () {
      expect(waits(6), isTrue);
      expect(waits(29), isTrue);
      expect(waits(30), isFalse);
    });
    test('a phone with good position closes as always', () => expect(waits(6, blind: false), isFalse));
  });

  group('late start', () {
    const fence = (39.30, -76.60);
    (double, double)? from(double meters, int? seconds) => TripStartPoint.choose(
          parking: null,
          fence: fence,
          lat: 39.30 + meters / 111320,
          lng: -76.60,
          sinceFenceExit: seconds == null ? null : Duration(seconds: seconds),
        );

    test('2.3 mi after leaving the fence joins the start', () => expect(from(3700, 140), fence));
    test('not when nobody knows when the phone left', () => expect(from(3700, null), isNull));
    test('not faster than a car can go', () => expect(from(7500, 30), isNull));
    test('not beyond 8 km', () => expect(from(8500, 340), isNull));
  });

  test('every language has the new texts', () {
    const keys = [
      'gps_off_body', 'gps_resumed_title', 'gps_resumed_body', 'gps_restarted_title', 'gps_restarted_body',
      'gps_off_idle_title', 'gps_off_idle_body', 'gps_mock_title', 'gps_mock_body', 'trip_gap_line', 'trip_gap_line_short',
    ];
    for (final k in keys) {
      final texts = {for (final lang in ['en', 'es', 'fr', 'zh', 'hi']) AppTexts.get(k, lang)};
      expect(texts.length, 5, reason: k);
      expect(texts.contains(k), isFalse, reason: k);
    }
    for (final lang in ['en', 'es', 'fr', 'zh', 'hi']) {
      expect(AppTexts.get('trip_gap_line', lang), allOf(contains('{min}'), contains('{dist}')));
    }
  });

  test('the report lists switches and refused wake-ups with their time', () {
    final out = DiagReport.build('''
2026-12-14T13:32:05.000 [ui:ab12] switch location off at=2026-12-14T13:32:01 seen_by=android
2026-12-14T13:40:00.000 [ui:ab12] wake denied by Android at=2026-12-14T13:39:00
2026-12-14T14:00:00.000 [ui:ab12] wake re-armed after=update at=x vehicle=ok fence=ok
2026-12-14T14:10:00.000 [ui:ab12] wake re-armed after=check at=x vehicle=ok fence=failed
2026-12-14T15:00:00.000 [ui:ab12] switch detection off by the driver
''', appVersion: '1', device: 'd');
    final part = out.substring(out.indexOf('=== LOCATION AND SWITCHES ==='));
    expect(part, contains('2026-12-14 13:32:05  switch location off'));
    expect(part, contains('wake denied by Android'));
    expect(part, contains('fence=failed'));
    expect(part, isNot(contains('fence=ok')));
    expect(part, contains('switch detection off by the driver'));
  });
}
