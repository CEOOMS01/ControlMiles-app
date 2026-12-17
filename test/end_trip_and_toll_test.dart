// Found on the owner's phone with build 85 (2026-12-15): ending a trip rebuilt the home
// screen without the End button, and the "too short" notice and what comes after were lost.
// Also: the toll typed inside the trip card, and the short app names on the trip map.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:controlmiles/i18n/app_texts.dart';
import 'package:controlmiles/logic/app_state.dart';
import 'package:controlmiles/models/session_section.dart';
import 'package:controlmiles/onboarding/product_tour.dart';
import 'package:controlmiles/screens/app_menu_screen.dart';
import 'package:controlmiles/tracking/tracking_controller.dart';
import 'package:controlmiles/widgets/toll_inline.dart';
import 'package:controlmiles/widgets/tracking_action_button.dart';
import 'package:controlmiles/widgets/trip_route_image.dart';

SessionSection leg(String id, String app, int hour) => SessionSection.fromMap({
      'id': id,
      'session_id': 's',
      'user_id': 'u',
      'gig_app': app,
      'section_status': 'closed',
      'start_time': DateTime(2026, 12, 15, hour).toUtc().toIso8601String(),
      'end_time': DateTime(2026, 12, 15, hour, 30).toUtc().toIso8601String(),
      'total_miles': 5,
      'total_duration_seconds': 1800,
    });

void main() {
  late AppState s;
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({'cm_product_tour_seen_anon': TourIds.all});
    await Supabase.initialize(
      url: 'https://example.supabase.co',
      publishableKey: 'test-key',
      authOptions: const FlutterAuthClientOptions(localStorage: EmptyLocalStorage(), detectSessionInUri: false),
    );
    s = AppState();
  });

  Widget app(Widget body) => ChangeNotifierProvider<AppState>.value(
        value: s,
        child: MaterialApp(home: Scaffold(body: body)),
      );

  testWidgets('the too-short notice shows even when the End button is gone by then', (tester) async {
    final closing = Completer<bool>();
    TrackingActionButton.stopForTest = () => closing.future;
    TrackingController.activeSessionId = 's';
    TrackingController.currentState = TrackingState.running;
    addTearDown(() {
      TrackingActionButton.stopForTest = null;
      TrackingController.activeSessionId = null;
      TrackingController.currentState = TrackingState.idle;
      TrackingController.lastStopDiscarded = false;
    });
    var ended = 0;
    await tester.pumpWidget(app(
      TrackingActionButton(selectedGigApp: 'custom', buttonsOnly: true, onTripEnded: () => ended++),
    ));
    await tester.tap(find.text(s.tr('dash_end')));
    await tester.pump();
    // While it closes there is nothing to press twice.
    expect(find.text(s.tr('dash_end')), findsNothing);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);

    await tester.pumpWidget(app(const SizedBox()));
    TrackingController.currentState = TrackingState.idle;
    TrackingController.lastStopDiscarded = true;
    closing.complete(true);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text(s.tr('trip_discarded_no_miles')), findsOneWidget);
    expect(ended, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the clock and battery are light on the dark header of the menu', (tester) async {
    await tester.pumpWidget(ChangeNotifierProvider<AppState>.value(
      value: s,
      child: const MaterialApp(home: AppMenuScreen()),
    ));
    await tester.pump(const Duration(milliseconds: 600));
    expect(SystemChrome.latestStyle?.statusBarIconBrightness, Brightness.light);
  });

  testWidgets('a toll goes to the leg the driver picks', (tester) async {
    (String, double, bool)? saved;
    var done = 0;
    await tester.pumpWidget(app(SingleChildScrollView(
      child: TollInline(
        sections: [leg('a', 'roadie', 9), leg('b', 'doordash', 10)],
        onDone: () => done++,
        save: (section, amount, reimbursed) async => saved = (section.id, amount, reimbursed),
      ),
    )));
    await tester.pump();
    await tester.tap(find.text(s.tr('save')));
    await tester.pump();
    expect(saved, isNull);
    expect(find.text(s.tr('toll_amount_error')), findsOneWidget);

    await tester.tap(find.text('Roadi · 9:00 AM'));
    await tester.enterText(find.byType(TextField), '4,50');
    await tester.tap(find.text(s.tr('save')));
    await tester.pump();
    expect(saved, ('a', 4.5, false));
    expect(done, 1);
  });

  for (final lang in AppLanguage.values) {
    testWidgets('the toll in the card fits 328 px at text 1.5x in ${lang.code}', (tester) async {
      tester.view.physicalSize = const Size(328, 900);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 1.5;
      addTearDown(() {
        tester.view.reset();
        tester.platformDispatcher.clearTextScaleFactorTestValue();
      });
      final state = AppState();
      await state.setLanguage(lang);
      await tester.pumpWidget(ChangeNotifierProvider<AppState>.value(
        value: state,
        child: MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: TollInline(sections: [leg('a', 'roadie', 9), leg('b', 'doordash', 10)], onDone: () {}),
            ),
          ),
        ),
      ));
      await tester.pump();
      expect(tester.takeException(), isNull);
    });
  }

  test('the trip map carries the short names', () {
    const svg = '<g><text x="26">Roadie</text></g><g><text x="26">Uber Eats</text></g><g><text x="26">General</text></g>';
    expect(ShortNamesMapLoader.shorten(svg),
        '<g><text x="26">Roadi</text></g><g><text x="26">Ube Ea</text></g><g><text x="26">General</text></g>');
  });
}
