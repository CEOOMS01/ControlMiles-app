// Olympus Mont Systems LLC - ControlMiles
// lib/screens/dashboard_screen.dart
//
// The home screen: reads the data, starts, pauses and ends trips, arms automatic
// detection and runs the product tour. What it shows is in widgets/dashboard_home.dart
// (2026-12-15, the ring per app; no map here any more).

import 'dart:async';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../tracking/tracking_controller.dart';
import '../tracking/auto_trip_detection_service.dart';
import '../tracking/gps_watchdog.dart';
import '../data/irs_rates.dart';
import '../models/vehicle.dart';
import '../routes/app_routes.dart';
import '../services/active_device_service.dart';
import '../services/dashboard_summary.dart';
import '../services/vehicle_service.dart';
import '../screens/trip_route_map_screen.dart';
import '../widgets/purpose_prompt.dart';
import '../widgets/work_mode_bar.dart';
import '../services/diag_log.dart';
import '../services/update_guard.dart';
import '../services/trip_address_service.dart';
import '../utils/permission_gate.dart';
import '../utils/permission_recovery_service.dart';
import '../views/work_type_screen.dart';
import '../widgets/brand_loader.dart';
import '../widgets/dashboard_bottom_bar.dart';
import '../theme/greeting_style.dart';
import '../widgets/dashboard_home.dart';
import '../widgets/full_bleed.dart';
import 'app_menu_screen.dart';
import '../widgets/tracking_action_button.dart';
import '../widgets/gig_app_selector.dart';
import '../widgets/gps_issue_banner.dart';
import '../widgets/trip_card.dart';
import '../logic/app_state.dart';
import '../logic/simple_mode.dart';
import '../services/permission_report_service.dart';
import '../onboarding/product_tour.dart';

/// One finished app of the trip being recorded.
typedef _Leg = ({String app, double miles, Duration time, String? purpose});

class DashboardScreen extends StatefulWidget {
  const DashboardScreen({super.key});

  @override
  State<DashboardScreen> createState() => _DashboardScreenState();
}

class _DashboardScreenState extends State<DashboardScreen>
    with WidgetsBindingObserver {
  bool loading = true;

  // Product tour (2026-10-11): spotlights over the real controls.
  final _tourScope = TourScope('dashboard');
  String get _tour => _tourScope.name;
  final _tVehicle = GlobalKey();
  final _tApps = GlobalKey();
  final _tStart = GlobalKey();
  final _tMiles = GlobalKey();
  final _tBottom = GlobalKey();
  final _tReports = GlobalKey();
  final _tMenu = GlobalKey();
  final _tFirstTrip = GlobalKey();
  bool _tourChecked = false;

  final SupabaseClient _supabase = Supabase.instance.client;

  Timer? _uiTimer;
  Timer? _switchBannerTimer;

  // The figures (today per app, the miles of the header). Null until the first
  // read; a failed read keeps the last one.
  DashboardSummary? _summary;
  String? _summaryPeriod;
  bool _wasTracking = false;

  // The trip being recorded, app by app: the finished legs. At a switch the leg that just
  // ended is added from what was on screen, then the server's own list replaces it.
  List<_Leg> _legs = const [];
  _Leg? _currentLeg;
  String? _legsSession;
  String? _legsSection;
  bool _legsLoaded = false;
  bool _legsLoading = false;
  DateTime? _legsRetryAt;

  // Pause and End shown by a tap on the clock (until the trip ends).
  bool _controlsOpen = false;
  // The buttons move on the screen when a trip starts or ends; the same ones go on.
  final _controlsKey = GlobalKey();

  String? _selectedGigApp;
  String? _modeOfSelection; // the way of working it belongs to (see _tripApp)
  // BUG FIX (irs_purpose nunca se guardaba): GigAppSelector ya soportaba un
  // callback dedicado (onCustomSelected) para Custom/Truck que entrega la
  // categoría IRS elegida en el bottom sheet, pero Dashboard nunca lo
  // conectaba — solo wireaba onAppSelected (que no recibe purpose). Cuando
  // el widget no encuentra onCustomSelected, cae a su fallback silencioso
  // (llama onAppSelected('custom') sin la categoría). Resultado confirmado
  // en DB: la única fila con gig_app='custom' tiene irs_purpose=null.
  String? _selectedIrsPurpose;
  String? _switchingFrom;
  String? _switchingTo;
  bool _showSwitchBanner = false;

  // BUG FIX (pedido explícito): el formulario de alta/baja de vehículo ya
  // no vive en ProfileScreen — se movió a su propia pantalla (VehicleScreen,
  // ver AppRoutes.vehicle). Dashboard solo muestra el vehículo activo en
  // modo lectura y navega ahí para cualquier cambio.
  Vehicle? _activeVehicle;
  bool _vehicleLoading = true;
  final VehicleService _vehicleService = VehicleService();

  // Auto-detect start/stop flash (explicit user request, 2026-09-08):
  // consumes TrackingController.autoFlashEvent ('start'/'end'), plays a
  // brief colored fade over the tracking button/status card area, then
  // resets both this local state and the notifier's value -- same
  // one-shot "consume and clear" shape as _showSwitchBanner just above.
  Color? _autoFlashColor;
  Timer? _autoFlashTimer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _tourScope.register();
    ProductTour.replayRequested.addListener(_onTourReplay);
    _initDashboard();
    unawaited(PermissionReportService.reportIfNeeded());
    _setupRealTimeListeners();
    _loadActiveVehicle();
    TrackingController.autoFlashEvent.addListener(_onAutoFlashEvent);
    TrackingController.segmentDiscarded.addListener(_onSegmentDiscarded);
  }

  List<GlobalKey> get _dashboardTourKeys => [_tVehicle, _tStart, _tApps, _tMiles, _tBottom, _tReports, _tMenu];

  // Once the screen has its data: the welcome sheet the first time, then the
  // dashboard tour. Never while a trip is being recorded.
  Future<void> _maybeStartTour() async {
    if (_tourChecked || loading || _vehicleLoading) return;
    _tourChecked = true;
    await Future.delayed(const Duration(milliseconds: 600));
    if (!mounted || TrackingController.currentState != TrackingState.idle) return;
    if (!await ProductTour.isSeen(TourIds.welcome)) {
      if (!mounted) return;
      final go = await ProductTour.showWelcome(context);
      if (!go) {
        await ProductTour.markSeen(TourIds.dashboard);
        await ProductTour.markSeen(TourIds.dashboardBasic);
        return;
      }
    }
    if (!mounted) return;
    final premium = context.read<AppState>().hasPlan;
    await ProductTour.run(context,
        id: premium ? TourIds.dashboard : TourIds.dashboardBasic, scope: _tour, keys: _dashboardTourKeys);
  }

  // Settings -> "App tour": play it here, on top of this dashboard.
  void _onTourReplay() {
    if (!mounted) return;
    // The tour never plays over a trip being recorded: say so instead of
    // silently doing nothing.
    if (TrackingController.currentState != TrackingState.idle) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(context.read<AppState>().tr('ptour_after_trip'))),
      );
      return;
    }
    _tourChecked = false;
    _maybeStartTour();
  }

  // First finished trip: point at History.
  // Only when it really is the first trip: someone who already had trips
  // before the tour existed is not told "your first trip is in History".
  Future<void> _maybeFirstTripTip() async {
    if (await ProductTour.isSeen(TourIds.firstTrip)) return;
    final user = _supabase.auth.currentUser;
    if (user == null) return;
    try {
      final closed = await _supabase
          .from('sessions')
          .select('id')
          .eq('user_id', user.id)
          .isFilter('organization_id', null)
          .eq('is_closed', true)
          .limit(2);
      if ((closed as List).length > 1) {
        await ProductTour.markSeen(TourIds.firstTrip);
        return;
      }
    } catch (_) {
      return; // offline: try again after the next trip
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        ProductTour.run(context, id: TourIds.firstTrip, scope: _tour, keys: [_tFirstTrip]);
      }
    });
  }

  // A segment with no miles was removed from the trip (at a switch, manual
  // or auto-detect, or as the last segment at End Trip): same notice as a
  // discarded trip, naming the gig app (2026-10-01).
  void _onSegmentDiscarded() {
    final app = TrackingController.segmentDiscarded.value;
    if (app == null || !mounted) return;
    TrackingController.segmentDiscarded.value = null;
    final appState = context.read<AppState>();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('${appLabel(appState, app)}: ${appState.tr('trip_discarded_no_miles')}')),
    );
  }

  void _onAutoFlashEvent() {
    final event = TrackingController.autoFlashEvent.value;
    if (event == null || !mounted) return;
    TrackingController.autoFlashEvent.value = null;

    // A trip the phone closed by itself (stopped moving, no answer): the question
    // "what was this trip for?" is asked here, on the Dashboard, right away.
    if (event == 'end') {
      Future.delayed(const Duration(milliseconds: 900), _askPurposeIfNeeded);
    }

    _autoFlashTimer?.cancel();
    setState(() {
      _autoFlashColor = event == 'start'
          ? Theme.of(context).colorScheme.primary
          : Colors.red.shade700;
    });
    _autoFlashTimer = Timer(const Duration(milliseconds: 600), () {
      if (!mounted) return;
      setState(() => _autoFlashColor = null);
    });
  }

  void _setupRealTimeListeners() {
    _syncTrackingUiState();

    _uiTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      _syncTrackingUiState();
    });
  }

  void _syncTrackingUiState() {
  final state = TrackingController.currentState;
  final newGigApp = TrackingController.currentGigApp;

  // Real gap found (pedido explícito: confirmación visible en tiempo
  // real del switch detectado): AutoTripDetectionService's mid-trip
  // auto-switch (_pollForMidTripSwitch, always silent) calls
  // TrackingController.switchSection() directly, bypassing
  // _handleAppSelection entirely -- the only place that already shows
  // the "X ⇄ Y SWITCHED" banner for a MANUAL carousel tap. A driver
  // looking at the app when an auto-switch happens only ever saw the
  // Android system notification (easy to miss/dismiss) or the status
  // card silently updating with no flash. This catches any
  // currentGigApp change this screen didn't cause itself -- a manual
  // tap already updates _selectedGigApp synchronously in
  // _handleAppSelection, so by the next 1s tick they already match;
  // only an EXTERNAL change (an auto-switch) differs here -- and shows
  // the exact same banner, reused as-is rather than inventing new UI.
  final autoSwitchDetected = newGigApp != null &&
      _selectedGigApp != null &&
      newGigApp != _selectedGigApp;

  setState(() {
    if (autoSwitchDetected) {
      _switchingFrom    = _selectedGigApp;
      _switchingTo      = newGigApp;
      _showSwitchBanner = true;
    }

    if (newGigApp != null) {
      _selectedGigApp = newGigApp;
    }

    _syncLegs();
    if (state == TrackingState.idle) _controlsOpen = false;
  });

  // A trip just ended, by the button or by itself: its miles belong in today's figures.
  final tracking = state != TrackingState.idle;
  if (_wasTracking && !tracking) {
    unawaited(_loadSummary());
    // One General trip by hand does not turn Gig apps mode into General.
    if (_selectedGigApp == 'custom' && context.read<AppState>().workMode == 'gig') {
      setState(() {
        _selectedGigApp = null;
        _selectedIrsPurpose = null;
      });
    }
  }
  _wasTracking = tracking;

  if (autoSwitchDetected) _armSwitchBannerTimer();
}

  /// Keeps the finished legs of the current trip (see [_legs]).
  void _syncLegs() {
    final sessionId = TrackingController.activeSessionId;
    final section = TrackingController.activeSection;
    if (sessionId == null || section == null) {
      _legs = const [];
      _currentLeg = null;
      _legsSession = null;
      _legsSection = null;
      return;
    }
    if (sessionId != _legsSession) {
      _legsSession = sessionId;
      _legs = const [];
      _legsLoaded = false;
      _legsRetryAt = null;
    } else if (section.id != _legsSection) {
      if (_currentLeg != null) _legs = [..._legs, _currentLeg!];
      _legsLoaded = false;
      _legsRetryAt = null;
    }
    _legsSection = section.id;
    _currentLeg = (
      app: section.gigApp,
      miles: TrackingController.activeDistance,
      time: TrackingController.elapsedSectionDuration,
      purpose: section.gigApp == 'custom' ? section.irsPurpose : 'business',
    );
    if (!_legsLoaded && !_legsLoading && (_legsRetryAt == null || DateTime.now().isAfter(_legsRetryAt!))) {
      unawaited(_loadLegs(sessionId, section.id));
    }
  }

  Future<void> _loadLegs(String sessionId, String sectionId) async {
    _legsLoading = true;
    try {
      final legs = await DashboardSummary.finishedLegs(sessionId);
      if (!mounted || _legsSession != sessionId || _legsSection != sectionId) return;
      setState(() {
        _legs = [
          for (final l in legs)
            if (l.id != sectionId)
              (
                app: l.gigApp,
                miles: l.totalMiles,
                time: Duration(seconds: l.effectiveDurationSeconds),
                purpose: l.gigApp == 'custom' ? l.irsPurpose : 'business',
              ),
        ];
        _legsLoaded = true;
      });
    } catch (e) {
      debugPrint('[Dashboard] trip legs not read: $e');
      _legsRetryAt = DateTime.now().add(const Duration(seconds: 30)); // offline: try again
    } finally {
      _legsLoading = false;
    }
  }

  LiveTrip? get _liveTrip {
    final current = _currentLeg;
    if (current == null || TrackingController.currentState == TrackingState.idle) return null;
    final legs = [..._legs, current];
    final known = legs.fold<double>(0, (a, l) => a + l.miles);
    final now = DateTime.now();
    return LiveTrip(
      legs: milesPerApp([for (final l in legs) AppMiles(l.app, l.miles)]),
      currentApp: current.app,
      // Until the earlier legs are read (no signal), the phone's own total.
      miles: _legsLoaded || known > TrackingController.tripDistance ? known : TrackingController.tripDistance,
      elapsed: legs.fold(Duration.zero, (a, l) => a + l.time),
      deduction: legs.fold<double>(0, (a, l) => a + l.miles * ratePerMileCentsForPurpose(l.purpose, now)) / 100,
      paused: TrackingController.isPaused,
    );
  }

  // BUG FIX (irs_purpose): único punto que maneja selección de gig app,
  // tanto para apps normales (GigAppSelector.onAppSelected, sin purpose)
  // como para Custom/Truck (GigAppSelector.onCustomSelected, con purpose)
  // — evita tener dos copias de la lógica de switch-banner/switchSection.
  // irsPurpose solo aplica cuando appId == 'custom'; TrackingController ya
  // lo descarta server-side para cualquier otro gig_app (ver
  // startNewSection y el RPC switch_gig_app_section), así que no hace
  // falta filtrarlo acá también.
  // BUG FIX (pedido explícito, hallazgo secundario): antes esto actualizaba
  // _selectedGigApp y mostraba el banner "SWITCHED" de inmediato, ANTES de
  // saber si TrackingController.switchSection() (el RPC real) tuvo éxito
  // -- era fire-and-forget. Si el RPC fallaba (red, RLS), el banner ya
  // había mentido "SWITCHED" durante los 3 segundos completos, y el
  // estado real solo se autocorregía en el siguiente tick del timer de 1s
  // (_syncTrackingUiState). Ahora, para el caso con tracking corriendo
  // (el único donde de verdad hay un RPC de por medio), se espera la
  // confirmación real antes de tocar cualquier estado optimista.
  Future<void> _handleAppSelection(String appId, {String? irsPurpose}) async {
    if (_selectedGigApp == appId) return;

    final isLiveSwitch = TrackingController.currentState == TrackingState.running &&
        TrackingController.activeSessionId != null &&
        TrackingController.activeSection != null;

    if (!isLiveSwitch) {
      // Idle (o pausado, aunque un tap en pausa ya se bloquea antes de
      // llegar acá -- ver GigAppSelector.isPaused): pura selección local,
      // no hay ningún RPC que confirmar.
      setState(() {
        _selectedGigApp     = appId;
        _selectedIrsPurpose = irsPurpose;
      });
      return;
    }

    final previousGigApp = _selectedGigApp;
    final success = await TrackingController.switchSection(appId, irsPurpose: irsPurpose);
    if (!mounted) return;

    if (success) {
      setState(() {
        _switchingFrom      = previousGigApp;
        _switchingTo        = appId;
        _showSwitchBanner   = true;
        _selectedGigApp     = appId;
        _selectedIrsPurpose = irsPurpose;
      });
      _armSwitchBannerTimer();
    } else {
      // _selectedGigApp NUNCA se toca acá -- sigue reflejando la app que
      // TrackingController de verdad sigue trackeando.
      final appState = Provider.of<AppState>(context, listen: false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            appState.tr('switch_activity_failed'),
          ),
          backgroundColor: Colors.red.shade700,
        ),
      );
    }
  }

  void _armSwitchBannerTimer() {
    _switchBannerTimer?.cancel();
    _switchBannerTimer = Timer(const Duration(seconds: 3), () {
      if (mounted) setState(() => _showSwitchBanner = false);
    });
  }

  Widget _buildSwitchAppBanner() {
    if (!_showSwitchBanner) return const SizedBox.shrink();
    final appState = Provider.of<AppState>(context, listen: false);

    return AnimatedOpacity(
      duration: const Duration(milliseconds: 500),
      opacity: _showSwitchBanner ? 1.0 : 0.0,
      child: Container(
        margin: const EdgeInsets.only(bottom: 16),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        decoration: BoxDecoration(
          color: const Color(0xFF2E281F),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(_switchingFrom == null ? '' : appLabel(appState, _switchingFrom!),
                style: const TextStyle(color: Colors.white70, fontWeight: FontWeight.bold)),
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 10),
              child: Icon(Icons.swap_horiz, color: Colors.blueAccent),
            ),
            Text(_switchingTo == null ? '' : appLabel(appState, _switchingTo!),
                style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
            const SizedBox(width: 10),
            Text(appState.tr('switched_label'),
                style: const TextStyle(color: Color(0xFF4ADE80), fontSize: 10, fontWeight: FontWeight.w900)),
          ],
        ),
      ),
    );
  }

  // BUG FIX (pedido explícito): saludo del AppBar, hora local del
  // dispositivo (misma fuente que ya usa RECENT TRIPS para el corte de
  // medianoche, no UTC). firstName puede ser null (perfil sin nombre
  // cargado) -- en ese caso el saludo se muestra solo, sin nombre vacío.
  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _uiTimer?.cancel();
    _switchBannerTimer?.cancel();
    _autoFlashTimer?.cancel();
    TrackingController.autoFlashEvent.removeListener(_onAutoFlashEvent);
    TrackingController.segmentDiscarded.removeListener(_onSegmentDiscarded);
    ProductTour.replayRequested.removeListener(_onTourReplay);
    _tourScope.unregister();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) async {
    if (state != AppLifecycleState.resumed) return;
    try {
      final permissionsOk = await PermissionRecoveryService.hasCriticalPermissions();
      if (!permissionsOk && mounted) {
        // Limitado a propósito: esto salta en CADA vuelta a la app, no
        // porque el usuario haya pedido nada. Ver
        // showRecoveryDialogThrottled. Las comprobaciones al iniciar viaje
        // o al armar auto-detect siguen siendo inmediatas y sin límite.
        await PermissionRecoveryService.showRecoveryDialogThrottled(context);
      }
      unawaited(PermissionReportService.reportIfNeeded());
      await _loadActiveVehicle();
      unawaited(_loadSummary()); // a new day, or a trip that ended in the background
      _syncTrackingUiState();
      _askPurposeIfNeeded();
      _armDetection();
    } catch (e) {
      debugPrint("[ControlMiles Permission Check Error] $e");
    }
  }

  /// General mode: a trip the phone started and closed still needs its purpose.
  void _askPurposeIfNeeded() {
    if (!mounted || TrackingController.currentState != TrackingState.idle) return;
    unawaited(PurposePrompt.askIfPending(context));
  }

  /// A trip cannot record without location, so the Start button asks for it
  /// first (see PermissionGate) instead of starting something that fails.
  Future<bool> _ensureStartPermissions(AppState appState) => PermissionGate.ensure(context);

  /// Simple mode: this month's personal trips already reached the limit (same count
  /// as fn_enforce_trial_or_subscription). Any doubt lets the trip go; the server decides.
  Future<bool> _simpleModeLimitReached(AppState appState) async {
    final user = Supabase.instance.client.auth.currentUser;
    if (user == null) return false;
    try {
      final since = SimpleMode.tripCountSince(
        accountCreatedAt: appState.accountCreatedAt,
        now: DateTime.now(),
      );
      final rows = await Supabase.instance.client
          .from('sessions')
          .select('id')
          .eq('user_id', user.id)
          .isFilter('organization_id', null)
          .gte('start_time', since.toIso8601String())
          .limit(SimpleMode.monthlyTrips);
      return (rows as List).length >= SimpleMode.monthlyTrips;
    } catch (_) {
      return false;
    }
  }

  Future<void> _initDashboard() async {
    setState(() => loading = true);
    final openedAt = DateTime.now();
    // At the same time (they used to run one after the other): none depends on
    // another, and each is a separate server request.
    await Future.wait<void>([
      TrackingController.initializeOrRecover(),
      _loadSummary(),
    ]);
    // How long the dashboard's own data took, from the moment it opened: the old
    // 'dashboard ready' mark counted from the start of the process, so a process
    // that woke in the background and was opened minutes later read 400-1500 s.
    final loadedMs = DateTime.now().difference(openedAt).inMilliseconds;
    // Started / Basic: how do you work? Asked once, before the tour starts.
    if (mounted && context.read<AppState>().needsWorkTypeChoice) {
      await Navigator.push<bool>(context, MaterialPageRoute(builder: (_) => const WorkTypeScreen()));
    }
    if (mounted) {
      _syncTrackingUiState();
      setState(() => loading = false);
    }
    unawaited(DiagLog.add('dashboard', {'data_loaded_ms': loadedMs}));
    // Addresses of recent trips that still have none (offline when they closed).
    unawaited(TripAddressService.backfillRecent());
    _askPurposeIfNeeded();
    _armDetection();
    // The update notice is no longer a dialog here: it is the full-screen UpdateGate
    // (widgets/update_gate.dart), which cannot be skipped.
    if (mounted && UpdateGuard.updatedThisLaunch) unawaited(_checkPermissionsAfterUpdate());
  }

  /// First start of a new build (2026-11-24): Android can reset a permission when it
  /// replaces the app, and the passive reminder is quiet for 24 hours. Check now, say
  /// so once, and write what was found to the diagnostic log.
  Future<void> _checkPermissionsAfterUpdate() async {
    try {
      final ok = await PermissionRecoveryService.hasCriticalPermissions();
      unawaited(DiagLog.add('permissions after update', {'critical_ok': ok}));
      if (!ok && mounted) {
        await PermissionRecoveryService.showRecoveryDialogThrottled(context, afterUpdate: true);
      }
    } catch (e) {
      debugPrint('[Dashboard] permission check after update failed: $e');
    }
  }

  /// Premium: automatic detection stays on by itself (no button).
  void _armDetection() {
    if (!mounted) return;
    unawaited(AutoTripDetectionService.ensureArmed(context, context.read<AppState>()));
  }

  Future<void> _loadSummary() async {
    final period = context.read<AppState>().headerMilesPeriod;
    _summaryPeriod = period;
    try {
      final summary = await DashboardSummary.load(period);
      if (mounted && period == _summaryPeriod) setState(() => _summary = summary);
    } catch (e) {
      debugPrint('[Dashboard] figures not read: $e');
    }
  }

  Future<void> _loadActiveVehicle() async {
    try {
      final user = _supabase.auth.currentUser;
      if (user == null) {
        if (mounted) setState(() { _activeVehicle = null; _vehicleLoading = false; });
        return;
      }
      // BUG FIX: antes tomaba "el más reciente creado" como proxy de
      // "activo" (vehicles.is_active/is_primary existían en la DB pero
      // nadie los leía ni escribía). Ahora usa el flag real, gestionado
      // desde Profile vía VehicleService.
      //
      // Fleet Phase 3: para un fleet_driver, "el vehículo activo" es el que
      // su admin le asignó, no uno propio -- getActiveOrAssignedVehicle()
      // es el único punto de esta rama (ver su comentario en
      // VehicleService), el mismo que usa tracking_controller.dart al
      // arrancar un viaje.
      final vehicle = await _vehicleService.getActiveOrAssignedVehicle(
        user.id,
        organizationId: null,
      );
      if (!mounted) return;
      setState(() {
        _activeVehicle = vehicle;
        _vehicleLoading = false;
      });
    } catch (e) {
      if (mounted) setState(() => _vehicleLoading = false);
    }
  }

  // ── actions ─────────────────────────────────────────────────────────────

  /// Opens a page and, back here, reads the figures again: trips may have changed.
  Future<void> _open(String route) async {
    await Navigator.pushNamed(context, route);
    if (mounted) unawaited(_loadSummary());
  }

  Future<void> _openMenu() async {
    await Navigator.push(
      context,
      MaterialPageRoute(fullscreenDialog: true, builder: (_) => const AppMenuScreen()),
    );
    if (!mounted) return;
    unawaited(_loadSummary());
    unawaited(_loadActiveVehicle());
  }

  Future<void> _goToVehicleProfile() async {
    await Navigator.pushNamed(context, AppRoutes.vehicle);
    if (mounted) _loadActiveVehicle();
  }

  void _openLiveRoute() =>
      Navigator.push(context, MaterialPageRoute(builder: (_) => const TripRouteMapScreen()));

  /// The gig apps (and, while waiting, General or Gig apps): which one the next trip, or
  /// the rest of this one, is for.
  Future<void> _openAppSheet() async {
    if (TrackingController.isPaused) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(context.read<AppState>().tr('resume_to_switch_app'))),
      );
      return;
    }
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheet) {
        final appState = sheet.watch<AppState>();
        void pick(String app, [String? purpose]) {
          Navigator.pop(sheet);
          _handleAppSelection(app, irsPurpose: purpose);
        }

        return SafeArea(
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                // With automatic trips (Basic or Premium); Simple mode does not show it.
                if (appState.hasPlan && TrackingController.currentState == TrackingState.idle) ...[
                  const Gutter(child: WorkModeBar()),
                  const SizedBox(height: 12),
                ],
                GigAppSelector(
                  selectedGigApp: _tripApp(appState),
                  activeGigApp: TrackingController.currentGigApp,
                  onAppSelected: pick,
                  onCustomSelected: pick,
                ),
                const SizedBox(height: 12),
              ],
            ),
          ),
        );
      },
    );
  }

  /// The app a trip started by hand is for. Someone who works in General mode has only
  /// one answer, so it is not asked; what the trip was for is asked when it ends.
  ///
  /// What was picked (or recorded) in one way of working does not follow the driver into
  /// the other: after a General trip the button went on saying General in Gig apps mode,
  /// and Start would have made one more General trip.
  String? _tripApp(AppState s) {
    final mode = s.workMode;
    if (_modeOfSelection != mode) {
      if (TrackingController.currentState == TrackingState.idle) {
        _selectedGigApp = null;
        _selectedIrsPurpose = null;
      }
      _modeOfSelection = mode;
    }
    return _selectedGigApp ?? (mode == 'general' ? 'custom' : null);
  }

  /// Before a trip starts by hand. False stops it, after saying why.
  Future<bool> _canStartTrip(AppState appState) async {
    // One phone at a time: when another one is in use its screen (ActiveDeviceGate)
    // comes up by itself.
    final device = await ActiveDeviceService.check();
    if (device != null && !device.active) return false;
    if (device != null && device.tripElsewhere) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(appState.tr('other_device_trip'))));
      }
      return false;
    }
    // Simple mode (2026-12-05): Start always works without a plan, up to
    // SimpleMode.monthlyTrips trips a month; past that a dialog points to the plans. The
    // server enforces the same limit (SIMPLE_MODE_TRIP_LIMIT); this only says it before.
    if (appState.isSimpleMode && await _simpleModeLimitReached(appState)) {
      if (!mounted) return false;
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(appState.tr('simple_mode_trip_limit_title')),
          content: Text(appState.tr('simple_mode_trip_limit_body')),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(appState.tr('cancel')),
            ),
            FilledButton(
              onPressed: () {
                Navigator.pop(ctx);
                Navigator.pushNamed(context, AppRoutes.subscription);
              },
              child: Text(appState.tr('upgrade_plan')),
            ),
          ],
        ),
      );
      return false;
    }
    return _ensureStartPermissions(appState);
  }

  // ── build ───────────────────────────────────────────────────────────────

  static const _tourTotal = 7;

  Widget _tourSpot(AppState s, DashboardSpot spot, Widget child) {
    final general = s.workMode == 'general';
    final (key, step, title, body, radius) = switch (spot) {
      DashboardSpot.vehicle => (_tVehicle, 1, 'ptour_vehicle_title', 'ptour_vehicle_body', 30.0),
      DashboardSpot.ring => (
          _tStart,
          2,
          s.hasPlan && s.autoDetectEnabled ? 'ptour_auto_title' : 'ptour_start_title',
          s.hasPlan ? (s.autoDetectEnabled ? 'ptour_start_body_auto' : 'ptour_start_body') : 'ptour_start_body_basic',
          200.0
        ),
      DashboardSpot.app => (
          _tApps,
          3,
          general ? 'ptour_general_title' : 'ptour_apps_title',
          general ? (s.hasPlan ? 'ptour_general_body' : 'ptour_general_body_basic') : 'ptour_apps_body',
          30.0
        ),
    };
    return TourTarget(
      showcaseKey: key,
      scope: _tour,
      step: step,
      total: _tourTotal,
      titleKey: title,
      bodyKey: body,
      radius: BorderRadius.circular(radius),
      child: child,
    );
  }

  Widget _barSpot(GlobalKey key, int fromEnd, String title, String body, Widget child) => TourTarget(
        showcaseKey: key,
        scope: _tour,
        step: _tourTotal - fromEnd,
        total: _tourTotal,
        titleKey: title,
        bodyKey: body,
        child: child,
      );

  Widget _buildBottomBar(AppState s) => DashboardBottomBar(
        items: [
          DashboardBarItem(
            icon: Icons.route_rounded,
            label: s.tr('trips_stat_trips'),
            onTap: () => _open(AppRoutes.history),
            wrap: (child) => _barSpot(
              _tBottom,
              2,
              'history',
              'ptour_bottom_body',
              TourTarget(
                showcaseKey: _tFirstTrip,
                scope: _tour,
                step: 1,
                total: 1,
                titleKey: 'ptour_first_trip_title',
                bodyKey: 'ptour_first_trip_body',
                child: child,
              ),
            ),
          ),
          DashboardBarItem(
            icon: Icons.description_outlined,
            label: s.tr('reports'),
            onTap: () => _open(AppRoutes.reports),
            wrap: (child) => _barSpot(_tReports, 1, 'reports', 'ptour_reports_body', child),
          ),
          DashboardBarItem(
            icon: Icons.menu_rounded,
            label: s.tr('ptour_menu_title'),
            onTap: _openMenu,
            wrap: (child) => _barSpot(_tMenu, 0, 'ptour_menu_title', 'ptour_menu_body', child),
          ),
        ],
      );

  @override
  Widget build(BuildContext context) {
    final appState = Provider.of<AppState>(context);

    if (loading) return BrandSplash(tagline: appState.tr('splash_tagline'));
    if (!_tourChecked && !_vehicleLoading) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _maybeStartTour());
    }
    if (_summaryPeriod != null && _summaryPeriod != appState.headerMilesPeriod) {
      _summaryPeriod = appState.headerMilesPeriod;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _loadSummary();
      });
    }

    final live = _liveTrip;
    final showControls =
        live == null || live.paused || appState.showTripControls || _controlsOpen;
    final detection = !appState.hasPlan || GpsWatchdog.issue.value != GpsIssue.none
        ? DetectionLine.hidden
        : appState.autoDetectEnabled
            ? DetectionLine.on
            : DetectionLine.off;

    return Scaffold(
      bottomNavigationBar: _buildBottomBar(appState),
      // The greeting by the time of day; the menu is in the bar below (owner's decision,
      // 2026-12-15).
      appBar: DashboardHeader(
        moment: GreetingMoment.of(DateTime.now()),
        name: (appState.firstName ?? '').trim().isEmpty ? null : appState.firstName!.trim(),
        miles: _summary?.periodMiles,
        period: _summary?.period ?? appState.headerMilesPeriod,
        milesSpot: (child) => _barSpot(_tMiles, 3, 'ptour_miles_title', 'ptour_miles_body', child),
      ),
      body: RefreshIndicator(
        onRefresh: () async {
          await _initDashboard();
          await _loadActiveVehicle();
        },
        // One screen, no scrolling; the scroll view is for pulling down to refresh and for
        // what cannot fit (a small phone with large text and a notice).
        child: CustomScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          slivers: [
            SliverFillRemaining(
              hasScrollBody: false,
              child: DashboardHome(
                summary: _summary,
                live: live,
                vehicleName: _activeVehicle?.displayName,
                vehicleLoading: _vehicleLoading,
                onVehicle: _goToVehicleProfile,
                detection: detection,
                detectedApp: AutoTripDetectionService.instance.lastDetectedGigAppId,
                onDetection: () => detection == DetectionLine.off ? _open(AppRoutes.accountTracking) : _openAppSheet(),
                // A tap on the clock shows Pause and End when they are not always there.
                onClock: live == null || live.paused || appState.showTripControls
                    ? null
                    : () => setState(() => _controlsOpen = !_controlsOpen),
                controlsOpen: _controlsOpen,
                controls: !showControls
                    ? null
                    : TrackingActionButton(
                        key: _controlsKey,
                        buttonsOnly: true,
                        selectedGigApp: _tripApp(appState),
                        selectedIrsPurpose: _selectedIrsPurpose,
                        onNeedsApp: _openAppSheet,
                        onTripEnded: () {
                          // Again after the purpose was chosen: it changes the deduction.
                          _loadSummary();
                          _maybeFirstTripTip();
                        },
                        // No cannotStartMessage on purpose: _canStartTrip already says why.
                        canStart: () => _canStartTrip(appState),
                      ),
                selectedApp: _tripApp(appState),
                onChangeApp: _openAppSheet,
                onDeduction: () => showDeductionNote(context),
                onLiveRoute: _openLiveRoute,
                notices: [
                  if (_showSwitchBanner) Center(child: _buildSwitchAppBanner()),
                  const GpsIssueBanner(),
                ],
                flash: _autoFlashColor,
                spot: (spot, child) => _tourSpot(appState, spot, child),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
