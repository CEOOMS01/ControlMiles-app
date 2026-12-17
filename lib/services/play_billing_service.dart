// Olympus Mont Systems LLC - ControlMiles
// lib/services/play_billing_service.dart
//
// Google Play Billing for the app's personal plans (user decision
// 2026-09-29: the app stops charging through Stripe and uses Android's
// native billing; fleet plans stay on Stripe on controlmiles.com).
//
// Flow: the app buys through Google Play with applicationUserName = the
// Supabase user id; every purchase (or restore) goes to the
// verify-play-purchase edge function, which reads the real state from the
// Google Play Developer API and only then turns Basic/Premium on
// (profiles.base_entitled / premium_entitled). Only after the server
// accepted it is the purchase completed (acknowledged) here. Renewals and
// cancellations reach the server directly (play-rtdn), not through the app.
//
// The purchase stream is listened to from app start (main.dart), so a
// purchase that finishes while the app was closed is still processed.
//
// iPhone (2026-12-05): the same class buys through the App Store (StoreKit 2,
// same product ids, one subscription group). The user id goes as the
// appAccountToken, the transaction id goes to verify-app-store-purchase, which
// asks Apple's App Store Server API for the real state. Renewals and
// cancellations reach the server through app-store-notifications. Switching
// monthly <-> yearly is Apple's own upgrade/downgrade inside the group.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:in_app_purchase/in_app_purchase.dart';
import 'package:in_app_purchase_android/billing_client_wrappers.dart'
    show ReplacementMode, SubscriptionOfferDetailsWrapper;
import 'package:in_app_purchase_android/in_app_purchase_android.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'diag_log.dart';

// 2026-11-20: purchases happen out of sight (Google's sheet, then a server check), so before the
// store launch each step leaves one line in the diagnostic log (Settings sends it): product ids,
// statuses and error codes only. Never the purchase token, the user id or an e-mail.

enum PlayBillingEvent { verified, pending, canceled, failed, notConfigured }

class PlayBillingService {
  PlayBillingService._();
  static final instance = PlayBillingService._();

  // Play Console subscription product IDs (must match _shared/google_play.ts).
  // Two plans since 2026-12-15: Basic ($6.99, monthly only) and Premium ($9.99/month or a
  // yearly price). Premium's monthly and yearly prices are two base plans of the same
  // subscription, or two subscriptions -- either works, the screen tells them apart by
  // billing period.
  static const basicProductId = 'controlmiles_basic_monthly';
  static const premiumProductId = 'controlmiles_premium_monthly';
  static const premiumAnnualProductId = 'controlmiles_premium_annual';
  static const productIds = {basicProductId, premiumProductId, premiumAnnualProductId};

  final InAppPurchase _iap = InAppPurchase.instance;

  static bool get _isIOS => defaultTargetPlatform == TargetPlatform.iOS;
  StreamSubscription<List<PurchaseDetails>>? _subscription;
  Future<void> Function()? _onVerified;

  /// Last outcome, for the subscription screen's spinner/snackbars.
  final ValueNotifier<PlayBillingEvent?> events = ValueNotifier(null);

  /// The subscription this device currently owns, needed to upgrade
  /// Basic -> Premium as a replacement instead of a second subscription.
  GooglePlayPurchaseDetails? _ownedSubscription;

  /// This Google account already pays for Basic (known after [refreshOwned]). During the
  /// free trial the profile says Premium, so only Play can tell.
  bool get ownsBasic => _ownedSubscription?.productID == basicProductId;

  void start({required Future<void> Function() onVerified}) {
    _onVerified = onVerified;
    _subscription ??= _iap.purchaseStream.listen(
      _onPurchases,
      onError: (Object e) {
        debugPrint('[PlayBilling] purchase stream error: $e');
        DiagLog.add('billing stream error', {'type': e.runtimeType.toString()});
      },
    );
    if (Supabase.instance.client.auth.currentUser != null) unawaited(refreshOwned());
  }

  Future<bool> isAvailable() => _iap.isAvailable();

  /// Loads the subscription this Google account already owns from Play.
  ///
  /// Audit fix (2026-10-03): _ownedSubscription used to be set only after a
  /// purchase in the same app session, so after a restart a Basic subscriber
  /// tapping Premium bought a SECOND subscription (charged twice) instead of
  /// upgrading. Also verifies any owned purchase the server never confirmed
  /// (e.g. the app was killed mid-verification), before Google refunds it.
  Future<void> refreshOwned() async {
    // iPhone: Apple's server notifications keep the plan current, and a purchase
    // the app never finished comes back on the purchase stream at start.
    if (_isIOS) return;
    try {
      if (!await _iap.isAvailable()) return;
      final addition = _iap.getPlatformAddition<InAppPurchaseAndroidPlatformAddition>();
      final response = await addition.queryPastPurchases(
        applicationUserName: Supabase.instance.client.auth.currentUser?.id,
      );
      GooglePlayPurchaseDetails? owned;
      for (final purchase in response.pastPurchases) {
        if (!productIds.contains(purchase.productID)) continue;
        if (purchase.status != PurchaseStatus.purchased && purchase.status != PurchaseStatus.restored) continue;
        owned = purchase;
        // Every time, not only for an unconfirmed purchase: a renewal whose Google
        // notification never arrived would otherwise read as a lapsed plan.
        await _verifyAndComplete(purchase, quiet: purchase.billingClientPurchase.isAcknowledged);
      }
      _ownedSubscription = owned;
    } catch (e) {
      debugPrint('[PlayBilling] loading owned purchases failed: $e');
      DiagLog.add('billing owned failed', {'type': e.runtimeType.toString()});
    }
  }

  /// One ProductDetails per product. Play returns one entry per base plan and
  /// per offer the user is eligible for, in no guaranteed order; the 15-day
  /// free-trial offer (`free-trial-15d`, new subscribers only) wins over the
  /// bare base plan so buying it starts the trial.
  Future<Map<String, ProductDetails>> loadProducts() async {
    final response = await _iap.queryProductDetails(productIds);
    final byId = <String, ProductDetails>{};
    for (final p in response.productDetails) {
      final current = byId[p.id];
      if (current == null || (_offerId(p) != null && _offerId(current) == null)) {
        byId[p.id] = p;
      }
    }
    return byId;
  }

  /// Basic's monthly price and Premium's two, monthly and yearly, found by billing period
  /// (P1M, P1Y) so it does not matter whether they are two base plans of one subscription
  /// or two subscriptions. For each, the free-trial offer wins over the bare base plan
  /// (same rule as [loadProducts]). Any of them can be null (not set up in Play Console, or
  /// not offered to this account).
  Future<({ProductDetails? basic, ProductDetails? monthly, ProductDetails? annual})> loadPlanOptions() async {
    final response = await _iap.queryProductDetails(productIds);
    ProductDetails? basic;
    ProductDetails? monthly;
    ProductDetails? annual;
    for (final p in response.productDetails) {
      final period = billingPeriod(p);
      if (_isIOS) {
        // The App Store has no base plans or offers: one product per price.
        if (p.id == basicProductId) basic = p;
        if (p.id == premiumProductId) monthly = p;
        if (p.id == premiumAnnualProductId) annual = p;
        continue;
      }
      if (p.id == basicProductId) {
        if (period == 'P1M' && (basic == null || (_offerId(p) != null && _offerId(basic) == null))) basic = p;
      } else if (period == 'P1M') {
        if (monthly == null || (_offerId(p) != null && _offerId(monthly) == null)) monthly = p;
      } else if (period == 'P1Y') {
        if (annual == null || (_offerId(p) != null && _offerId(annual) == null)) annual = p;
      }
    }
    // A missing price here means the Play Console product is not set up or not offered to this account.
    DiagLog.add('billing prices', {
      'basic': basic != null,
      'monthly': monthly != null,
      'annual': annual != null,
      'notFound': response.notFoundIDs.length,
      'error': response.error?.code,
    });
    return (basic: basic, monthly: monthly, annual: annual);
  }

  /// ISO 8601 period of the recurring price: "P1M" monthly, "P1Y" yearly.
  /// On the App Store the product id says it (one product per price).
  static String? billingPeriod(ProductDetails product) {
    if (product is GooglePlayProductDetails) return _offer(product)?.pricingPhases.last.billingPeriod;
    return switch (product.id) {
      basicProductId || premiumProductId => 'P1M',
      premiumAnnualProductId => 'P1Y',
      _ => null,
    };
  }

  /// The recurring price in micros: Play's last pricing phase, or the App Store
  /// product's own price.
  static int? _recurringMicros(ProductDetails product) {
    if (product is GooglePlayProductDetails) return _offer(product)?.pricingPhases.last.priceAmountMicros;
    return product.rawPrice > 0 ? (product.rawPrice * 1000000).round() : null;
  }

  /// How much cheaper the yearly price is than twelve months, in whole percent, or null
  /// when either price is unknown.
  static int? savingsPercent(ProductDetails? monthly, ProductDetails? annual) {
    final m = monthly == null ? null : _recurringMicros(monthly);
    final a = annual == null ? null : _recurringMicros(annual);
    if (m == null || a == null || m <= 0) return null;
    final pct = ((1 - a / (m * 12)) * 100).round();
    return pct > 0 ? pct : null;
  }

  /// The monthly price after any trial. ProductDetails.price is the offer's
  /// FIRST phase, which for the free-trial offer is "Free".
  String recurringPrice(ProductDetails product) {
    final offer = _offer(product);
    return offer?.pricingPhases.last.formattedPrice ?? product.price;
  }

  static SubscriptionOfferDetailsWrapper? _offer(ProductDetails product) {
    if (product is! GooglePlayProductDetails) return null;
    final index = product.subscriptionIndex;
    final offers = product.productDetails.subscriptionOfferDetails;
    if (index == null || offers == null || index >= offers.length) return null;
    return offers[index];
  }

  static String? _offerId(ProductDetails product) => _offer(product)?.offerId;

  Future<void> buy(ProductDetails product, {bool changePeriod = false}) async {
    final userId = Supabase.instance.client.auth.currentUser?.id;
    if (userId == null) throw Exception('Not signed in');

    if (_isIOS) {
      // The user id becomes the purchase's appAccountToken (it is a UUID), so the
      // server can tell whose purchase it is. Apple handles monthly <-> yearly.
      DiagLog.add('billing buy', {'product': product.id, 'store': 'app_store'});
      await _iap.buyNonConsumable(
        purchaseParam: PurchaseParam(productDetails: product, applicationUserName: userId),
      );
      return;
    }

    final owned = _ownedSubscription;
    DiagLog.add('billing buy', {'product': product.id, 'change': owned != null, 'period': changePeriod});
    final PurchaseParam param = (owned != null && (owned.productID != product.id || changePeriod))
        ? GooglePlayPurchaseParam(
            productDetails: product,
            applicationUserName: userId,
            changeSubscriptionParam: ChangeSubscriptionParam(
              oldPurchaseDetails: owned,
              replacementMode: replacementMode(
                from: owned.productID,
                to: product.id,
                yearly: billingPeriod(product) == 'P1Y',
              ),
            ),
          )
        : PurchaseParam(productDetails: product, applicationUserName: userId);
    await _iap.buyNonConsumable(purchaseParam: param);
  }

  /// How Google charges a change of plan:
  ///  * Basic -> Premium monthly: pay the prorated difference now, keep the renewal date.
  ///  * Basic -> Premium yearly: pay the year now; the rest of the Basic month is credited.
  ///  * Premium -> Basic, or monthly <-> yearly inside Premium: at the next renewal, so
  ///    nobody pays twice or loses days of Premium already paid.
  @visibleForTesting
  static ReplacementMode replacementMode({required String from, required String to, required bool yearly}) {
    if (from != basicProductId || to == basicProductId) return ReplacementMode.deferred;
    return yearly ? ReplacementMode.chargeFullPrice : ReplacementMode.chargeProratedPrice;
  }

  Future<void> restore() async {
    final userId = Supabase.instance.client.auth.currentUser?.id;
    await _iap.restorePurchases(applicationUserName: userId);
  }

  Future<void> _onPurchases(List<PurchaseDetails> purchases) async {
    for (final purchase in purchases) {
      DiagLog.add('billing purchase', {'product': purchase.productID, 'status': purchase.status.name});
      switch (purchase.status) {
        case PurchaseStatus.pending:
          events.value = PlayBillingEvent.pending;
          break;
        case PurchaseStatus.canceled:
          events.value = PlayBillingEvent.canceled;
          break;
        case PurchaseStatus.error:
          debugPrint('[PlayBilling] purchase error: ${purchase.error}');
          DiagLog.add('billing purchase error', {'code': purchase.error?.code, 'source': purchase.error?.source});
          events.value = PlayBillingEvent.failed;
          break;
        case PurchaseStatus.purchased:
        case PurchaseStatus.restored:
          await _verifyAndComplete(purchase);
          break;
      }
    }
  }

  /// [quiet]: a background check of a purchase already on record, nothing to announce.
  Future<void> _verifyAndComplete(PurchaseDetails purchase, {bool quiet = false}) async {
    if (!productIds.contains(purchase.productID)) return;
    try {
      if (_isIOS && (purchase.purchaseID ?? '').isEmpty) throw Exception('App Store purchase without a transaction id');
      final response = _isIOS
          ? await Supabase.instance.client.functions.invoke(
              'verify-app-store-purchase',
              body: {
                'productId': purchase.productID,
                // The App Store transaction id; the server asks Apple about it.
                'transactionId': purchase.purchaseID,
              },
            )
          : await Supabase.instance.client.functions.invoke(
              'verify-play-purchase',
              body: {
                'productId': purchase.productID,
                // On Android this is the Play purchase token.
                'purchaseToken': purchase.verificationData.serverVerificationData,
              },
            );
      final data = response.data;
      DiagLog.add('billing server answered', {'product': purchase.productID, 'http': response.status, 'quiet': quiet});
      if (data is Map && data['configured'] == false) {
        DiagLog.add('billing server not configured');
        events.value = PlayBillingEvent.notConfigured;
        return;
      }
      if (purchase is GooglePlayPurchaseDetails) _ownedSubscription = purchase;
      // Acknowledge only once the server has it on record (the server
      // acknowledges too); Google refunds unacknowledged purchases.
      if (purchase.pendingCompletePurchase) await _iap.completePurchase(purchase);
      await _onVerified?.call();
      if (!quiet) events.value = PlayBillingEvent.verified;
    } catch (e) {
      debugPrint('[PlayBilling] verification failed: $e');
      DiagLog.add('billing verify failed', {'product': purchase.productID, 'type': e.runtimeType.toString(), 'quiet': quiet});
      if (!quiet) events.value = PlayBillingEvent.failed;
    }
  }
}
