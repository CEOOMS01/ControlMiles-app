// The home screen with the ring per app (2026-12-15): the figures come from the same
// trips and rates as My Trips, the ring is laid out correctly, and everything fits on
// small phones, at large text and in the five languages.

import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:controlmiles/i18n/app_texts.dart';
import 'package:controlmiles/logic/app_state.dart';
import 'package:controlmiles/models/gig_app.dart';
import 'package:controlmiles/services/dashboard_summary.dart';
import 'package:controlmiles/theme/screen_fit.dart';
import 'package:controlmiles/theme/greeting_style.dart';
import 'package:controlmiles/widgets/dashboard_bottom_bar.dart';
import 'package:controlmiles/widgets/dashboard_home.dart';
import 'package:controlmiles/widgets/miles_ring.dart';
import 'package:controlmiles/widgets/tracking_action_button.dart';

/// A closed trip, one leg per (app, miles, purpose).
Map<String, dynamic> trip(String id, DateTime start, List<(String, double, String?)> legs, {bool closed = true}) => {
      'id': id,
      'user_id': 'u',
      'start_time': start.toUtc().toIso8601String(),
      'end_time': start.add(const Duration(minutes: 30)).toUtc().toIso8601String(),
      'total_miles': legs.fold<double>(0, (a, l) => a + l.$2),
      'total_duration_seconds': 1800,
      'is_closed': closed,
      'map_token': 'tok',
      'session_sections': [
        for (var i = 0; i < legs.length; i++)
          {
            'id': '$id-$i',
            'session_id': id,
            'user_id': 'u',
            'gig_app': legs[i].$1,
            'section_status': i == legs.length - 1 ? 'closed' : 'switched',
            'start_time': start.add(Duration(minutes: i)).toUtc().toIso8601String(),
            'end_time': start.add(Duration(minutes: i + 1)).toUtc().toIso8601String(),
            'total_miles': legs[i].$2,
            'total_duration_seconds': 60,
            'irs_purpose': legs[i].$3,
          },
      ],
    };

/// Android draws Roboto; the test font's square glyphs would report overflows no phone shows.
Future<void> _loadRoboto() async {
  final dir = Directory('${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts');
  final loader = FontLoader('Roboto');
  for (final f in dir.listSync().whereType<File>()) {
    if (RegExp(r'roboto-[a-z]+\.ttf$').hasMatch(f.path)) {
      loader.addFont(Future.value(ByteData.sublistView(f.readAsBytesSync())));
    }
  }
  await loader.load();
}

void main() {
  late AppState appState;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await _loadRoboto();
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
      url: 'https://example.supabase.co',
      publishableKey: 'test-key',
      authOptions: const FlutterAuthClientOptions(localStorage: EmptyLocalStorage(), detectSessionInUri: false),
    );
    for (final l in AppLanguage.values) {
      await initializeDateFormatting(l.code);
    }
    appState = AppState();
  });

  group('figures', () {
    final now = DateTime(2026, 12, 15, 14);
    final rows = [
      trip('a', DateTime(2026, 12, 15, 8), [('doordash', 10, 'business'), ('uber', 5, 'business')]),
      trip('b', DateTime(2026, 12, 15, 11), [('doordash', 4, 'business')]),
      trip('c', DateTime(2026, 12, 14, 9), [('custom', 20, 'personal')]),
      trip('d', DateTime(2026, 12, 9, 0, 5), [('uber', 7, 'business')]), // first minutes of the 7 days
      trip('e', DateTime(2026, 12, 8, 23, 50), [('uber', 100, 'business')]), // the day before
      trip('open', DateTime(2026, 12, 15, 13), [('uber', 9, 'business')], closed: false),
    ];

    test('today, per app, without the trip still being recorded', () {
      final s = DashboardSummary.fromRows(rows, period: 'week', now: now);
      expect({for (final a in s.todayByApp) a.appId: a.miles}, {'doordash': 14.0, 'uber': 5.0});
      expect(s.todayByApp.first.appId, 'doordash');
      expect(s.today.miles, 19);
      expect(s.today.trips, 3); // as My Trips counts them: one per app leg
      expect(s.today.deduction, closeTo(19 * 0.76, 1e-9));
      expect(s.hasTrips, isTrue);
    });

    test('the header: this week from Monday, or this month', () {
      // 2026-12-15 is a Tuesday: Monday and Tuesday only.
      expect(DashboardSummary.fromRows(rows, period: 'week', now: now).periodMiles, 39);
      expect(DashboardSummary.fromRows(rows, period: 'month', now: now).periodMiles, 146);
    });

    test('personal miles add no deduction', () {
      final s = DashboardSummary.fromRows([
        trip('p', DateTime(2026, 12, 15, 8), [('custom', 20, 'personal')]),
        trip('q', DateTime(2026, 12, 15, 9), [('uber', 10, 'business')]),
      ], period: 'week', now: now);
      expect(s.today.miles, 30);
      expect(s.today.deduction, closeTo(7.6, 1e-9));
    });

    test('no trips', () {
      final s = DashboardSummary.fromRows(const [], period: 'week', now: now);
      expect(s.hasTrips, isFalse);
      expect(s.today.miles, 0);
      expect(s.todayByApp, isEmpty);
    });
  });

  test('legs of the same app add up in the order they appeared', () {
    final m = milesPerApp(const [AppMiles('uber', 1), AppMiles('lyft', 2), AppMiles('uber', 3)]);
    expect([for (final a in m) (a.appId, a.miles)], [('uber', 4.0), ('lyft', 2.0)]);
  });

  test('ring arcs fill the circle and a tiny leg stays visible', () {
    final arcs = ringArcs([100, 50, 0.05], minSweep: 0.2);
    expect(arcs.fold<double>(0, (a, s) => a + s.$2), closeTo(2 * math.pi, 1e-9));
    expect(arcs[2].$2, 0.2);
    expect(arcs[0].$2 / arcs[1].$2, closeTo(2, 1e-9));
    expect(arcs[1].$1, closeTo(arcs[0].$2, 1e-9));
    expect(ringArcs([0, 0]), isEmpty);
  });

  test('only the reports carry the whole app names', () {
    final shorts = <String>{};
    for (final a in GigAppCatalog.all.where((a) => a.id != 'custom')) {
      expect(a.shortName, isNot(a.name), reason: a.id);
      expect(shorts.add(a.shortName), isTrue, reason: '${a.id} repeats a short name');
    }
    expect(GigAppCatalog.byId('doordash').shortName, 'Doord');
    expect(GigAppCatalog.byId('a_new_platform').shortName, 'a_new');
  });

  test('clock', () {
    expect(tripClockFace(const Duration(minutes: 24, seconds: 8)), '24:08');
    expect(tripClockFace(const Duration(hours: 1, minutes: 4, seconds: 8)), '1:04:08');
  });

  DashboardHome home({DashboardSummary? summary, LiveTrip? live, VoidCallback? onClock, Widget? controls, DetectionLine detection = DetectionLine.on}) =>
      DashboardHome(
        summary: summary,
        live: live,
        vehicleName: 'Mercedes-Benz Sprinter 2500 Cargo Van',
        onVehicle: () {},
        onDetection: () {},
        onChangeApp: () {},
        onDeduction: () {},
        onLiveRoute: () {},
        detection: detection,
        onClock: onClock,
        controls: controls,
      );

  Future<void> pump(WidgetTester tester, Widget child, {Size size = const Size(412, 915), double scale = 1, bool dark = false}) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(() {
      tester.view.reset();
      tester.platformDispatcher.clearTextScaleFactorTestValue();
    });
    await tester.pumpWidget(ChangeNotifierProvider<AppState>.value(
      value: appState,
      child: MaterialApp(
        theme: ThemeData(fontFamily: 'Roboto', brightness: dark ? Brightness.dark : Brightness.light),
        builder: (_, c) => ScreenFitScope(child: c!),
        home: Scaffold(
          appBar: const DashboardHeader(
              moment: GreetingMoment.morning, name: 'Maximiliano Alejandro', miles: 1214.6, period: 'month'),
          body: CustomScrollView(slivers: [SliverFillRemaining(hasScrollBody: false, child: child)]),
          bottomNavigationBar: DashboardBottomBar(
              items: [for (final l in ['Viajes', 'Reportes', 'Menú']) DashboardBarItem(icon: Icons.menu, label: l, onTap: () {})]),
        ),
      ),
    ));
    await tester.pump(const Duration(milliseconds: 400));
  }

  final today = DateTime.now();
  final at = DateTime(today.year, today.month, today.day, 0, 1);
  final busy = DashboardSummary.fromRows([
    trip('x', at, [
      ('doordash', 1018.6, 'business'),
      ('uber', 12.4, 'business'),
      ('instacart', 7.4, 'business'),
      ('lyft', 3, 'business'),
      ('roadie', 2, 'business'),
      ('custom', 1, 'business'),
    ]),
  ], period: 'week', now: today);
  const driving = LiveTrip(
    legs: [AppMiles('uber', 4.2), AppMiles('doordash', 108.4)],
    currentApp: 'doordash',
    miles: 112.6,
    elapsed: Duration(hours: 11, minutes: 24, seconds: 18),
    deduction: 85.58,
  );

  for (final lang in AppLanguage.values) {
    for (final scale in const [1.0, 1.5]) {
      testWidgets('fits 360 px in ${lang.code} at text ${scale}x', (tester) async {
        await appState.setLanguage(lang);
        addTearDown(() => appState.setLanguage(AppLanguage.en));
        for (final w in [
          home(summary: busy, controls: const TrackingActionButton(selectedGigApp: null, buttonsOnly: true)),
          home(summary: busy, live: driving, onClock: () {}),
          home(summary: DashboardSummary.fromRows(const [], period: 'week', now: today), detection: DetectionLine.off),
          home(summary: null),
        ]) {
          await pump(tester, w, size: const Size(360, 640), scale: scale, dark: lang == AppLanguage.es);
          expect(tester.takeException(), isNull);
        }
      });
    }
  }

  // The canvas the app draws on (theme/screen_fit.dart: never narrower than 480), less the
  // status bar and Android's buttons.
  for (final (phone, size) in const [
    ('small 360x640', Size(480, 775)),
    ('Galaxy S23+ 384x832', Size(480, 975)),
    ('stock 412x915', Size(480, 1000)),
  ]) {
    testWidgets('everything is on one screen, nothing to scroll: $phone', (tester) async {
      const buttons = TrackingActionButton(selectedGigApp: null, buttonsOnly: true);
      for (final (what, w) in [
        ('waiting', home(summary: busy, controls: buttons)),
        ('driving', home(summary: busy, live: driving, onClock: () {})),
        ('driving with buttons', home(summary: busy, live: driving, onClock: () {}, controls: buttons)),
      ]) {
        await pump(tester, w, size: size);
        final scroll = tester.state<ScrollableState>(find.byType(Scrollable).first);
        expect(scroll.position.maxScrollExtent, 0, reason: what);
        expect(tester.getSize(find.byType(MilesRing)).width, greaterThanOrEqualTo(150), reason: what);
        expect(tester.takeException(), isNull);
      }
    });
  }

  testWidgets('more apps than colors share one line', (tester) async {
    await pump(tester, home(summary: busy));
    expect(find.text('Doord'), findsOneWidget);
    expect(find.text('Roadi'), findsNothing);
    expect(find.text('Other apps'), findsOneWidget);
    expect(find.text('6'), findsWidgets); // trips
  });

  testWidgets('driving shows the whole trip, the app in use and the clock opens the buttons', (tester) async {
    var taps = 0;
    await pump(tester, home(summary: busy, live: driving, onClock: () => taps++));
    expect(find.text('112.6 mi'), findsOneWidget);
    expect(find.text('11:24:18'), findsOneWidget);
    // The miles are the big number, the time the small one (2026-12-16).
    expect(tester.getSize(find.text('112.6 mi')).height,
        greaterThan(tester.getSize(find.text('11:24:18')).height * 2));
    expect(find.text('Doord, now'), findsOneWidget);
    expect(find.text('\$85.58'), findsOneWidget);
    expect(find.text('Automatic log on'), findsNothing);
    await tester.tap(find.text('112.6 mi'));
    expect(taps, 1);
  });

  testWidgets('an app keeps its color from waiting to driving', (tester) async {
    List<Color> colors() => [for (final s in tester.widget<MilesRing>(find.byType(MilesRing)).segments) s.color];
    await pump(tester, home(summary: busy));
    final waiting = colors(); // doordash, uber, ...
    await pump(tester, home(summary: busy, live: driving));
    expect(colors(), [waiting[1], waiting[0]]); // uber, doordash
  });

  testWidgets('Start with no app picked asks for it', (tester) async {
    var asked = 0;
    await pump(tester, home(
      summary: busy,
      controls: TrackingActionButton(selectedGigApp: null, buttonsOnly: true, onNeedsApp: () => asked++),
    ));
    await tester.tap(find.text('Start trip'));
    await tester.pump();
    expect(asked, 1);
  });
}
