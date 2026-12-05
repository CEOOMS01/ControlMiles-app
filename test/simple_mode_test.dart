import 'package:controlmiles/logic/simple_mode.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('trips counted toward the monthly limit', () {
    test('start at the first of the month once the trial ended earlier', () {
      final since = SimpleMode.tripCountSince(
        accountCreatedAt: DateTime.utc(2026, 10, 1),
        now: DateTime.utc(2026, 12, 20, 15),
      );
      expect(since, DateTime.utc(2026, 12, 1));
    });

    test('start when the trial ended, if that was this month', () {
      final since = SimpleMode.tripCountSince(
        accountCreatedAt: DateTime.utc(2026, 12, 3, 10),
        now: DateTime.utc(2026, 12, 20),
      );
      expect(since, DateTime.utc(2026, 12, 18, 10));
    });

    test('unknown account age counts the whole month', () {
      expect(
        SimpleMode.tripCountSince(accountCreatedAt: null, now: DateTime.utc(2026, 12, 20)),
        DateTime.utc(2026, 12, 1),
      );
    });
  });

  group('history window', () {
    test('is 30 days back from midnight today', () {
      expect(SimpleMode.historyFloor(DateTime(2026, 12, 20, 18, 30)), DateTime(2026, 11, 20));
    });

    test('an older start moves up to the floor; a newer one stays', () {
      final floor = DateTime(2026, 11, 20);
      expect(SimpleMode.clampStart(DateTime(2026, 1, 1), floor), floor);
      expect(SimpleMode.clampStart(DateTime(2026, 12, 1), floor), DateTime(2026, 12, 1));
      expect(SimpleMode.clampStart(DateTime(2026, 1, 1), null), DateTime(2026, 1, 1));
    });
  });
}
