import 'package:controlmiles/i18n/app_texts.dart';
import 'package:controlmiles/tracking/first_trip.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late List<double> shown;
  Future<bool> close(List<double> saved, {String user = 'u1'}) => FirstTrip.congratulateWith(
        userId: user,
        savedTripMiles: () async => saved,
        show: (m) async {
          shown.add(m);
          return true;
        },
      );

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    shown = [];
  });

  test('the first trip is congratulated once, then never again', () async {
    expect(await close([7.6]), isTrue);
    expect(await close([7.6, 3.1]), isFalse);
    // The first trip was deleted and another one recorded: still only once.
    expect(await close([4.2]), isFalse);
    expect(shown, [7.6]);
  });

  test('a driver with earlier trips who updates or reinstalls is not', () async {
    expect(await close([12, 3]), isFalse);
    expect(shown, isEmpty);
  });

  test('another account on the same phone has its own first trip', () async {
    expect(await close([12, 3]), isFalse);
    expect(await close([2], user: 'u2'), isTrue);
  });

  test('a failed lookup shows nothing and leaves the chance for later', () async {
    await expectLater(
      FirstTrip.congratulateWith(
          userId: 'u1', savedTripMiles: () async => throw Exception('offline'), show: (_) async => true),
      throwsException,
    );
    expect(await close([5]), isTrue);
  });

  test('the text carries the miles in every language', () {
    for (final l in ['en', 'es', 'fr', 'zh', 'hi']) {
      expect(AppTexts.get('first_trip_body', l), contains('{miles}'), reason: l);
      expect(AppTexts.get('first_trip_title', l), startsWith('🎉'), reason: l);
    }
  });
}
