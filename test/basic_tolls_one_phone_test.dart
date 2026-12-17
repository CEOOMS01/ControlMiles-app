// Basic plan, tolls and one phone at a time (2026-12-15).
// Writes pictures of the new screens when PLAN_SHOT_DIR is set.

import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:in_app_purchase_android/billing_client_wrappers.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:controlmiles/errors/app_error.dart';
import 'package:controlmiles/i18n/app_texts.dart';
import 'package:controlmiles/logic/app_state.dart';
import 'package:controlmiles/models/session_section.dart';
import 'package:controlmiles/models/trip_toll.dart';
import 'package:controlmiles/screens/subscription_screen.dart';
import 'package:controlmiles/screens/tolls_screen.dart';
import 'package:controlmiles/services/active_device_service.dart';
import 'package:controlmiles/services/play_billing_service.dart';
import 'package:controlmiles/theme/screen_fit.dart';
import 'package:controlmiles/tracking/auto_trip_detection_service.dart';
import 'package:controlmiles/tracking/tracking_controller.dart';
import 'package:controlmiles/widgets/active_device_gate.dart';
import 'package:controlmiles/widgets/toll_sheet.dart';

Future<void> _loadRealFonts() async {
  final dir = '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts';
  final files = Directory(dir)
      .listSync()
      .whereType<File>()
      .where((f) => RegExp(r'roboto-[a-z]+\.ttf$').hasMatch(f.path) && !f.path.contains('italic'));
  final icons = FontLoader('MaterialIcons')
    ..addFont(Future.value(ByteData.sublistView(File('$dir/MaterialIcons-Regular.otf').readAsBytesSync())));
  await icons.load();
  for (final family in ['Inter', 'Roboto']) {
    final loader = FontLoader(family);
    for (final f in files) {
      loader.addFont(Future.value(ByteData.sublistView(f.readAsBytesSync())));
    }
    await loader.load();
  }
}

SessionSection _section(String id, String app, {String? purpose}) {
  final now = DateTime.now();
  return SessionSection(
    id: id,
    sessionId: 's-$id',
    userId: 'u',
    gigApp: app,
    status: 'closed',
    startTime: DateTime(now.year, now.month, 1, 9),
    endTime: DateTime(now.year, now.month, 1, 10),
    totalMiles: 12,
    irsPurpose: purpose,
  );
}

TripToll _toll(String id, String section, double amount, {bool back = false, String? place, String? photo}) {
  final now = DateTime.now();
  return TripToll(
    id: id,
    sessionId: 's-$section',
    sectionId: section,
    amount: amount,
    paidOn: DateTime(now.year, now.month, 1),
    reimbursed: back,
    place: place,
    receiptPath: photo,
  );
}

void main() {
  late AppState appState;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await _loadRealFonts();
    for (final l in ['en', 'es', 'fr', 'zh', 'hi']) {
      await initializeDateFormatting(l);
    }
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
      url: 'https://example.supabase.co',
      publishableKey: 'test-key',
      authOptions: const FlutterAuthClientOptions(localStorage: EmptyLocalStorage(), detectSessionInUri: false),
    );
    appState = AppState();
  });

  group('plans', () {
    test('automatic trips come with Basic or Premium; a half answer says nothing', () {
      entitled(bool? base, bool? premium) =>
          AutoTripDetectionService.entitledFrom({'base_entitled': base, 'premium_entitled': premium});
      expect(entitled(true, false), isTrue);
      expect(entitled(true, true), isTrue);
      expect(entitled(false, true), isTrue);
      expect(entitled(false, false), isFalse);
      expect(entitled(null, false), isNull);
      expect(entitled(null, null), isNull);
    });

    test('moving up is immediate, moving down waits for the renewal', () {
      const basic = PlayBillingService.basicProductId;
      const premium = 'controlmiles_premium_monthly';
      mode(String from, String to, {bool yearly = false}) =>
          PlayBillingService.replacementMode(from: from, to: to, yearly: yearly);
      expect(mode(basic, premium), ReplacementMode.chargeProratedPrice);
      expect(mode(basic, premium, yearly: true), ReplacementMode.chargeFullPrice);
      expect(mode(premium, basic), ReplacementMode.deferred);
      expect(mode(premium, premium, yearly: true), ReplacementMode.deferred);
    });
  });

  group('tolls', () {
    test('amounts as people type them', () {
      expect(TripToll.parseAmount('4.50'), 4.5);
      expect(TripToll.parseAmount(' 4,5 '), 4.5);
      expect(TripToll.parseAmount(r'$3'), 3);
      expect(TripToll.parseAmount('500'), 500);
      for (final bad in ['', '0', '-2', '500.01', '1,000.00', 'abc', '0.001']) {
        expect(TripToll.parseAmount(bad), isNull, reason: bad);
      }
    });

    test('only business and gig-app legs may have one', () {
      expect(TripToll.allowedOn(_section('a', 'roadie')), isTrue);
      expect(TripToll.allowedOn(_section('a', 'custom', purpose: 'business')), isTrue);
      expect(TripToll.allowedOn(_section('a', 'custom', purpose: 'client')), isTrue);
      expect(TripToll.allowedOn(_section('a', 'custom', purpose: 'personal')), isFalse);
      expect(TripToll.allowedOn(_section('a', 'custom', purpose: 'work')), isFalse);
      expect(TripToll.allowedOn(_section('a', 'custom')), isFalse);
    });

    test('reimbursed tolls and tolls of a trip now personal are not counted', () {
      final sections = {'g': _section('g', 'uber'), 'p': _section('p', 'custom', purpose: 'personal')};
      final t = TollTotals.of([
        for (var i = 0; i < 10; i++) _toll('$i', 'g', 0.1),
        _toll('back', 'g', 5, back: true),
        _toll('personal', 'p', 2),
        _toll('gone', 'missing', 1),
      ], sections);
      expect(t.paid, 9);
      expect(t.reimbursed, 5);
      expect(t.deductible, 1);
    });

    test('the server errors have their own words', () {
      expect(AppError.from(Exception('TOLLS_PREMIUM')), AppError.tollsPremium);
      expect(AppError.from(Exception('TOLL_TRIP_NOT_BUSINESS')), AppError.tollTripNotBusiness);
      expect(AppError.from(Exception('OTHER_DEVICE_ACTIVE')), AppError.otherDeviceActive);
    });
  });

  group('one phone at a time', () {
    test('a trip another phone is recording is left alone, a lost one is not', () {
      final now = DateTime(2026, 12, 15, 12);
      other(String? trip, {Duration ago = const Duration(minutes: 2)}) => TrackingController.isOtherPhonesTrip(
          tripDevice: trip, thisDevice: 'me', lastWrite: now.subtract(ago), now: now);
      expect(other('other'), isTrue);
      expect(other('me'), isFalse);
      expect(other(null), isFalse); // Started by an older version.
      expect(other('other', ago: const Duration(hours: 1)), isFalse);
    });

    test('a long trip is judged by its section, where the miles are saved', () {
      expect(
        TrackingController.lastWriteOf({
          'updated_at': '2026-12-15T10:00:00Z',
          'session_sections': [
            {'updated_at': '2026-12-15T10:40:00Z'},
            {'updated_at': '2026-12-15T11:58:00Z'},
          ],
        }),
        DateTime.utc(2026, 12, 15, 11, 58),
      );
      expect(TrackingController.lastWriteOf({}), isNull);
    });

    test('an answer without the field never blocks the phone', () {
      expect(ActiveDeviceService.parse({}).active, isTrue);
      final s = ActiveDeviceService.parse({'active': false, 'other_device': 'samsung SM-S926U', 'trip_elsewhere': true});
      expect(s.active, isFalse);
      expect(s.tripElsewhere, isTrue);
      expect(s.otherSeenAt, isNull);
    });

    test('the phone keeps its id', () async {
      final id = await ActiveDeviceService.deviceId();
      expect(id, hasLength(36));
      expect(await ActiveDeviceService.deviceId(), id);
      expect((await SharedPreferences.getInstance()).getString('controlmiles_device_id'), id);
    });

    testWidgets('the notice covers the app and goes away when this phone is the one in use', (tester) async {
      await tester.pumpWidget(ChangeNotifierProvider<AppState>.value(
        value: appState,
        child: MaterialApp(
          home: ActiveDeviceGate(checkOnStart: false, onSignOut: () async {}, child: const Text('the app')),
        ),
      ));
      expect(find.text('the app'), findsOneWidget);
      ActiveDeviceService.blocked.value =
          (active: false, otherDevice: 'samsung SM-S926U', otherSeenAt: null, tripElsewhere: true);
      await tester.pump();
      expect(find.text('the app'), findsNothing);
      expect(find.text('samsung SM-S926U'), findsOneWidget);
      expect(find.text(appState.tr('other_device_trip')), findsOneWidget);
      ActiveDeviceService.blocked.value = null;
      await tester.pump();
      expect(find.text('the app'), findsOneWidget);
    });
  });

  final preview = (
    tolls: [
      _toll('1', 'g', 4.1, place: 'Fort McHenry Tunnel', photo: 'u/1.jpg'),
      _toll('2', 'g', 8, back: true, place: 'Chesapeake Bay Bridge with a very long name that does not fit'),
      _toll('3', 'p', 2),
    ],
    sections: [_section('g', 'uber'), _section('p', 'custom', purpose: 'personal')],
  );
  final screens = <String, Widget>{
    'plans': const SubscriptionScreen(
        previewPrices: (basic: r'$6.99/mo', monthly: r'$9.99', annual: r'$89.99', savings: 25)),
    'tolls': TollsScreen(preview: preview),
    'tolls_empty': const TollsScreen(preview: (tolls: [], sections: [])),
    'toll_form': Scaffold(body: TollSheet(section: _section('g', 'uber'))),
    'other_phone': OtherDeviceScreen(
      status: (active: false, otherDevice: 'samsung SM-S926U', otherSeenAt: null, tripElsewhere: true),
      onSignOut: () async {},
    ),
  };
  for (final entry in screens.entries) {
    for (final (size, scale) in const [(Size(360, 640), 1.3), (Size(412, 915), 1.0)]) {
      testWidgets('${entry.key} fits ${size.width.toInt()} at text ${scale}x', (tester) async {
        final dir = Platform.environment['PLAN_SHOT_DIR'];
        final shoot = dir != null && scale == 1.0;
        tester.view.physicalSize = (shoot && entry.key == 'plans' ? const Size(412, 1500) : size) * 2;
        tester.view.devicePixelRatio = 2;
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(() {
          tester.view.reset();
          tester.platformDispatcher.clearTextScaleFactorTestValue();
        });
        for (final lang in AppLanguage.values) {
          await appState.setLanguage(lang);
          final key = GlobalKey();
          await tester.pumpWidget(
            ChangeNotifierProvider<AppState>.value(
              value: appState,
              child: MaterialApp(
                key: ValueKey(lang),
                debugShowCheckedModeBanner: false,
                theme: ThemeData(fontFamily: 'Inter'),
                builder: (context, c) => ScreenFitScope(child: RepaintBoundary(key: key, child: c!)),
                home: entry.value,
              ),
            ),
          );
          await tester.pump(const Duration(milliseconds: 600));
          expect(tester.takeException(), isNull, reason: '$lang');
          if (shoot && lang == AppLanguage.es) {
            await tester.runAsync(() async {
              final boundary = key.currentContext!.findRenderObject() as RenderRepaintBoundary;
              final image = await boundary.toImage(pixelRatio: 1.5);
              final data = await image.toByteData(format: ui.ImageByteFormat.png);
              File('$dir/${entry.key}.png').writeAsBytesSync(data!.buffer.asUint8List());
            });
          }
        }
      });
    }
  }
}
