import 'package:controlmiles/i18n/app_texts.dart';
import 'package:controlmiles/logic/app_state.dart';
import 'package:controlmiles/views/how_to_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  late AppState appState;
  final keys = [
    'howto_title',
    'howto_intro',
    for (final (title, ids) in howToSections) ...[
      title,
      for (final id in ids) ...['howto_q_$id', 'howto_a_$id'],
    ],
  ];

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    appState = AppState();
  });

  test('every text is written in every language, with every name filled in', () async {
    for (final lang in AppLanguage.values) {
      await appState.setLanguage(lang);
      for (final k in keys) {
        final text = howToText(appState, k);
        expect(text, isNot(k), reason: '${lang.code} $k');
        expect(text, isNot(contains('{')), reason: '${lang.code} $k');
        if (lang != AppLanguage.en) {
          expect(AppTexts.get(k, lang.code), isNot(AppTexts.get(k, 'en')), reason: '${lang.code} $k');
        }
      }
    }
    await appState.setLanguage(AppLanguage.en);
  });

  test('it never says taxes, and the deduction is never promised', () async {
    for (final lang in [AppLanguage.en, AppLanguage.es]) {
      await appState.setLanguage(lang);
      final all = keys.map((k) => howToText(appState, k)).join(' ').toLowerCase();
      expect(all, isNot(contains(lang == AppLanguage.es ? 'impuesto' : 'tax')));
    }
    expect(AppTexts.get('howto_a_deduction', 'es'), contains('no garantizamos'));
    await appState.setLanguage(AppLanguage.en);
  });

  for (final lang in AppLanguage.values) {
    testWidgets('opens every answer without overflowing, ${lang.code} at large text', (tester) async {
      await appState.setLanguage(lang);
      addTearDown(() => appState.setLanguage(AppLanguage.en));
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 1.5;
      addTearDown(() {
        tester.view.reset();
        tester.platformDispatcher.clearTextScaleFactorTestValue();
      });
      await tester.pumpWidget(ChangeNotifierProvider<AppState>.value(
        value: appState,
        child: const MaterialApp(home: HowToScreen()),
      ));
      for (final (_, ids) in howToSections) {
        for (final id in ids) {
          final q = find.text(howToText(appState, 'howto_q_$id'));
          await tester.scrollUntilVisible(q, 200);
          await tester.ensureVisible(q);
          await tester.pumpAndSettle();
          await tester.tap(q);
          await tester.pumpAndSettle();
          expect(find.text(howToText(appState, 'howto_a_$id')), findsOneWidget);
          expect(tester.takeException(), isNull);
        }
      }
    });
  }
}
