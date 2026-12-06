// iPhone readiness (2026-12-05): the texts an iPhone user reads and the App
// Store prices the subscription screen compares.
import 'package:controlmiles/i18n/app_texts.dart';
import 'package:controlmiles/i18n/en.dart';
import 'package:controlmiles/i18n/es.dart';
import 'package:controlmiles/i18n/fr.dart';
import 'package:controlmiles/i18n/hi.dart';
import 'package:controlmiles/i18n/zh.dart';
import 'package:controlmiles/services/play_billing_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:in_app_purchase/in_app_purchase.dart';

void main() {
  final languages = {'en': enTexts, 'es': esTexts, 'fr': frTexts, 'hi': hiTexts, 'zh': zhTexts};

  group('iPhone texts', () {
    test('every iPhone version exists in all five languages, for a real key', () {
      final iosKeys = enTexts.keys.where((k) => k.endsWith('__ios')).toSet();
      expect(iosKeys, isNotEmpty);
      for (final entry in languages.entries) {
        final keys = entry.value.keys.where((k) => k.endsWith('__ios')).toSet();
        expect(keys, iosKeys, reason: '${entry.key} has a different set of iPhone texts');
        for (final k in keys) {
          expect(entry.value.containsKey(k.substring(0, k.length - 5)), isTrue, reason: '$k has no base text');
        }
      }
    });

    test('no iPhone version names Google Play or Android', () {
      for (final entry in languages.entries) {
        for (final e in entry.value.entries.where((e) => e.key.endsWith('__ios'))) {
          expect(e.value.contains(RegExp('Google|Android')), isFalse, reason: '${entry.key} ${e.key}');
        }
      }
    });

    test('the lookup uses the iPhone version only on iPhone', () {
      final before = AppTexts.useIosTexts;
      addTearDown(() => AppTexts.useIosTexts = before);

      AppTexts.useIosTexts = false;
      expect(AppTexts.get('update_required_body', 'es'), contains('Google Play'));
      expect(AppTexts.getText('purchase_pending', AppLanguage.en), contains('Google Play'));

      AppTexts.useIosTexts = true;
      expect(AppTexts.get('update_required_body', 'es'), contains('App Store'));
      expect(AppTexts.getText('purchase_pending', AppLanguage.en), contains('App Store'));
      // A key with no iPhone version is the same on both.
      expect(AppTexts.get('privacy_policy', 'es'), esTexts['privacy_policy']);
    });
  });

  group('App Store prices', () {
    ProductDetails product(String id, double price) => ProductDetails(
          id: id,
          title: id,
          description: '',
          price: '\$$price',
          rawPrice: price,
          currencyCode: 'USD',
        );

    test('the product id tells monthly from yearly', () {
      expect(PlayBillingService.billingPeriod(product(PlayBillingService.premiumProductId, 9.99)), 'P1M');
      expect(PlayBillingService.billingPeriod(product(PlayBillingService.premiumAnnualProductId, 89.99)), 'P1Y');
      expect(PlayBillingService.billingPeriod(product('something_else', 1)), isNull);
    });

    test('yearly at 89.99 against 9.99 a month saves 25%', () {
      expect(
        PlayBillingService.savingsPercent(
          product(PlayBillingService.premiumProductId, 9.99),
          product(PlayBillingService.premiumAnnualProductId, 89.99),
        ),
        25,
      );
    });
  });
}
