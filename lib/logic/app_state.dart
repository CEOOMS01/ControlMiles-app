// Olympus Mont Systems LLC - ControlMiles
// lib/logic/app_state.dart - PRODUCTION READY (LANGUAGE + DARK MODE + USER ID)

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../i18n/app_texts.dart';
import '../models/gig_app.dart';
import '../theme/greeting_style.dart';
import 'profile_merge.dart';
import 'simple_mode.dart';
import '../services/active_device_service.dart';
import '../services/diag_log.dart';
import '../services/notification_service.dart';
import '../services/supabase_bootstrap.dart';
import '../services/auth_service.dart';
import '../tracking/auto_trip_detection_service.dart';
import '../tracking/background_gps_service.dart';

class AppState extends ChangeNotifier {

  // ============================================================
  // ESTADO PRINCIPAL
  // ============================================================
  AppLanguage _currentLanguage = AppLanguage.en;
  bool _useMetricSystem = false;
  bool _isDarkMode = false;          // Light by default (user request, 2026-09-30)
  // BUG FIX (toggle de notificaciones inerte): antes esto solo vivía como
  // estado local de SettingsScreen — nada fuera de esa pantalla podía
  // leerlo, incluyendo el propio NotificationService. Ahora sigue el mismo
  // patrón que isDarkMode/useMetricSystem: única fuente de verdad acá,
  // persistida bajo la misma clave que ya usaba SettingsScreen (sin
  // migración necesaria).
  bool _notificationsEnabled = true;
  // Premium Gig feature (explicit user requirement): automatic trip
  // detection. Device-level like notificationsEnabled/darkMode -- the
  // background listening service either runs on THIS device or doesn't,
  // it's not account state. Actually gating whether it can be turned on
  // at all is premiumEntitled (server-verified, see profiles.premium_entitled)
  // -- this flag only tracks whether the user has chosen to turn it on.
  bool _autoDetectEnabled = false;
  List<String> _selectedGigAppIds = [];
  // Order of the carousel cards, set by drag & drop (2026-10-29, Basic and
  // Premium). Device-level like the other carousel prefs. Ids missing here
  // (new catalog entries) are appended in catalog order.
  List<String> _gigAppOrder = [];
  // How a Basic driver (or one on the free trial) works (2026-11-04): 'gig' (only the apps they
  // picked show in the carousel), 'general' (only General shows), 'all' (they
  // chose to see everything) or null (never asked yet). Premium ignores it.
  String? _workMode;
  bool _isInitialized = false;
  String? _currentSessionId;

  // ============================================================
  // IDENTIDAD DEL USUARIO
  // ============================================================
  String? _userDisplayId;
  // BUG FIX (pedido explícito, saludo en Dashboard): mismo patrón que
  // _userDisplayId -- se trae en el mismo query de fetchUserProfile() y se
  // limpia en los mismos puntos (clearAll/signOutAndClear) para no
  // reabrir el bug de caché cruzado entre cuentas que ya se arregló acá.
  String? _firstName;

  // ============================================================
  // FLEET MODULE -- Gig / Fleet account type
  // ============================================================
  // profiles.account_type ya existe en DB (default 'gig', trigger
  // tr_enforce_fleet_org exige organization_members activo para
  // fleet_admin/fleet_driver) desde antes de que ningún código Dart lo
  // leyera. Mismo patrón de caché que userDisplayId/firstName arriba.
  String _accountType = 'gig';
  String? _defaultOrgId;
  // Gates paid Gig features (starting with automatic trip detection).
  // Kept in sync server-side from Google Play subscriptions
  // (verify-play-purchase / play-rtdn -> recompute_personal_entitlements),
  // never toggled by the app itself.
  bool _premiumEntitled = false;
  // Basic or better (see hasPlan): the server sets it for Basic, Premium and the trial.
  bool _baseEntitled = false;
  // Real subscription-tier enforcement (explicit user requirement,
  // 2026-09-04): the 30-day free-trial clock starts here. Same column the
  // server-side trigger (fn_enforce_trial_or_subscription) reads --
  // single source of truth, no duplicated "trial start" concept.
  DateTime? _accountCreatedAt;
  // Owner/QA accounts exempted from all tier enforcement (trial expiry,
  // vehicle count, PDF export limit) -- profiles.tier_enforcement_exempt,
  // same flag the 3 server-side enforcement points check first.
  bool _tierEnforcementExempt = false;
  // Where Premium comes from (2026-12-05, profiles.premium_source): override | play |
  // stripe | trial. 'trial' = the account's first 15 days, which are full Premium.
  // Null = no Premium (Basic or Simple mode).
  String? _premiumSource;
  // IRS Fase 3 (2026-08-28): which deduction method the driver states
  // they're using -- 'standard' or 'actual'. ControlMiles only ever
  // computes standard-mileage-rate figures; this exists so the report's
  // disclaimer can honestly say which method the numbers reflect,
  // not so the app itself changes any calculation based on it.
  String _mileageMethod = 'standard';

  // ============================================================
  // ONBOARDING
  // ============================================================
  bool _permissionsCompleted = false;
  // user_onboarding.account_type_chosen -- separado de _accountType porque
  // 'gig' es tanto el default real como "todavía no eligió", así que
  // account_type solo no alcanza para distinguir ambos casos.
  bool _accountTypeChosen = false;

  // ============================================================
  // FIRST-LAUNCH ROLE CHOOSER (Gig App Driver / Fleet Driver / Fleet
  // Admin) -- shown once per DEVICE, before any account exists, so this
  // can only live in SharedPreferences, never user_onboarding. Deliberately
  // NOT removed in clearAll() (device-level, survives logout -- same
  // category as dark_mode/lang/unit_system). pendingIntendedRole IS a
  // per-signup-session value though: cleared once welcome_page.dart
  // consumes it, and on sign-out.
  // ============================================================
  bool _hasSeenRoleChooser = false;
  String? _pendingIntendedRole; // 'gig' | 'fleet_driver' | 'fleet_admin'

  bool get hasSeenRoleChooser => _hasSeenRoleChooser;
  String? get pendingIntendedRole => _pendingIntendedRole;

  // ============================================================
  // GETTERS
  // ============================================================
  AppLanguage get currentLanguage => _currentLanguage;
  bool get useMetricSystem => _useMetricSystem;
  bool get isDarkMode => _isDarkMode;                    // ← Nuevo
  bool get notificationsEnabled => _notificationsEnabled;
  bool get autoDetectEnabled => _autoDetectEnabled;
  // Explicit user requirement (2026-09-18, Premium-exclusive): empty list
  // means "no filter" -- auto-detect watches every gig app in the
  // catalog, exactly today's behavior. Only once a Premium driver
  // explicitly picks a subset (their "shift" apps) does auto-detect
  // narrow down to just those -- see AutoTripDetectionService's own
  // filtering for where this actually gets enforced.
  List<String> get selectedGigAppIds => List.unmodifiable(_selectedGigAppIds);
  bool get isInitialized => _isInitialized;
  String? get currentSessionId => _currentSessionId;
  String? get userDisplayId => _userDisplayId;
  String? get firstName => _firstName;
  bool get permissionsCompleted => _permissionsCompleted;
  String get accountType => _accountType;
  String? get defaultOrgId => _defaultOrgId;
  bool get premiumEntitled => _premiumEntitled;

  /// Premium only because of the 15-day free trial (nothing bought yet).
  bool get isPremiumTrial => _premiumEntitled && _premiumSource == 'trial';

  /// Premium that the driver pays for (Play or the old Stripe plan), or a tester override.
  bool get hasPaidPremium => _premiumEntitled && _premiumSource != 'trial';

  /// Where the paid plan was bought: 'play', 'apple' or 'stripe' (null otherwise).
  String? get paidPremiumSource => hasPaidPremium && _premiumSource != 'override' ? _premiumSource : null;
  bool get baseEntitled => _baseEntitled;

  /// Basic or better (2026-12-15): automatic trips, the whole history and reports. The
  /// server sets base_entitled for Basic, Premium, the trial and testers alike; Premium
  /// is checked too so a phone with an older saved copy never loses its trips.
  bool get hasPlan => _baseEntitled || _premiumEntitled;

  /// Pays for Basic, not Premium.
  bool get isBasicPlan => _baseEntitled && !_premiumEntitled;

  /// Tolls are Premium (the trial included); the database enforces the same.
  bool get canAddTolls => _premiumEntitled || _tierEnforcementExempt;
  String get mileageMethod => _mileageMethod;
  bool get accountTypeChosen => _accountTypeChosen;
  DateTime? get accountCreatedAt => _accountCreatedAt;

  // ============================================================
  // SUBSCRIPTION-TIER ENFORCEMENT (explicit user requirement, 2026-09-04)
  // Fleet is entirely out of scope (isFleetAccount check on every getter
  // below) -- that's a separate pricing model, not built yet. Mirrors the
  // server-side triggers/RPC exactly (fn_enforce_trial_or_subscription,
  // fn_enforce_vehicle_count_limit, check_and_log_pdf_export) -- these
  // getters are for instant client-side UX only, never the real floor.
  // ============================================================
  // Explicit user requirement (2026-09-17): the free trial is 15 days. Since
  // 2026-12-05 the trial is full Premium, and Basic is sold again since 2026-12-15; the server ends it (expire_lapsed_play_subscriptions, hourly).
  static const int _freeTrialDays = 15;

  /// Simple mode (2026-12-05, lib/logic/simple_mode.dart): no plan (Basic or Premium)
  /// once the 15-day Premium trial is over or the plan lapsed. The app is never blocked:
  /// manual trips only, 40 a month, the last 30 days of history, no export, one
  /// report by email. False until the profile has loaded (no flash of limits).
  bool get isSimpleMode {
    if (_tierEnforcementExempt || hasPlan) return false;
    return _accountCreatedAt != null;
  }

  /// The oldest day Simple mode shows on History and Reports; null = no limit.
  DateTime? get historyFloor => isSimpleMode ? SimpleMode.historyFloor(DateTime.now()) : null;

  /// True during the 15-day free trial, which is full Premium (the server marks it
  /// premium_source = 'trial'); the Subscription screen shows the days left.
  bool get isOnFreeTrial => !_tierEnforcementExempt && isPremiumTrial;

  /// Days left in the free trial, floored at 0. Null when not
  /// applicable (subscribed, exempt, Fleet, or unknown account age).
  int? get freeTrialDaysLeft {
    if (!isOnFreeTrial || _accountCreatedAt == null) return null;
    final elapsed = DateTime.now().difference(_accountCreatedAt!).inDays;
    final remaining = _freeTrialDays - elapsed;
    return remaining < 0 ? 0 : remaining;
  }

  /// null = unlimited (exempt or Fleet). 5 for Premium, 1 for the trial
  /// or Basic -- mirrors fn_enforce_vehicle_count_limit exactly
  /// (explicit user requirement, 2026-09-09: trial/Basic both cap at 1,
  /// Premium caps at 5 -- Premium used to be unlimited here, a real gap
  /// since the server-side trigger enforced no cap for it either).
  int? get maxVehicles {
    if (_tierEnforcementExempt) return null;
    return _premiumEntitled ? 5 : 1;
  }

  // The Supabase client starts alongside the first frame (SupabaseBootstrap), so
  // before it is ready nobody is signed in as far as this getter can tell.
  bool get isAuthenticated =>
      SupabaseBootstrap.isReady && Supabase.instance.client.auth.currentUser != null;
  String? get currentUserId =>
      SupabaseBootstrap.isReady ? Supabase.instance.client.auth.currentUser?.id : null;

  // ============================================================
  // CONSTRUCTOR
  // ============================================================
  AppState() {
    _init();
  }

  Future<void> _init() async {
    // Saved settings and the Supabase client (Keystore + saved session) open in
    // parallel instead of one after the other.
    await Future.wait([
      loadFromPrefs(),
      SupabaseBootstrap.ensure().catchError((Object e) {
        debugPrint('[AppState] Supabase init failed, continuing signed out: $e');
      }),
    ]);

    // Open on what the phone already knows (plan, account type and the other flags
    // are saved from the last run); the fresh values arrive from the server a
    // moment later and update the screen. The app used to wait for two network
    // calls here before showing anything.
    _isInitialized = true;
    notifyListeners();

    if (isAuthenticated) {
      await fetchUserProfile();
      await fetchAccountTypeChosen();
    }
  }

  // ============================================================
  // USER PROFILE
  // ============================================================
  Future<void> fetchUserProfile() async {
    final user = Supabase.instance.client.auth.currentUser;
    if (user == null) return;

    try {
      final data = await Supabase.instance.client
          .from('profiles')
          .select('display_id, first_name, account_type, default_org_id, premium_entitled, base_entitled, mileage_method, created_at, tier_enforcement_exempt, premium_source')
          .eq('id', user.id)
          .maybeSingle();

      // 2026-11-24: an answer with no row, or without a field, no longer resets what the
      // phone already knows (plan, name, id): testers lost their setup after updates
      // because those defaults were saved over the good values. See profile_merge.dart.
      // mileage_method: 'standard' is the only method ControlMiles computes figures for
      // (IRS Fase 3, 2026-08-28), so it is also what a phone that never knew one starts with.
      final merged = mergeProfile(
        ProfileSnapshot(
          displayId: _userDisplayId,
          firstName: _firstName,
          accountType: _accountType,
          premiumEntitled: _premiumEntitled,
          baseEntitled: _baseEntitled,
          mileageMethod: _mileageMethod,
          accountCreatedAt: _accountCreatedAt,
          tierEnforcementExempt: _tierEnforcementExempt,
          premiumSource: _premiumSource,
        ),
        data,
      );
      final String? newDisplayId = merged.displayId;
      final String? newFirstName = merged.firstName;
      final String newAccountType = merged.accountType;
      final bool newPremiumEntitled = merged.premiumEntitled;
      final bool newBaseEntitled = merged.baseEntitled;
      final String newMileageMethod = merged.mileageMethod;
      // Subscription-tier enforcement (2026-09-04) -- see isSimpleMode.
      final DateTime? newAccountCreatedAt = merged.accountCreatedAt;
      final bool newTierEnforcementExempt = merged.tierEnforcementExempt;
      final String? newPremiumSource = merged.premiumSource;
      bool changed = _userDisplayId != newDisplayId ||
          _firstName != newFirstName ||
          _accountType != newAccountType ||
          _premiumEntitled != newPremiumEntitled ||
          _baseEntitled != newBaseEntitled ||
          _mileageMethod != newMileageMethod ||
          _accountCreatedAt != newAccountCreatedAt ||
          _tierEnforcementExempt != newTierEnforcementExempt ||
          _premiumSource != newPremiumSource;

      // BUG FIX (explicit user requirement, 2026-09-04, "Basic solo debe
      // ver el carrusel"): if Premium lapses (subscription cancelled,
      // downgraded) while auto-detect was left on from before, nothing
      // used to turn it back off -- the dashboard would keep showing the
      // auto-detect status card instead of the plain carousel, and the
      // background detection service would keep running silently for a
      // tier that no longer has access to the feature at all. Checked
      // BEFORE the `changed` block below updates _premiumEntitled, so this
      // only fires on a genuine true -> false transition, not on every
      // profile fetch.
      // Since 2026-12-15 Basic keeps automatic trips: only losing every plan stops them.
      if (hasPlan && !newBaseEntitled && !newPremiumEntitled && _autoDetectEnabled) {
        _autoDetectEnabled = false;
        await AutoTripDetectionService.instance.setEnabled(false);
        final prefs = await SharedPreferences.getInstance();
        await prefs.setBool('controlmiles_auto_detect_enabled', false);
      }

      if (changed) {
        _userDisplayId = newDisplayId;
        _firstName = newFirstName;
        _accountType = newAccountType;
        _defaultOrgId = null;
        _premiumEntitled = newPremiumEntitled;
        _baseEntitled = newBaseEntitled;
        _mileageMethod = newMileageMethod;
        _accountCreatedAt = newAccountCreatedAt;
        _tierEnforcementExempt = newTierEnforcementExempt;
        _premiumSource = newPremiumSource;

        final prefs = await SharedPreferences.getInstance();
        if (_userDisplayId != null) {
          await prefs.setString('controlmiles_user_display_id', _userDisplayId!);
        } else {
          await prefs.remove('controlmiles_user_display_id');
        }
        if (_firstName != null) {
          await prefs.setString('controlmiles_first_name', _firstName!);
        } else {
          await prefs.remove('controlmiles_first_name');
        }
        await prefs.setString('controlmiles_account_type', _accountType);
        await prefs.setBool('controlmiles_premium_entitled', _premiumEntitled);
        await prefs.setBool('controlmiles_base_entitled', _baseEntitled);
        await prefs.setBool('controlmiles_tier_enforcement_exempt', _tierEnforcementExempt);
        if (_premiumSource != null) {
          await prefs.setString('controlmiles_premium_source', _premiumSource!);
        } else {
          await prefs.remove('controlmiles_premium_source');
        }
        if (_accountCreatedAt != null) {
          await prefs.setString('controlmiles_account_created_at', _accountCreatedAt!.toIso8601String());
        } else {
          await prefs.remove('controlmiles_account_created_at');
        }
        if (_defaultOrgId != null) {
          await prefs.setString('controlmiles_default_org_id', _defaultOrgId!);
        } else {
          await prefs.remove('controlmiles_default_org_id');
        }

        notifyListeners();
      }
    } catch (e) {
      debugPrint('[AppState] Error fetching profile: $e');
    }
  }

  /// Refresca account_type/default_org_id contra la DB sin esperar al
  /// próximo fetchUserProfile() -- se llama justo después de
  /// createOrganization() para que isFleetAdmin ya sea true en la misma
  /// sesión, sin pedirle al usuario que reinicie la app.
  Future<void> refreshAccountType() => fetchUserProfile();

  /// user_onboarding.account_type_chosen -- si ya se marcó, la app nunca
  /// vuelve a mostrar la pantalla de elección Gig/Fleet para esta cuenta.
  Future<void> fetchAccountTypeChosen() async {
    final user = Supabase.instance.client.auth.currentUser;
    if (user == null) return;

    try {
      final data = await Supabase.instance.client
          .from('user_onboarding')
          .select('account_type_chosen')
          .eq('user_id', user.id)
          .maybeSingle();

      final bool chosen = data?['account_type_chosen'] as bool? ?? false;
      if (_accountTypeChosen != chosen) {
        _accountTypeChosen = chosen;
        final prefs = await SharedPreferences.getInstance();
        await prefs.setBool('controlmiles_account_type_chosen', chosen);
        notifyListeners();
      }
    } catch (e) {
      debugPrint('[AppState] Error fetching account_type_chosen: $e');
    }
  }

  Future<void> completeAccountTypeChoice() async {
    final user = Supabase.instance.client.auth.currentUser;
    if (user == null) return;

    _accountTypeChosen = true;
    notifyListeners();

    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('controlmiles_account_type_chosen', true);

    try {
      await Supabase.instance.client.from('user_onboarding').upsert({
        'user_id': user.id,
        'account_type_chosen': true,
      }, onConflict: 'user_id');
    } catch (e) {
      debugPrint('[AppState] Warning: could not persist account_type_chosen: $e');
    }
  }

  // ============================================================
  // DARK MODE
  // ============================================================
  // Gig dashboard header (2026-10-09): miles of this 'week' | 'month' | 'year',
  // chosen in Profile.
  String _headerMilesPeriod = 'week';
  String get headerMilesPeriod => _headerMilesPeriod;
  Future<void> setHeaderMilesPeriod(String value) async {
    if (!const {'week', 'month', 'year'}.contains(value) || value == _headerMilesPeriod) return;
    _headerMilesPeriod = value;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('controlmiles_header_miles_period', value);
  }

  // Home screen (2026-12-15): keep Pause and End on screen during a trip. Off, a tap on
  // the clock shows them. Simple mode always shows them: nothing starts by itself there.
  bool _showTripControls = false;
  bool get showTripControls => _showTripControls || isSimpleMode;
  Future<void> setShowTripControls(bool value) async {
    if (_showTripControls == value) return;
    _showTripControls = value;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('controlmiles_show_trip_controls', value);
  }

  // The color of the home greeting, chosen in the menu. Like dark mode, it belongs to the
  // phone and stays after signing out.
  GreetingStyle _greetingStyle = GreetingStyle.byTime;
  GreetingStyle get greetingStyle => _greetingStyle;
  Future<void> setGreetingStyle(GreetingStyle value) async {
    if (_greetingStyle == value) return;
    _greetingStyle = value;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('controlmiles_greeting_style', value.id);
  }

  Future<void> setDarkMode(bool value) async {
    if (_isDarkMode == value) return;

    _isDarkMode = value;
    notifyListeners();

    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('controlmiles_dark_mode', value);
  }

  // Toggle rápido
  Future<void> toggleDarkMode() async {
    await setDarkMode(!_isDarkMode);
  }

  // ============================================================
  // NOTIFICACIONES
  // ============================================================
  Future<void> setNotificationsEnabled(bool value) async {
    if (_notificationsEnabled == value) return;

    _notificationsEnabled = value;
    notifyListeners();

    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('notifications_enabled', value);

    await NotificationService.instance.setEnabled(value);
  }

  // ============================================================
  // DETECCIÓN AUTOMÁTICA DE VIAJES (premium, Gig-only)
  // ============================================================
  /// Caller is responsible for checking premiumEntitled/isGig before ever
  /// calling this with value=true -- this setter itself doesn't re-check
  /// entitlement, same division of responsibility as the rest of this
  /// class (UI reads the flags, this just persists a choice).
  ///
  /// Returns whether the underlying GPS engine is actually running after
  /// this call (only meaningful when value=true) -- part of the
  /// 2026-08-28 silent-auto-detect-failure fix, see
  /// AutoTripDetectionService.setEnabled's own comment. Turning it off
  /// always reports true (there's nothing to fail).
  Future<bool> setAutoDetectEnabled(bool value) async {
    if (_autoDetectEnabled == value) return true;

    _autoDetectEnabled = value;
    notifyListeners();

    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('controlmiles_auto_detect_enabled', value);
    DiagLog.add('switch detection ${value ? 'on' : 'off'}');

    return await AutoTripDetectionService.instance.setEnabled(value);
  }

  // Premium accounts listen by themselves ("asleep", waking when the phone moves
  // the agreed miles); the only way to turn it off is the switch in Settings,
  // which records the choice here. Ending a trip never touches it.
  bool _autoDetectOffByUser = false;
  bool get autoDetectOffByUser => _autoDetectOffByUser;

  Future<void> setAutoDetectOffByUser(bool value) async {
    _autoDetectOffByUser = value;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('controlmiles_auto_detect_off_by_user', value);
    DiagLog.add('switch detection ${value ? 'off' : 'on'} by the driver');
  }

  // Explicit user requirement (2026-09-18): "select app gig for working
  // shift" -- Premium-exclusive narrowing of which gig apps auto-detect
  // actually reacts to. Caller is responsible for checking
  // premiumEntitled before ever showing the picker UI that calls this,
  // same division of responsibility setAutoDetectEnabled already uses --
  // this setter itself doesn't re-check entitlement, it only persists a
  // choice. An empty list is the safe default (watch everything, today's
  // behavior) -- there is no separate "premium lapsed" cleanup needed the
  // way autoDetectEnabled has one, because AutoTripDetectionService's
  // filter is a no-op whenever this list is empty, and a lapsed Premium
  // account already can't have auto-detect ON at all (see the
  // premium-lapse block in fetchUserProfile above) for this to matter.
  Future<void> setSelectedGigAppIds(List<String> ids) async {
    _selectedGigAppIds = List.of(ids);
    notifyListeners();

    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_kSelectedApps, _selectedGigAppIds);
    await _saveOwn(prefs, _kSelectedApps, _selectedGigAppIds);
  }

  String? get workMode => _workMode;

  /// A Basic or free-trial account that has not said yet how it works: the work-type
  /// screen is shown once. Premium picks its apps with the shift selector.
  bool get needsWorkTypeChoice => isAuthenticated && _accountType == 'gig' && _workMode == null;

  // When the phone may start General trips by itself. Empty = never set =
  // always (any movement). Otherwise [days (ISO 1=Mon..7=Sun, comma list),
  // start minute of day, end minute of day]. Kept per account like the work
  // mode; the headless isolate reads the plain key.
  static const _kAutoSchedule = 'controlmiles_auto_schedule';
  List<String> _autoSchedule = [];

  bool get hasAutoSchedule => _autoSchedule.length == 3;
  Set<int> get autoScheduleDays =>
      hasAutoSchedule ? _autoSchedule[0].split(',').map(int.tryParse).whereType<int>().toSet() : <int>{};
  int get autoScheduleStartMinute => hasAutoSchedule ? int.tryParse(_autoSchedule[1]) ?? 480 : 480;
  int get autoScheduleEndMinute => hasAutoSchedule ? int.tryParse(_autoSchedule[2]) ?? 1080 : 1080;

  /// Null [days] clears the schedule (back to "always").
  Future<void> setAutoSchedule({Set<int>? days, int startMinute = 480, int endMinute = 1080}) async {
    _autoSchedule = days == null || days.isEmpty
        ? []
        : [(days.toList()..sort()).join(','), '$startMinute', '$endMinute'];
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_kAutoSchedule, _autoSchedule);
    await _saveOwn(prefs, _kAutoSchedule, _autoSchedule);
  }

  Future<void> setWorkMode(String mode) async {
    if (_workMode != mode) DiagLog.add('switch work mode $mode');
    _workMode = mode;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_kWorkMode, [mode]);
    await _saveOwn(prefs, _kWorkMode, [mode]);
    // The always-on card words itself by mode (General vs gig apps).
    await BackgroundGpsService.resyncNotification();
  }

  List<String> get gigAppOrder => List.unmodifiable(_gigAppOrder);

  Future<void> setGigAppOrder(List<String> ids) async {
    _gigAppOrder = List.of(ids);
    notifyListeners();

    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_kAppOrder, _gigAppOrder);
    await _saveOwn(prefs, _kAppOrder, _gigAppOrder);
  }

  // The carousel setup (which apps, in what order) belongs to the ACCOUNT, not
  // to the session (2026-11-04: "I moved the icons and after the update my setup
  // was gone"). The two plain keys are the live copy the auto-detect service
  // reads, and sign-out clears them so another account never inherits them; a
  // copy under `<key>:<user id>` is kept and put back the next time the same
  // account signs in on this phone, or when the app starts after an update.
  static const _kSelectedApps = 'controlmiles_selected_gig_app_ids';
  static const _kAppOrder = 'controlmiles_gig_app_order';
  static const _kWorkMode = 'controlmiles_work_mode';

  Future<void> _saveOwn(SharedPreferences prefs, String key, List<String> value) async {
    final uid = Supabase.instance.client.auth.currentUser?.id;
    if (uid != null) await prefs.setStringList('$key:$uid', value);
  }

  /// This account's saved list for [key]; a phone that has not saved one yet
  /// (installed before this change) adopts the live copy as the account's own.
  List<String> _restoreOwn(SharedPreferences prefs, String key) {
    final uid = Supabase.instance.client.auth.currentUser?.id;
    final live = prefs.getStringList(key) ?? const <String>[];
    if (uid == null) return live;
    final own = prefs.getStringList('$key:$uid');
    if (own == null) {
      if (live.isNotEmpty) prefs.setStringList('$key:$uid', live);
      return live;
    }
    if (own.join(',') != live.join(',')) prefs.setStringList(key, own);
    return own;
  }

  /// The carousel's cards, in the user's drag & drop order. For Premium
  /// accounts that picked apps (see the shift selector), only those apps
  /// plus General are shown; [alwaysShow] keeps the app of a trip in
  /// progress visible even if it is not in the picked set.
  List<GigApp> carouselGigApps({String? alwaysShow}) {
    final catalog = GigAppCatalog.all;
    final byId = {for (final app in catalog) app.id: app};
    final ordered = <GigApp>[
      for (final id in _gigAppOrder)
        if (byId.containsKey(id)) byId[id]!,
    ];
    final placed = ordered.map((a) => a.id).toSet();
    ordered.addAll(catalog.where((a) => !placed.contains(a.id)));

    // What they said in the work-type screen (everyone, Premium included).
    if (_workMode == 'general') {
      return ordered.where((a) => a.id == 'custom' || a.id == alwaysShow).toList();
    }
    if (!hasPlan && _workMode != 'gig') return ordered;
    if (_selectedGigAppIds.isEmpty) return ordered;
    final keep = _selectedGigAppIds.toSet();
    return ordered
        .where((a) => a.id == 'custom' || a.id == alwaysShow || keep.contains(a.id))
        .toList();
  }

  /// IRS Fase 3 (2026-08-28): writes straight to profiles.mileage_method
  /// -- no local device caching needed (unlike autoDetectEnabled/etc,
  /// this has no offline-critical read path, it's just report metadata).
  Future<void> setMileageMethod(String value) async {
    if (_mileageMethod == value) return;
    final user = Supabase.instance.client.auth.currentUser;
    if (user == null) return;

    final previous = _mileageMethod;
    _mileageMethod = value;
    notifyListeners();

    try {
      await Supabase.instance.client
          .from('profiles')
          .update({'mileage_method': value})
          .eq('id', user.id);
    } catch (e) {
      debugPrint('[AppState] Error saving mileage_method: $e');
      _mileageMethod = previous;
      notifyListeners();
    }
  }

  // ============================================================
  // IDIOMA
  // ============================================================
  Future<void> setLanguage(AppLanguage language) async {
    if (_currentLanguage == language) return;

    _currentLanguage = language;
    notifyListeners();

    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('controlmiles_lang', language.code);
  }

  // ============================================================
  // UNIDADES
  // ============================================================
  Future<void> setUseMetricSystem(bool value) async {
    if (_useMetricSystem == value) return;

    _useMetricSystem = value;
    notifyListeners();

    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('controlmiles_unit_system', value);
  }

  // ============================================================
  // SESIÓN ACTUAL
  // ============================================================
  void setCurrentSession(String? sessionId) {
    if (_currentSessionId != sessionId) {
      _currentSessionId = sessionId;
      notifyListeners();
    }
  }

  // ============================================================
  // ONBOARDING
  // ============================================================
  Future<void> completePermissionsSetup() async {
    _permissionsCompleted = true;
    notifyListeners();

    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('controlmiles_permissions_completed', true);
  }

  // ============================================================
  // FIRST-LAUNCH ROLE CHOOSER
  // ============================================================

  /// Called when a new user picks a card on RoleChooserScreen. Marks the
  /// chooser seen (never shown again on this device) and remembers which
  /// destination signup should skip ahead to once welcome/permissions is
  /// done -- see WelcomePage._completeOnboarding.
  Future<void> chooseIntendedRole(String role) async {
    _hasSeenRoleChooser = true;
    _pendingIntendedRole = role;
    notifyListeners();

    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('controlmiles_has_seen_role_chooser', true);
    await prefs.setString('controlmiles_pending_intended_role', role);
  }

  /// "Already have an account? Sign in" on RoleChooserScreen -- marks the
  /// chooser seen without setting an intended role, so a returning user
  /// reinstalling on a new device just goes to normal LoginScreen from
  /// here on, never a role picker.
  Future<void> skipRoleChooser() async {
    _hasSeenRoleChooser = true;
    notifyListeners();

    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('controlmiles_has_seen_role_chooser', true);
  }

  Future<void> clearPendingIntendedRole() async {
    if (_pendingIntendedRole == null) return;
    _pendingIntendedRole = null;
    notifyListeners();

    final prefs = await SharedPreferences.getInstance();
    await prefs.remove('controlmiles_pending_intended_role');
  }

  // ============================================================
  // TRADUCCIÓN
  // ============================================================
  String tr(String key) {
    return AppTexts.getText(key, _currentLanguage);
  }

  // ============================================================
  // PERSISTENCIA
  // ============================================================
  Future<void> loadFromPrefs() async {
    try {
      final prefs = await SharedPreferences.getInstance();

      // Idioma
      final langCode = prefs.getString('controlmiles_lang');
      if (langCode != null) {
        _currentLanguage = AppLanguageExtension.fromCode(langCode);
      }

      // Unidades
      _useMetricSystem = prefs.getBool('controlmiles_unit_system') ?? false;

      // Dark Mode (nuevo)
      _isDarkMode = prefs.getBool('controlmiles_dark_mode') ?? false;
      _headerMilesPeriod = prefs.getString('controlmiles_header_miles_period') ?? 'week';
      _showTripControls = prefs.getBool('controlmiles_show_trip_controls') ?? false;
      _greetingStyle = GreetingStyle.fromId(prefs.getString('controlmiles_greeting_style'));

      // Notificaciones (misma clave que ya usaba SettingsScreen)
      _notificationsEnabled = prefs.getBool('notifications_enabled') ?? true;

      // Detección automática de viajes (premium, Gig-only)
      _autoDetectEnabled = prefs.getBool('controlmiles_auto_detect_enabled') ?? false;
      _autoDetectOffByUser = prefs.getBool('controlmiles_auto_detect_off_by_user') ?? false;
      _selectedGigAppIds = List.of(_restoreOwn(prefs, _kSelectedApps));
      _gigAppOrder = List.of(_restoreOwn(prefs, _kAppOrder));
      final savedMode = _restoreOwn(prefs, _kWorkMode);
      _workMode = savedMode.isEmpty ? null : savedMode.first;
      _autoSchedule = List.of(_restoreOwn(prefs, _kAutoSchedule));

      // Onboarding
      _permissionsCompleted = prefs.getBool('controlmiles_permissions_completed') ?? false;

      // User Display ID
      _userDisplayId = prefs.getString('controlmiles_user_display_id');

      // Nombre (saludo del Dashboard)
      _firstName = prefs.getString('controlmiles_first_name');

      // Fleet module
      _accountType = prefs.getString('controlmiles_account_type') ?? 'gig';
      // Personal app: no fleet, even if an older build cached one here.
      _defaultOrgId = null;
      _premiumEntitled = prefs.getBool('controlmiles_premium_entitled') ?? false;
      _baseEntitled = prefs.getBool('controlmiles_base_entitled') ?? false;
      _tierEnforcementExempt = prefs.getBool('controlmiles_tier_enforcement_exempt') ?? false;
      _premiumSource = prefs.getString('controlmiles_premium_source');
      final cachedCreatedAt = prefs.getString('controlmiles_account_created_at');
      _accountCreatedAt = cachedCreatedAt != null ? DateTime.tryParse(cachedCreatedAt) : null;
      _accountTypeChosen = prefs.getBool('controlmiles_account_type_chosen') ?? false;

      // First-launch role chooser (device-level, see clearAll())
      _hasSeenRoleChooser = prefs.getBool('controlmiles_has_seen_role_chooser') ?? false;
      _pendingIntendedRole = prefs.getString('controlmiles_pending_intended_role');

    } catch (e) {
      debugPrint('[AppState] Error loading preferences: $e');
    }
  }

  // ============================================================
  // LIMPIAR ESTADO (Logout)
  // ============================================================
  Future<void> clearAll() async {
    _userDisplayId = null;
    _firstName = null;
    _currentSessionId = null;
    _permissionsCompleted = false;
    _accountType = 'gig';
    _defaultOrgId = null;
    _premiumEntitled = false;
    _baseEntitled = false;
    _tierEnforcementExempt = false;
    _accountCreatedAt = null;
    _accountTypeChosen = false;
    // A different account on this same device shouldn't inherit the
    // previous account's premium auto-detect choice, and the listening
    // service must stop -- it has no idle account to attribute a
    // detected trip to once signed out.
    _autoDetectEnabled = false;
    _autoDetectOffByUser = false;
    _selectedGigAppIds = [];
    _gigAppOrder = [];
    _workMode = null;
    _autoSchedule = [];
    await AutoTripDetectionService.instance.setEnabled(false);
    // NOT cleared: _hasSeenRoleChooser -- device-level, must survive
    // logout (see the field's own doc comment above).
    _pendingIntendedRole = null;

    final prefs = await SharedPreferences.getInstance();
    await prefs.remove('controlmiles_user_display_id');
    await prefs.remove('controlmiles_first_name');
    await prefs.remove('controlmiles_permissions_completed');
    await prefs.remove('controlmiles_account_type');
    await prefs.remove('controlmiles_premium_entitled');
    await prefs.remove('controlmiles_base_entitled');
    await prefs.remove('controlmiles_tier_enforcement_exempt');
    await prefs.remove('controlmiles_premium_source');
    await prefs.remove('controlmiles_account_created_at');
    await prefs.remove('controlmiles_auto_detect_enabled');
    await prefs.remove('controlmiles_auto_detect_off_by_user');
    await prefs.remove('controlmiles_selected_gig_app_ids');
    await prefs.remove('controlmiles_gig_app_order');
    await prefs.remove(_kWorkMode);
    await prefs.remove(_kAutoSchedule);
    await prefs.remove('controlmiles_default_org_id');
    await prefs.remove('controlmiles_account_type_chosen');
    await prefs.remove('controlmiles_pending_intended_role');

    notifyListeners();
  }

  // ============================================================
  // SIGN OUT (pedido explícito) — dos bugs reales encontrados acá:
  //
  // Bug #1 (user ID cruzado entre cuentas): clearAll() ya existía pero
  // NINGÚN botón de logout lo llamaba -- grep confirmó cero call sites.
  // Cada pantalla de logout (drawer, profile, delete-account) solo
  // llamaba AuthService().signOut(), que cierra la sesión en Supabase
  // pero nunca toca _userDisplayId ni el SharedPreferences que lo
  // persiste. AppState es una sola instancia para toda la vida del
  // proceso (ChangeNotifierProvider en main.dart) y fetchUserProfile()
  // solo se llamaba una vez, dentro de _init() al arrancar la app. Si el
  // usuario cerraba sesión y entraba con OTRA cuenta sin reiniciar la
  // app, nada volvía a pedirle el display_id real a la DB -- seguía
  // mostrando el de la cuenta anterior, cacheado en memoria y en disco.
  // La DB en sí está bien (display_id tiene UNIQUE constraint, cada
  // usuario tiene el suyo, verificado directo en Supabase) -- el bug es
  // 100% de caché client-side.
  //
  // Bug #2 (la app queda "colgada" al cerrar sesión): AuthService.
  // signOut() relanza cualquier error como Exception genérica, y los
  // botones de logout llamaban `await authService.signOut()` SIN
  // try/catch antes de navegar -- si esa llamada de red fallaba (lo cual
  // pasó bastante en esta sesión de pruebas con reset de contraseña /
  // borrado de cuenta encima), la excepción quedaba sin manejar dentro
  // del callback async y la navegación a Login nunca se ejecutaba. La
  // UI quedaba "viva" pero sin reaccionar, indistinguible de un cuelgue
  // real para el usuario.
  //
  // Fix único para ambos: este método nunca lanza (el fallo de red en
  // signOut() se loguea y se ignora -- la intención del usuario de
  // salir se respeta igual, localmente) y siempre limpia el estado
  // cacheado. Los tres call sites (drawer, profile, delete-account) se
  // reescriben para usar esto en vez de llamar AuthService directo.
  // ============================================================
  Future<void> signOutAndClear() async {
    // BUG FIX (pedido explícito, "logout se queda en modo invernación"):
    // defensa en profundidad además del fix de Navigator en cada pantalla
    // -- si CUALQUIER await de acá abajo (la llamada de red de signOut,
    // o alguno de los awaits de clearAll: AutoTripDetectionService,
    // SharedPreferences) se quedara colgado sin lanzar ni resolver nunca,
    // el `await appState.signOutAndClear()` en cada pantalla tampoco
    // resolvería jamás, y ninguna navegación posterior a Login podría
    // ejecutarse sin importar qué tan bien esté capturado el Navigator.
    // Un timeout acota esto a un máximo real: la intención de salir del
    // usuario se respeta (clearAll corre igual, con o sin timeout) y la
    // navegación a Login nunca queda bloqueada indefinidamente.
    await ActiveDeviceService.release();
    try {
      await AuthService().signOut().timeout(const Duration(seconds: 6));
    } catch (e) {
      debugPrint('[AppState] signOut remoto falló o excedió el tiempo (se limpia igual localmente): $e');
    }
    try {
      await clearAll().timeout(const Duration(seconds: 6));
    } catch (e) {
      debugPrint('[AppState] clearAll excedió el tiempo -- estado en memoria ya se limpió antes de los awaits de disco: $e');
    }
  }
}