// The whole dashboard opens without a connection or a signed-in user: bottom bar with
// Home, Trips, Reports and Menu, the greeting, Start, and the app picker.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:controlmiles/logic/app_state.dart';
import 'package:controlmiles/onboarding/product_tour.dart';
import 'package:controlmiles/screens/app_menu_screen.dart';
import 'package:controlmiles/screens/dashboard_screen.dart';
import 'package:controlmiles/tracking/gps_watchdog.dart';
import 'package:controlmiles/tracking/tracking_controller.dart';
import 'package:controlmiles/widgets/dashboard_home.dart';
import 'package:controlmiles/widgets/gig_app_selector.dart';

void main() {
  late AppState appState;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({'cm_product_tour_seen_anon': TourIds.all});
    await Supabase.initialize(
      url: 'https://example.supabase.co',
      publishableKey: 'test-key',
      authOptions: const FlutterAuthClientOptions(localStorage: EmptyLocalStorage(), detectSessionInUri: false),
    );
    appState = AppState();
  });

  testWidgets('opens, picks an app and opens the menu', (tester) async {
    tester.view.physicalSize = const Size(480, 1040);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(ChangeNotifierProvider<AppState>.value(
      value: appState,
      child: const MaterialApp(home: DashboardScreen()),
    ));
    for (var i = 0; i < 20 && find.byType(DashboardHome).evaluate().isEmpty; i++) {
      await tester.pump(const Duration(seconds: 1));
    }
    expect(find.byType(DashboardHome), findsOneWidget);
    expect(find.byType(DashboardHeader), findsOneWidget);
    // No Home in the bar since 2026-12-17: it only led to this screen.
    expect(find.text('Home'), findsNothing);
    for (final l in ['Trips', 'Reports', 'Menu', 'Start trip', 'Choose app']) {
      expect(find.text(l), findsWidgets, reason: l);
    }

    // Start with nothing picked opens the picker; the choice shows next to Start.
    await tester.tap(find.text('Start trip'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byType(GigAppSelector), findsOneWidget);
    await tester.tap(find.text('Ube'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byType(GigAppSelector), findsNothing);
    expect(find.text('Ube'), findsOneWidget);

    // Changing how they work: what was picked before does not stay on the button
    // (2026-12-15: it went on saying General in Gig apps mode).
    for (final (mode, label) in [('general', 'General'), ('gig', 'Gig apps'), ('general', 'General')]) {
      await tester.runAsync(() => appState.setWorkMode(mode));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(tester.widget<DashboardHome>(find.byType(DashboardHome)).selectedApp, mode == 'general' ? 'custom' : null);
      expect(find.text(label), findsOneWidget);
      expect(find.text('Ube'), findsNothing);
    }
    // A General trip was just recorded, then Gig apps: not General any more.
    TrackingController.currentState = TrackingState.running;
    TrackingController.currentGigApp = 'custom';
    await tester.pump(const Duration(seconds: 1));
    TrackingController.currentState = TrackingState.idle;
    TrackingController.currentGigApp = null;
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('General'), findsOneWidget);
    await tester.runAsync(() => appState.setWorkMode('gig'));
    await tester.pump();
    expect(find.text('Gig apps'), findsOneWidget);
    expect(find.text('General'), findsNothing);
    // And one General trip by hand in Gig apps mode does not change the mode shown.
    TrackingController.currentState = TrackingState.running;
    TrackingController.currentGigApp = 'custom';
    await tester.pump(const Duration(seconds: 1));
    TrackingController.currentState = TrackingState.idle;
    TrackingController.currentGigApp = null;
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    expect(find.text('Gig apps'), findsOneWidget);

    await tester.tap(find.text('Menu'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.byType(AppMenuScreen), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox());
    GpsWatchdog.stopForTest();
    await tester.pump(const Duration(minutes: 5));
  });
}
