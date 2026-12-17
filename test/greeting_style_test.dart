// Menu > Greeting color: every color can be read, the choice is kept, and the page fits.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:controlmiles/i18n/app_texts.dart';
import 'package:controlmiles/logic/app_state.dart';
import 'package:controlmiles/onboarding/product_tour.dart';
import 'package:controlmiles/screens/app_menu_screen.dart';
import 'package:controlmiles/screens/greeting_style_screen.dart';
import 'package:controlmiles/theme/greeting_style.dart';
import 'package:controlmiles/widgets/dashboard_home.dart';

double contrast(Color a, Color b) {
  final x = a.computeLuminance() + 0.05, y = b.computeLuminance() + 0.05;
  return x > y ? x / y : y / x;
}

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({'cm_product_tour_seen_anon': TourIds.all});
    await Supabase.initialize(
      url: 'https://example.supabase.co',
      publishableKey: 'test-key',
      authOptions: const FlutterAuthClientOptions(localStorage: EmptyLocalStorage(), detectSessionInUri: false),
    );
  });

  Widget app(AppState s, Widget home, {bool dark = false}) => ChangeNotifierProvider<AppState>.value(
        value: s,
        child: MaterialApp(theme: ThemeData(brightness: dark ? Brightness.dark : Brightness.light), home: home),
      );

  test('the parts of the day', () {
    GreetingMoment at(int h) => GreetingMoment.of(DateTime(2026, 12, 15, h));
    expect([4, 5, 11, 12, 18, 19, 23].map(at), [
      GreetingMoment.evening,
      GreetingMoment.morning,
      GreetingMoment.morning,
      GreetingMoment.afternoon,
      GreetingMoment.afternoon,
      GreetingMoment.evening,
      GreetingMoment.evening,
    ]);
  });

  test('every text can be read on every color, day and night', () {
    for (final s in GreetingStyle.values) {
      for (final m in GreetingMoment.values) {
        for (final dark in [false, true]) {
          final c = s.colors(m, dark: dark);
          for (final (what, color) in [('text', c.text), ('dim', c.dim), ('accent', c.accent)]) {
            expect(contrast(color, c.background), greaterThanOrEqualTo(4.5), reason: '${s.id} ${m.name} dark=$dark $what');
          }
        }
      }
    }
  });

  test('an unknown saved color falls back to the time of day', () {
    expect(GreetingStyle.fromId(null), GreetingStyle.byTime);
    expect(GreetingStyle.fromId('gone'), GreetingStyle.byTime);
    expect(GreetingStyle.fromId('pink'), GreetingStyle.pink);
  });

  testWidgets('from the menu: a tap paints the greeting and is saved', (tester) async {
    tester.view.physicalSize = const Size(480, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final s = AppState();
    await tester.pumpWidget(app(s, const AppMenuScreen()));
    await tester.pump(const Duration(milliseconds: 600));
    await tester.tap(find.text(s.tr('gs_title')));
    await tester.pumpAndSettle();
    expect(find.byType(GreetingStyleScreen), findsOneWidget);

    await tester.tap(find.text(s.tr('gs_pink')));
    await tester.pumpAndSettle();
    expect(s.greetingStyle, GreetingStyle.pink);
    expect((await SharedPreferences.getInstance()).getString('controlmiles_greeting_style'), 'pink');
    final bar = find.descendant(of: find.byType(DashboardHeader), matching: find.byType(AppBar));
    expect(tester.widget<AppBar>(bar).backgroundColor, const Color(0xFFFADDE6));

    // The preview can show another part of the day.
    await tester.tap(find.text(s.tr('gs_morning')));
    await tester.pumpAndSettle();
    expect(find.text(s.tr('greeting_morning')), findsOneWidget);
  });

  for (final lang in AppLanguage.values) {
    for (final scale in const [1.0, 1.5]) {
      testWidgets('fits 360 px in ${lang.code} at text ${scale}x', (tester) async {
        tester.view.physicalSize = const Size(360, 1400);
        tester.view.devicePixelRatio = 1;
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(() {
          tester.view.reset();
          tester.platformDispatcher.clearTextScaleFactorTestValue();
        });
        final s = AppState();
        await s.setLanguage(lang);
        for (final style in [GreetingStyle.line, GreetingStyle.neutral, GreetingStyle.byTime]) {
          await s.setGreetingStyle(style);
          await tester.pumpWidget(app(s, const GreetingStyleScreen(), dark: style == GreetingStyle.line));
          await tester.pump(const Duration(milliseconds: 400));
          expect(tester.takeException(), isNull, reason: style.id);
        }
      });
    }
  }
}
