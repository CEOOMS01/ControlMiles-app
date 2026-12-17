import 'dart:async';
// Olympus Mont Systems LLC - ControlMiles
// lib/tracking/tracking_controller.dart
// VERSIÓN ALINEADA CON BASE DE DATOS v3 + SessionSection limpio

import 'dart:math';
import 'package:flutter/material.dart';
import 'package:geolocator/geolocator.dart' as geo;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';

import '../logic/trip_minimum.dart';
import '../models/session_section.dart';
import '../services/audit_service.dart';
import '../services/cgc_governance_service.dart';
import '../services/local_storage_service.dart';
import '../services/vehicle_service.dart';
import 'run_segment_anchor.dart';
import '../services/odometer_capture_service.dart';
import '../screens/odometer_capture_screen.dart';
import 'antifraud_engine.dart';
import 'driver_safety_monitor.dart';
import '../services/speed_limit_service.dart';
import '../services/trip_address_service.dart';
import 'background_gps_service.dart';
import 'first_trip.dart';
import 'gps_watchdog.dart';
import 'drive_wake.dart';
import '../services/active_device_service.dart';
import '../services/diag_log.dart';
import 'route_recorder.dart';
import 'trip_inactivity.dart';
import 'single_flight.dart';
import 'trip_start_point.dart';

enum TrackingState { idle, running, paused }

class TrackingController {
  // ============================================================
  // ESTADO GLOBAL
  // ============================================================
  static SessionSection? activeSection;
  static String? activeSessionId;
  static TrackingState currentState = TrackingState.idle;
  static String? currentGigApp;

  // When the location engine last delivered ANY point (accepted or rejected by the antifraud
  // check): proof the phone is receiving a position. GpsWatchdog reads it to tell "no signal"
  // from a parked vehicle.
  static DateTime? lastGpsTickAt;

  // Fleet Phase 5: live map. SessionSection has no organizationId field
  // (the DB row does, the model never grew one -- see startTripFlow's own
  // comment on organizationId), so these two are kept the same way
  // activeSessionId/currentGigApp already are: plain static state set once
  // at trip start, not derived from a model each tick.
  static String? activeVehicleId;
  static String? activeOrganizationId;

  // Driver's own live position, for DriverOperationsScreen's real-time
  // self-map -- fed from the SAME antifraud-validated GPS ticks already
  // driving the trip (see processGpsTick below), not a second independent
  // location listener. A plain record instead of latlong2's LatLng so this
  // core tracking file doesn't need a map-package dependency just to hold
  // two doubles.
  static final ValueNotifier<({double lat, double lng})?> livePosition =
      ValueNotifier(null);

  // Route of the ACTIVE trip (2026-10-01, explicit user request: expand the
  // dashboard map to see the trip's route). Same antifraud-validated ticks
  // as livePosition, appended in processGpsTick and cleared in _resetState.
  // In memory only -- after an app restart mid-trip it starts over from the
  // next tick (the trip's miles are unaffected).
  static final ValueNotifier<List<({double lat, double lng})>> liveRoute =
      ValueNotifier(const []);

  // Auto-detect start/stop flash (explicit user request, 2026-09-08): a
  // transient in-app visual cue distinct from the existing OS notification
  // (showAutoTripStartedNotification) -- blue flash the instant auto-detect
  // starts a trip, red flash when that SAME auto-started trip's tracking
  // ends (however it ends -- today that's always the manual End button,
  // auto-detect never auto-ends by design). DashboardScreen listens and
  // resets the value to null after playing the animation, same one-shot
  // "consume and clear" pattern as a SnackBar queue.
  static final ValueNotifier<String?> autoFlashEvent = ValueNotifier(null);

  // Tags the CURRENT trip as started by auto-detect vs the manual Dashboard
  // button, purely so stopTracking() knows whether to fire the red flash --
  // not persisted to DB, lifecycle mirrors currentGigApp (set in
  // startTripFlow, cleared in _resetState).
  static bool startedViaAutoDetect = false;

  // NEW RULE (user, 2026-09-29): a trip with no tracked miles is not kept.
  // The DB enforces it (trigger trg_discard_zero_mile_trip deletes a
  // session closed with < 0.05 mi, cascading its sections, breadcrumbs and
  // per-trip audit chain); this mirrors the same threshold so the End Trip
  // flow can tell the driver why the trip is not in their history.
  static const double minTrackedMiles = 0.05;

  // A whole trip under one mile is not saved either (2026-11-07, explicit decision; the
  // DB deletes it the same way). Since 2026-11-25 a trip tied to a gig app from start to
  // end is kept from half a mile, General keeps one mile: see TripMinimum. minTrackedMiles
  // stays the rule for one segment of a longer trip, so a short leg between two gig apps
  // keeps its own miles.

  /// True when the last successful stopTracking() closed a trip with no
  /// tracked miles, which the DB then discarded.
  static bool lastStopDiscarded = false;

  /// When [lastStopDiscarded]: the trip was a gig-app one (so the half-mile rule applied).
  static bool lastStopDiscardedWasGig = false;

  /// When the last trip closed (null before the first one this run). Automatic
  /// start waits a few minutes after it so a trip the driver just ended does
  /// not restart while the car is still rolling.
  static DateTime? lastStopAt;

  static double _lastLoggedStopMiles = 0;
  /// The General trip the last successful stop closed (null when it was
  /// discarded or was a gig-app trip).
  static String? lastClosedGeneralSectionId;

  // Same rule per segment (explicit user request, 2026-10-01): a segment
  // that ends with < minTrackedMiles -- at a switch (manual or Automatic
  // Detection, both call switchSection) or as the last segment at End
  // Trip -- is removed from the trip by the DB (switch_gig_app_section /
  // fn_fold_empty_trip_sections). Carries that segment's gig app so the
  // Dashboard shows the same "no miles, not saved" notice; consumed and
  // reset to null by the listener.
  static final ValueNotifier<String?> segmentDiscarded = ValueNotifier(null);

  static DateTime _lastDbUpdateTime = DateTime.now();
  static DateTime _lastAuditLogTime = DateTime.now();
  static DateTime _lastLocationUpdateTime = DateTime.now();

  // Live-map heartbeat (found live 2026-09-30: a fleet trip started with
  // the phone standing still never appeared on the admin's map -- the
  // location was only sent from _smartSync, i.e. on a GPS tick, and the
  // 10 m distance filter produces no ticks while stopped). Sends the
  // position right when a fleet trip starts and then every 60 s when no
  // tick has updated it. Only vehicles.last_* is touched -- never
  // breadcrumbs, whose gaps are how idling is measured.
  static Timer? _liveHeartbeat;
  static DateTime _lastBreadcrumbTime = DateTime.now();

  static double _totalSectionMiles = 0.0;
  static double _totalSessionMiles = 0.0;

  // CGC Core governance sealing (see cgc_governance_service.dart): cheap
  // per-trip aggregates of the antifraud engine's own per-tick verdicts,
  // sent as diagnostic signal alongside the trip's mileage when the trip
  // is sealed at stopTracking(). Same static-field-reset-in-_resetState
  // pattern as _totalSessionMiles above, not a new architecture.
  static int _totalGpsTicks = 0;
  static int _rejectedGpsTicks = 0;
  static double _minDrivingSignatureScore = 1.0;

  // BUG FIX #2 (pausa no sobrevive reinicio): el diseño anterior
  // (_pauseStartedAt + _accumulatedPausedSeconds, un contador que solo
  // sabía "cuánto se ha pausado" en memoria) no tenía forma de
  // reconstruirse tras un reinicio real de la app — esos dos campos static
  // volvían a sus valores por defecto en un isolate nuevo, y cualquier
  // pausa anterior al reinicio se volvía a contar como manejo activo.
  //
  // Nuevo modelo: activeSection.totalDurationSeconds es la duración activa
  // "confirmada" — se banca (persiste) en cada pausa/resume/cierre de
  // sección. _runSegmentStartedAt marca cuándo arrancó el tramo de manejo
  // activo actual. elapsedSectionDuration = base confirmada + tiempo vivo
  // desde _runSegmentStartedAt. Al recuperar el estado (reinicio real,
  // headless, lo que sea), _runSegmentStartedAt se resetea a "ahora" — no
  // hace falta reconstruir ninguna pausa histórica, porque la base ya
  // persistida (en DB o en el checkpoint local) ya la tiene descontada.
  static DateTime? _runSegmentStartedAt;

  // ============================================================
  // GETTERS
  // ============================================================
  static double get activeDistance => _totalSectionMiles;

  /// The whole trip, earlier apps included (never less than the current app's miles).
  static double get tripDistance =>
      _totalSessionMiles > _totalSectionMiles ? _totalSessionMiles : _totalSectionMiles;
  static bool get isPaused => currentState == TrackingState.paused;
  static bool get isRunning => currentState == TrackingState.running;

  /// Tiempo transcurrido de la sección actual (se DETIENE correctamente al pausar)
  ///
  /// = base confirmada (activeSection.totalDurationSeconds, banca lo ya
  /// manejado hasta la última pausa/resume/recuperación) + tiempo corrido
  /// desde que arrancó el tramo activo actual (_runSegmentStartedAt).
  static Duration get elapsedSectionDuration {
    if (activeSection == null) return Duration.zero;

    final base = Duration(seconds: activeSection!.totalDurationSeconds ?? 0);

    if (currentState != TrackingState.running || _runSegmentStartedAt == null) {
      return base;
    }

    final liveElapsed = DateTime.now().difference(_runSegmentStartedAt!);
    final total = base + liveElapsed;
    return total.isNegative ? Duration.zero : total;
  }

  // ============================================================
  // RESET ESTADO
  // ============================================================
  static void _resetState() {
    activeSessionId = null;
    activeSection = null;
    currentGigApp = null;
    activeVehicleId = null;
    activeOrganizationId = null;
    currentState = TrackingState.idle;
    _totalSectionMiles = 0.0;
    _totalSessionMiles = 0.0;
    _totalGpsTicks = 0;
    _rejectedGpsTicks = 0;
    _minDrivingSignatureScore = 1.0;
    _runSegmentStartedAt = null;
    _offGap = null;
    _activeSyncPending = false;
    livePosition.value = null;
    liveRoute.value = const [];
    _liveHeartbeat?.cancel();
    _liveHeartbeat = null;
    startedViaAutoDetect = false;
    TripInactivity.clear();
    AntifraudEngine.reset();
    DriverSafetyMonitor.reset();
    LocalStorageService.clearAllCheckpoint();
  }

  // ============================================================
  // START TRIP FLOW (Flujo principal desde botón)
  // ============================================================
  static bool _starting = false;

  /// One start at a time (2026-11-04): a real phone created two trips 0.9 s
  /// apart, and the second one wiped the first one's state, leaving a trip
  /// open on the server. Anything that arrives while a start is running is
  /// ignored.
  static Future<void> startTripFlow({
    required BuildContext? context,
    required String gigApp,
    String? irsPurpose,
    String? organizationId,
    String? shiftBlockId,
    String? preSelectedVehicleId,
    bool startedAutomatically = false,
  }) async {
    if (_starting || currentState != TrackingState.idle) return;
    _starting = true;
    try {
      await _startTripFlowImpl(
        context: context,
        gigApp: gigApp,
        irsPurpose: irsPurpose,
        organizationId: organizationId,
        shiftBlockId: shiftBlockId,
        preSelectedVehicleId: preSelectedVehicleId,
        startedAutomatically: startedAutomatically,
      );
    } finally {
      _starting = false;
    }
  }

  static Future<void> _startTripFlowImpl({
    required BuildContext? context,
    required String gigApp,
    String? irsPurpose,
    // Fleet Phase 3: null for a Gig trip. When the caller is a fleet_driver,
    // this is AppState.defaultOrgId -- written onto sessions/session_sections
    // so sessions_select/sections_select RLS (is_org_member(organization_id),
    // built in Phase 1) actually has something to match against. Before this,
    // NOTHING ever wrote organization_id on a real trip -- the org-visibility
    // policy existed but a fleet admin would never have seen a single driver
    // trip through it, since the column was always null regardless of who
    // was driving.
    String? organizationId,
    // Hourly class (fleet shift block, 2026-09-29): the class this trip
    // belongs to. Already started server-side (start_shift_block); the
    // insert trigger tr_sessions_link_shift_block ties the two together.
    String? shiftBlockId,
    // Fleet Sprint 4 (open/rotating vehicle assignment, 2026-09-09): only
    // meaningful alongside organizationId, when that org's
    // vehicle_assignment_mode is 'open' -- the driver picked this vehicle
    // themselves via FleetVehiclePickerScreen just before calling this.
    // null in 'fixed' mode (the existing assigned_driver_id lookup keeps
    // deciding it, unchanged) and always null for Gig.
    String? preSelectedVehicleId,
    // True when the phone started this trip by itself (Premium automatic trips); false
    // for the Start button. It only labels the trip: the odometer photo is the same
    // for both, one per cycle of the vehicle.
    bool startedAutomatically = false,
    bool retried = false,
  }) async {
    if (currentState != TrackingState.idle) return;

    final user = Supabase.instance.client.auth.currentUser;
    if (user == null) return;

    final sessionId = const Uuid().v4();
    var sessionCreated = false;
    try {
      currentGigApp = gigApp;
      startedViaAutoDetect = startedAutomatically;

      // BUG FIX: sessions.vehicle_id existía en la DB pero ningún código lo
      // escribía (0 de 7 sesiones reales lo tenían seteado) — el "vehículo
      // activo" mostrado en Dashboard nunca quedaba asociado al viaje que
      // en verdad se estaba grabando. Se adjunta acá, en el único punto
      // real de creación de sesión. Si el usuario no tiene vehículo activo,
      // el viaje arranca igual con vehicle_id en null (no bloqueante).
      //
      // Fleet Phase 3: getActiveOrAssignedVehicle() es el único punto de la
      // rama Gig/Fleet para "qué vehículo" -- ver su comentario en
      // VehicleService antes de reimplementar esta decisión en otro lado.
      final activeVehicle = await VehicleService().getActiveOrAssignedVehicle(
        user.id,
        organizationId: organizationId,
        preSelectedVehicleId: preSelectedVehicleId,
      );

      // Fleet Phase 5: live map needs these on every GPS tick (see
      // _smartSync) -- set once here, cleared in _resetState(), same
      // lifecycle as activeSessionId/currentGigApp.
      activeVehicleId = activeVehicle?.id;
      activeOrganizationId = organizationId;

      // Crear sesión principal
      try {
        await Supabase.instance.client.from('sessions').insert({
          "id": sessionId,
          "user_id": user.id,
          "vehicle_id": activeVehicle?.id,
          "organization_id": organizationId,
          "shift_block_id": ?shiftBlockId,
          "start_time": DateTime.now().toUtc().toIso8601String(),
          "session_status": "active",
          "is_closed": false,
          "total_miles": 0.0,
          "date_key": DateTime.now().toIso8601String().split('T')[0],
          // Simple mode refuses trips the phone starts by itself (AUTOMATIC_TRIPS_PREMIUM).
          "started_automatically": startedAutomatically,
        });
      } on PostgrestException catch (e) {
        if (e.code != '23505') rethrow;
        // Another engine got there first (uq_sessions_one_open_personal_trip): that
        // trip is the real one, so its GPS and saved checkpoint stay untouched. Give
        // it a moment to save its section, then join it.
        DiagLog.add('start lost to another engine', {'app': gigApp});
        currentGigApp = null;
        startedViaAutoDetect = false;
        activeVehicleId = null;
        activeOrganizationId = null;
        await Future<void>.delayed(const Duration(seconds: 2));
        await _recoverActiveState(startGps: false);
        // Nothing to join: it was an interrupted trip, which that recovery just closed.
        if (!retried && currentState == TrackingState.idle) {
          await _startTripFlowImpl(
            context: context != null && context.mounted ? context : null,
            gigApp: gigApp,
            irsPurpose: irsPurpose,
            organizationId: organizationId,
            shiftBlockId: shiftBlockId,
            preSelectedVehicleId: preSelectedVehicleId,
            startedAutomatically: startedAutomatically,
            retried: true,
          );
        }
        return;
      }

      sessionCreated = true;
      activeSessionId = sessionId;
      _startLiveHeartbeat();
      DiagLog.add('trip started', {'session': sessionId.substring(0, 8), 'app': gigApp, 'auto': startedAutomatically});

      // BUG FIX: context llega como parámetro desde el caller (un widget
      // State) y ya pasó por dos await reales (getActiveOrAssignedVehicle +
      // el insert de sessions) antes de este punto -- el widget dueño de
      // ese context pudo haberse desmontado mientras tanto. context.mounted
      // (extension disponible en cualquier BuildContext desde Flutter 3.7,
      // no solo en State) es el guard correcto acá, ya que este método
      // estático no tiene su propio `mounted`.
      if (context != null && !context.mounted) {
        await Supabase.instance.client
            .from("sessions")
            .delete()
            .eq("id", sessionId);
        _resetState();
        return;
      }

      // Odometer checkpoint: the photo-per-trip requirement is gone -- a photo is
      // only needed once per cycle of the vehicle (annual by default; Premium may
      // choose every 15 days or monthly). If the vehicle's current cycle already
      // has a start reading, the trip starts with zero odometer friction.
      final needsWeekStart =
          activeVehicle != null &&
          await OdometerCaptureService().needsCheckpointStartThisWeek(
            activeVehicle.id,
          );

      if (needsWeekStart) {
        // The odometer photo is asked once per cycle of this vehicle (annual for
        // everyone; Premium may pick every 15 days or monthly), never per trip.
        // Automatic trips included: with no screen up they simply do not start
        // until the cycle has its reading (the app asks for it when it opens).
        // Captura obligatoria de odómetro inicial -- solo la primera vez
        // en la semana calendario, no en cada sesión. context.mounted
        // re-checked here (same guard already used above at the sessions
        // insert) -- needsCheckpointStartThisWeek's own await is a new
        // real gap this restructuring introduced.
        if (context == null || !context.mounted) {
          await Supabase.instance.client
              .from("sessions")
              .delete()
              .eq("id", sessionId);
          _resetState();
          return;
        }
        final result = await Navigator.push(
          context,
          MaterialPageRoute(
            builder: (_) => OdometerCaptureScreen(
              sessionId: sessionId,
              isStart: true,
              weeklyCheckpointMode: true,
              vehicleId: activeVehicle.id,
            ),
          ),
        );

        if (result == null || result['success'] != true) {
          await Supabase.instance.client
              .from("sessions")
              .delete()
              .eq("id", sessionId);
          _resetState();
          return;
        }

        // Mirror onto this session's own start_odometer_value/image --
        // report_service.dart still reads per-session columns for its
        // existing display; the weekly RPC itself only wrote to
        // vehicle_odometer_checkpoints, not `sessions`.
        await OdometerCaptureService().applyCarriedForwardStartOdometer(
          sessionId: sessionId,
          odometerValue: (result['odometer_value'] as num).toDouble(),
          odometerImageUrl: result['imageUrl'] as String,
        );
      }
      // else: this week's checkpoint already has a start reading -- no
      // photo, no camera screen, trip starts immediately.

      // Iniciar primera sección
      // BUG FIX (real, reportado por el usuario: "no se puede finalizar los
      // viajes... cuando pausas no se reanuda"): startNewSection() atrapaba
      // su propia excepción del INSERT y solo la logueaba -- este caller
      // nunca chequeaba nada y seguía de largo hasta currentState = running
      // pase lo que pase. Si el INSERT fallaba (red, RLS, lo que sea),
      // quedaba un "viaje fantasma": currentState=running, activeSessionId
      // seteado, pero activeSection=null para siempre. Eso rompía TODO lo
      // que sigue: pauseTracking() "tenía éxito" (currentState pasa a
      // paused) sin pausar nada real porque su bloque de DB solo corre
      // `if (activeSection != null)`; resumeTracking() después SIEMPRE
      // fallaba porque exige activeSection != null -- exactamente "pausas
      // y no se reanuda". Ahora se verifica el resultado real antes de
      // avanzar; si falla, se aborta igual que los demás puntos de fallo
      // de este método (borra la sesión huérfana, resetea el estado, no
      // deja currentState en running sobre una sección que no existe).
      final sectionStarted = await startNewSection(
        sessionId: sessionId,
        gigApp: gigApp,
        irsPurpose: irsPurpose,
        organizationId: organizationId,
      );

      if (!sectionStarted || activeSection == null) {
        await Supabase.instance.client
            .from("sessions")
            .delete()
            .eq("id", sessionId);
        _resetState();
        return;
      }

      // Same "confirm the engine actually started" check as resumeTracking()
      // just above -- same underlying bug class, just on the initial start
      // instead of a resume: without it, a trip could go currentState=running
      // with real session/section rows in DB but zero GPS ticks ever
      // arriving, silently recording no miles for its entire duration.
      final gpsStarted = await BackgroundGpsService.startTracking();
      if (!gpsStarted) {
        _logError(
          'TRIP_START_GPS_ERROR',
          'BackgroundGpsService.startTracking() did not confirm the engine is running',
        );
        // REAL BUG FIX (2026-09-15, reportado en vivo: "toqué tracking, la
        // notificación de tracking activo apareció, pero no se inició nada,
        // no se movió"): si startTracking() lee un `enabled=false` falso
        // negativo justo en el borde de cuándo el motor nativo (Tracelet)
        // realmente terminó de arrancar -- una carrera real entre el
        // método-channel y el foreground service nativo, no descartada --
        // el servicio en primer plano y su notificación ya están vivos del
        // lado nativo aunque Dart haya visto `false`. Sin este stopTracking()
        // acá, ese motor quedaba huérfano corriendo (notificación incluida)
        // mientras la app ya volvía a mostrarse como "sin tracking". No hace
        // daño llamarlo si el motor nunca llegó a arrancar -- stopTracking()
        // ya está diseñado para no lanzar en ese caso.
        await BackgroundGpsService.stopTracking();
        await Supabase.instance.client
            .from("sessions")
            .delete()
            .eq("id", sessionId);
        _resetState();
        return;
      }

      await _saveLocalCheckpoint();

      currentState = TrackingState.running;
      unawaited(TripInactivity.reset());

      _logDebug('TRIP_START_OK', 'Session and section created successfully');
    } catch (e) {
      _logError('TRIP_FLOW_ERROR', e.toString());
      // REAL BUG FIX (mismo hallazgo que arriba): esta rama se alcanza
      // también cuando gpsStarted YA dio true -- BackgroundGpsService.
      // startTracking() confirmó el motor arrancado (notificación real,
      // visible) -- y DESPUÉS algo lanzó (_saveLocalCheckpoint, el
      // recordatorio, lo que sea). _resetState() nunca tocaba el motor de
      // GPS, así que quedaba corriendo huérfano -- notificación de
      // "tracking activo" pegada en la barra mientras currentState ya
      // volvía a idle y el dashboard mostraba "sin viaje". Detenerlo acá,
      // incondicionalmente, es seguro pase lo que pase adentro del try: si
      // nunca llegó a arrancar, stopTracking() no hace nada.
      await BackgroundGpsService.stopTracking();
      // Nothing was recorded: an open trip left behind would block the next start.
      if (sessionCreated) {
        try {
          await Supabase.instance.client.from('sessions').delete().eq('id', sessionId).eq('is_closed', false);
        } catch (e) {
          _logError('TRIP_FLOW_CLEANUP_ERROR', e.toString());
        }
      }
      _resetState();
    }
  }

  // Long enough for the odometer photo a start may ask for, before the first section.
  static const Duration _interruptedStartAfter = Duration(minutes: 15);

  /// An open personal trip nobody is running: every section already ended (it died
  /// between closing the last section and closing the trip), or it never got one.
  /// Only one personal trip can be open, so left alone it would block every new start
  /// until the hourly clean-up reaches it, 12 hours later.
  static bool isInterruptedTrip({
    required List<String> sectionStatuses,
    required DateTime startTime,
    required DateTime now,
  }) {
    if (sectionStatuses.any((s) => s == 'active' || s == 'paused')) return false;
    return sectionStatuses.isNotEmpty || now.difference(startTime) > _interruptedStartAfter;
  }

  /// Closes such a trip. The database keeps its miles when it has at least a mile and
  /// discards it otherwise, the same as any other trip that ends.
  static Future<void> _closeInterruptedTrip(String sessionId) async {
    await Supabase.instance.client
        .from('sessions')
        .update({
          'session_status': 'closed',
          'is_closed': true,
          'end_time': DateTime.now().toUtc().toIso8601String(),
          'end_reason': TripEndReason.interrupted,
        })
        .eq('id', sessionId)
        .eq('is_closed', false);
    DiagLog.add('interrupted trip closed', {'session': sessionId.substring(0, 8)});
  }

  // ============================================================
  // START NEW SECTION (usado por startTripFlow — primera sección del viaje)
  // ============================================================
  // BUG FIX: devolvía Future<void> y se tragaba su propia excepción del
  // INSERT -- el único caller (startTripFlow) nunca podía saber que la
  // sección jamás se creó, y seguía de largo dejando currentState=running
  // con activeSection=null para siempre (ver el comentario largo en
  // startTripFlow, arriba). Ahora devuelve bool: true solo si el INSERT
  // realmente confirmó y activeSection quedó seteado.
  static Future<bool> startNewSection({
    required String sessionId,
    required String gigApp,
    String? irsPurpose,
    String? organizationId,
  }) async {
    // NOTA: switchSection() ya NO llama a startNewSection() — usa el RPC
    // atómico switch_gig_app_section() directamente (ver comentario en
    // switchSection). El único llamador real de startNewSection es
    // startTripFlow(), donde activeSection siempre es null. Este guard
    // queda solo como defensa, no como flujo activo — no duplicar la
    // lógica de cierre-y-creación acá si se agrega otro llamador.
    if (activeSection != null) await endCurrentSection();

    final user = Supabase.instance.client.auth.currentUser;
    if (user == null) return false;

    try {
      final sectionId = const Uuid().v4();
      final now = DateTime.now().toUtc();

      _lastDbUpdateTime = now;
      _lastAuditLogTime = now;

      final response = await Supabase.instance.client
          .from('session_sections')
          .insert({
            'id': sectionId,
            'session_id': sessionId,
            'user_id': user.id,
            'organization_id': organizationId,
            'gig_app': gigApp,
            // IRS Fase 3 (2026-08-28): driving for a named gig platform is
            // unambiguously business use -- tag it as such automatically
            // instead of leaving irs_purpose null. Reuses the exact same
            // category system 'custom' mode's own picker already writes
            // to (IrsPurposeCatalog, gig_app.dart) -- report_service.dart
            // already renders whatever's here, no rendering change needed.
            'irs_purpose': (gigApp == 'custom') ? irsPurpose : 'business',
            'section_status': 'active',
            'total_miles': 0.0,
            'total_duration_seconds': 0,
            'start_time': now.toIso8601String(),
            'start_latitude': null,
            'start_longitude': null,
          })
          .select()
          .single();

      activeSection = SessionSection.fromMap(response);
      _totalSectionMiles = 0.0;
      // Sección nueva: el reloj de manejo activo arranca ahora, base en 0
      // (ya viene así de la fila recién insertada).
      _runSegmentStartedAt = DateTime.now();
      AntifraudEngine.reset();
      DriverSafetyMonitor.reset();

      await _saveLocalCheckpoint();

      await AuditService.logEvent(
        sessionId: sessionId,
        sectionId: sectionId,
        eventType: "SECTION_START",
        payload: {"gig_app": gigApp, "irs_purpose": irsPurpose},
      );

      _logDebug(
        'SECTION_START_OK',
        'Section started → gig_app: $gigApp, irs_purpose: $irsPurpose',
      );
      return true;
    } catch (e) {
      _logError('SECTION_START_ERROR', e.toString());
      activeSection = null;
      return false;
    }
  }

  // ============================================================
  // PAUSE TRACKING
  // ============================================================
  // BUG FIX (pedido explícito, alerta de hallazgos relacionados): antes
  // devolvía Future<void> -- TrackingActionButton detenía el pulso de
  // "tracking activo" sin saber si la pausa de verdad se guardó. Ahora
  // devuelve bool: true solo si el CORE (frenar GPS + actualizar la
  // sección en DB + mover currentState) tuvo éxito. Efectos secundarios
  // (checkpoint local, audit log) van en su propio try/catch, aislados --
  // que fallen esos NO debe reportar "la pausa falló" si el core ya
  // quedó bien guardado (eso sería peor: mostraría "sigue corriendo"
  // sobre un viaje que en realidad ya se pausó bien).
  /// [reason]: who paused it, saved on the segment (sections.pause_reason) and in the
  /// audit trail: [TripPauseReason.manual] (the driver) or what the phone saw.
  /// [automatic]: the phone pauses it (the location went off). Without a connection the
  /// pause still happens on the phone; the server gets the state later.
  /// [keepEngine]: leave the GPS engine on. With the location off it uses nothing, and
  /// carrying on later does not need Android's leave to start it from the background.
  static Future<bool> pauseTracking({
    String reason = TripPauseReason.manual,
    bool automatic = false,
    bool keepEngine = false,
  }) async {
    if (currentState != TrackingState.running) return false;

    try {
      if (!keepEngine) await BackgroundGpsService.stopTracking();

      if (activeSection != null) {
        final elapsedSeconds = elapsedSectionDuration.inSeconds;

        try {
          await Supabase.instance.client
              .from('session_sections')
              .update({
                'section_status': 'paused',
                'pause_reason': reason,
                'total_miles': _totalSectionMiles,
                'total_duration_seconds': elapsedSeconds,
                'end_time': DateTime.now().toUtc().toIso8601String(),
              })
              .eq('id', activeSection!.id);
        } catch (e) {
          if (!automatic) rethrow;
          _logError('PAUSE_SYNC_LATER', e.toString());
        }

        activeSection = activeSection!.copyWith(
          status: 'paused',
          totalDurationSeconds: elapsedSeconds,
          endTime: DateTime.now(),
        );
      }

      currentState = TrackingState.paused;
      TripInactivity.clear();
      // Se apaga el reloj de manejo activo — la duración ya quedó bancada
      // arriba en activeSection.totalDurationSeconds.
      _runSegmentStartedAt = null;
      // The engine's own notice stays up: it must say paused, not recording.
      if (keepEngine) unawaited(BackgroundGpsService.resyncNotification());

      // Efectos secundarios best-effort: si fallan, la pausa YA es real
      // (GPS frenado + DB actualizada + currentState movido arriba), así
      // que no deben tumbar el resultado.
      try {
        await _saveLocalCheckpoint();

        if (activeSessionId != null) {
          await AuditService.logEvent(
            sessionId: activeSessionId!,
            sectionId: activeSection?.id ?? '',
            eventType: "TRACKING_PAUSED",
            payload: {"miles": _totalSectionMiles, "reason": reason},
          );
        }

      } catch (e) {
        _logError('PAUSE_SIDE_EFFECT_ERROR', e.toString());
      }

      _logDebug('PAUSED', 'Tracking paused - Timer stopped');
      return true;
    } catch (e) {
      _logError('PAUSE_ERROR', e.toString());
      return false;
    }
  }

  // ============================================================
  // RESUME TRACKING
  // ============================================================
  // BUG FIX (pedido explícito, alerta de hallazgos relacionados): dos
  // problemas acá. (1) Igual que pauseTracking, devolvía Future<void> --
  // el botón reanudaba la animación de pulso sin confirmar que el resume
  // de verdad tuvo éxito. (2) Más grave: el orden original arrancaba
  // BackgroundGpsService.startTracking() y _runSegmentStartedAt ANTES del
  // update a la DB -- si ese update fallaba, el servicio de GPS quedaba
  // corriendo de verdad (batería real gastándose) mientras currentState
  // se quedaba en 'paused' (la asignación a 'running' pasaba después,
  // nunca se alcanzaba). Fuga de recurso silenciosa. Ahora la DB va
  // PRIMERO: si falla, no se toca GPS ni el reloj de manejo activo --
  // nada que revertir.
  /// [locationOffSince]: the phone resumes it by itself because the location is back
  /// (GpsWatchdog). Without a connection it resumes all the same and the server gets the
  /// state with the next miles; the stretch not recorded is written to the audit trail.
  static Future<bool> resumeTracking({DateTime? locationOffSince}) async {
    if (currentState != TrackingState.paused) return false;
    if (activeSessionId == null || activeSection == null) return false;

    try {
      try {
        await Supabase.instance.client
            .from('session_sections')
            .update(_activeAgain)
            .eq('id', activeSection!.id);
        _activeSyncPending = false;
      } catch (e) {
        if (locationOffSince == null) rethrow;
        _activeSyncPending = true;
        _logError('RESUME_SYNC_LATER', e.toString());
      }

      // Solo tras confirmar la DB se arranca GPS real y el reloj de
      // manejo activo. La base confirmada (activeSection.totalDurationSeconds,
      // guardada al pausar) NO se toca — se le sigue sumando en vivo desde
      // este punto. Esto es justo lo que hace que la duración sobreviva un
      // reinicio real de la app: no hace falta reconstruir ninguna pausa
      // histórica, solo esta base ya persistida (local o en DB).
      //
      // BUG FIX (real, reportado por el usuario: "cuando pausas no se
      // reanuda el viaje"): startTracking() devuelve bool desde hace rato
      // (ver su propio comentario en background_gps_service.dart sobre el
      // motor de GPS fallando sin lanzar excepción -- permiso de ubicación
      // revocado en segundo plano, plugin que no vuelve a arrancar limpio
      // tras un stop() completo, etc.) pero este caller nunca chequeaba el
      // resultado -- currentState pasaba a running igual, la UI mostraba
      // "reanudado", y ningún tick de GPS volvía a llegar nunca. Ahora, si
      // el motor real no confirma que arrancó, se revierte la sección a
      // 'paused' en DB (deshacer el update de arriba, mismo criterio de
      // "nada a medias" que ya usa el resto de este método) y se falla
      // limpio en vez de fingir un resume que nunca ocurrió.
      final gpsStarted = await BackgroundGpsService.startTracking();
      if (!gpsStarted) {
        // Mismo hallazgo que en startTripFlow (2026-09-15): un `false`
        // acá puede ser un falso negativo si hay una carrera real entre el
        // method-channel y el foreground service nativo terminando de
        // arrancar -- el motor (y su notificación) puede seguir vivo del
        // lado nativo aunque Dart haya leído `enabled=false`. Detenerlo
        // acá evita que quede huérfano mientras la sección se revierte a
        // 'paused'. No hace nada si nunca llegó a arrancar.
        await BackgroundGpsService.stopTracking();
        try {
          await Supabase.instance.client
              .from('session_sections')
              .update({'section_status': 'paused', 'pause_reason': TripPauseReason.resumeFailed})
              .eq('id', activeSection!.id);
        } catch (e) {
          _logError('RESUME_REVERT_ERROR', e.toString());
        }
        _logError(
          'RESUME_ERROR',
          'BackgroundGpsService.startTracking() did not confirm the engine is running',
        );
        return false;
      }
      _runSegmentStartedAt = DateTime.now();

      // BUG FIX (millas dormidas): AntifraudEngine retiene lastLat/lastLng
      // de la última posición antes de pausar. Sin este reset, el primer tick
      // GPS tras el resume calcula haversine entre esa posición pre-pausa y
      // la posición actual — acumulando todas las millas recorridas durante
      // la pausa de golpe. El timer no sufre este bug porque usa wall-clock
      // (_runSegmentStartedAt), no posiciones GPS.
      // El reset limpia el baseline: el primer tick post-resume solo establece
      // la nueva posición de partida sin sumar distancia, igual que ocurre en
      // startNewSection() y switchSection().
      if (locationOffSince != null) {
        final lat = AntifraudEngine.lastLat;
        final lng = AntifraudEngine.lastLng;
        final last = lat != null && lng != null ? (lat: lat, lng: lng) : await _lastKnownFix();
        _offGap = (since: locationOffSince, lat: last?.lat, lng: last?.lng);
      }
      AntifraudEngine.reset();
      DriverSafetyMonitor.reset();

      activeSection = activeSection!.copyWith(
        status: 'active',
        endTime: null,
        // totalDurationSeconds: sin tocar — sigue siendo la base confirmada.
      );

      currentState = TrackingState.running;
      unawaited(TripInactivity.reset());
      // The engine's notice was written while the trip was still paused.
      if (locationOffSince != null) unawaited(BackgroundGpsService.resyncNotification());

      // Efectos secundarios best-effort: el resume real ya sucedió arriba.
      try {
        await _saveLocalCheckpoint();

        await AuditService.logEvent(
          sessionId: activeSessionId!,
          sectionId: activeSection!.id,
          eventType: "TRACKING_RESUMED",
          payload: {"miles": _totalSectionMiles},
        );

      } catch (e) {
        _logError('RESUME_SIDE_EFFECT_ERROR', e.toString());
      }

      _logDebug('RESUMED', 'Tracking resumed successfully');
      return true;
    } catch (e) {
      _logError('RESUME_ERROR', e.toString());
      // Mismo hallazgo que en startTripFlow: si esta excepción llegó DESPUÉS
      // de que gpsStarted ya diera true (p.ej. _runSegmentStartedAt/
      // AntifraudEngine.reset/activeSection.copyWith más arriba), el motor
      // de GPS quedaría corriendo huérfano con currentState nunca llegando
      // a 'running'. Seguro llamarlo aunque GPS nunca haya arrancado.
      await BackgroundGpsService.stopTracking();
      return false;
    }
  }

  static const Map<String, Object?> _activeAgain = {
    'section_status': 'active',
    'end_time': null,
    'pause_reason': null,
  };

  // The trip resumed by itself with no connection: the server still says paused.
  static bool _activeSyncPending = false;

  // The location was off since then, last seen there; used once, by the first point after.
  static ({DateTime since, double? lat, double? lng})? _offGap;

  /// audit_events.event_type of a stretch with the location off (shown in the trip).
  static const String locationGapEvent = 'LOCATION_OFF_GAP';

  /// The first real point after the location came back: how long and how far the trip was
  /// not recorded. Only written down, never added to the miles.
  static void _noteOffGap(double lat, double lng) {
    final gap = _offGap;
    final sessionId = activeSessionId;
    _offGap = null;
    if (gap == null || sessionId == null) return;
    final miles = gap.lat == null ? null : _calculateHaversine(gap.lat!, gap.lng!, lat, lng) / 1609.34;
    unawaited(_auditOffGap(sessionId, activeSection?.id, gap.since, miles));
  }

  static Future<void> _auditOffGap(String sessionId, String? sectionId, DateTime since, double? miles) async {
    final minutes = DateTime.now().difference(since).inMinutes;
    DiagLog.add('location off gap', {'min': minutes, 'straight_mi': miles?.toStringAsFixed(2) ?? 'unknown'});
    try {
      await AuditService.logEvent(
        sessionId: sessionId,
        sectionId: sectionId,
        eventType: locationGapEvent,
        payload: {
          'from': since.toUtc().toIso8601String(),
          'minutes': minutes,
          if (miles != null) 'straight_miles': double.parse(miles.toStringAsFixed(2)),
        },
      );
    } catch (e) {
      _logError('OFF_GAP_AUDIT_ERROR', e.toString());
    }
  }

  /// The location came back long after it went off: the paused trip ends at the moment it
  /// went off. The engine stays on for the drive check that follows, and the car is no
  /// longer known to be where that trip ended, so the next trip does not start there.
  static Future<bool> closeAfterLocationOff({required DateTime offSince}) => stopTracking(
        endedAt: offSince,
        reason: TripEndReason.interrupted,
        keepEngine: true,
        forgetParking: true,
      );

  // ============================================================
  // SWITCH SECTION
  // ============================================================
  // BUG FIX #2 (switch de gig app no atómico): la versión anterior cerraba
  // la sección vieja (endCurrentSection, que además borraba el checkpoint
  // local) y recién después insertaba la nueva — dos llamadas de red
  // separadas. Eso dejaba una ventana real con activeSection == null
  // mientras currentState seguía 'running': un tick GPS cayendo justo ahí
  // no encontraba checkpoint (recién borrado) ni sección abierta en DB (la
  // vieja ya cerrada, la nueva aún no existía) y mataba el tracking en
  // silencio. Peor: endCurrentSection() atrapa su propia excepción y nunca
  // la relanza, así que si el cierre fallaba por red, el código seguía
  // igual y creaba la sección nueva — dos filas 'active' para la misma
  // sesión, la vieja huérfana para siempre.
  //
  // Ahora ambos pasos (cerrar vieja + crear nueva) van en una sola llamada
  // a la función switch_gig_app_section() en Postgres, ejecutada en una
  // transacción — todo o nada. Un índice único parcial en DB
  // (uq_session_sections_one_open_per_session) blinda esto a nivel de
  // schema sin importar qué código lo llame.
  // BUG FIX (pedido explícito, hallazgo secundario del bug de pausa): antes
  // devolvía Future<void> y tragaba su propia excepción sin avisar al
  // llamador -- dashboard_screen.dart la llamaba fire-and-forget y
  // mostraba "SWITCHED" de inmediato, sin saber si el RPC en verdad tuvo
  // éxito. Ahora devuelve bool para que el llamador pueda esperar la
  // confirmación real antes de tocar cualquier estado optimista en la UI.
  static Future<bool> switchSection(
    String newGigApp, {
    String? irsPurpose,
  }) async {
    if (currentState != TrackingState.running || activeSessionId == null) {
      return false;
    }
    if (activeSection?.gigApp == newGigApp) return false;

    final oldSection = activeSection;
    final newSectionId = const Uuid().v4();
    // Read before the switch zeroes it: the DB drops the old segment when
    // it ends under minTrackedMiles (switch_gig_app_section).
    final oldSectionMiles = _totalSectionMiles;

    try {
      final elapsedSeconds = oldSection != null
          ? elapsedSectionDuration.inSeconds
          : null;

      final response = await Supabase.instance.client.rpc(
        'switch_gig_app_section',
        params: {
          'p_session_id': activeSessionId,
          'p_old_section_id': oldSection?.id,
          'p_new_section_id': newSectionId,
          'p_new_gig_app': newGigApp,
          // IRS Fase 3: same auto-tagging rule as startNewSection above --
          // a switch INTO a named gig app is business use regardless of
          // caller (auto-detect's silent mid-trip switch never passes
          // irsPurpose at all today; the manual GigAppSelector only
          // passes a real value for 'custom'). Computed here, once, so
          // every caller gets it right without needing to know this rule.
          'p_new_irs_purpose': newGigApp == 'custom' ? irsPurpose : 'business',
          'p_old_total_miles': oldSection != null ? _totalSectionMiles : null,
          'p_old_total_duration_seconds': elapsedSeconds,
          'p_old_end_latitude': AntifraudEngine.lastLat,
          'p_old_end_longitude': AntifraudEngine.lastLng,
        },
      );

      final rows = response as List;
      if (rows.isEmpty) {
        throw Exception('switch_gig_app_section returned no rows');
      }

      // Solo se toca el estado en memoria DESPUÉS de que el RPC confirmó
      // éxito atómico en DB — si algo falla arriba, ni activeSection ni
      // currentGigApp se mueven (ver catch abajo).
      activeSection = SessionSection.fromMap(
        rows.first as Map<String, dynamic>,
      );
      currentGigApp = newGigApp;
      _totalSectionMiles = 0.0;
      _runSegmentStartedAt = DateTime.now();
      AntifraudEngine.reset();
      DriverSafetyMonitor.reset();

      await _saveLocalCheckpoint();

      // La sección nueva arranca en 00:00:00 / 0 mi: la notificación debe
      // reiniciar su cronómetro y distancia junto con la tarjeta.
      unawaited(BackgroundGpsService.resyncNotification());

      await AuditService.logEvent(
        sessionId: activeSessionId!,
        sectionId: activeSection!.id,
        eventType: "SECTION_SWITCHED",
        payload: {
          "from_gig_app": oldSection?.gigApp,
          "to_gig_app": newGigApp,
          "old_section_id": oldSection?.id,
          "irs_purpose": irsPurpose,
        },
      );

      if (oldSection != null && oldSectionMiles < minTrackedMiles) {
        segmentDiscarded.value = oldSection.gigApp;
      }
      // The old segment is closed: send its route drawing.
      if (oldSection != null) {
        unawaited(RouteRecorder.upload(oldSection.id));
        // A segment that ends on an app switch needs its addresses too.
        unawaited(TripAddressService.fillSection(oldSection.id));
      }

      _logDebug('SWITCH_OK', 'Switched atomically → gig_app: $newGigApp');
      return true;
    } catch (e) {
      // Si el RPC falla (red, RLS, lo que sea) no se toca ningún estado en
      // memoria: activeSection/currentGigApp siguen apuntando a la sección
      // vieja, que en DB sigue intacta (active/paused) porque la
      // transacción no se completó. No queda sección huérfana ni tracking
      // muerto — el usuario sigue en el gig app anterior y puede reintentar.
      _logError('SWITCH_ERROR', e.toString());
      return false;
    }
  }

  // ============================================================
  // STOP TRACKING (Finalizar viaje completo)
  // ============================================================
  // BUG FIX (pedido explícito, alerta de hallazgos relacionados + hallazgo
  // nuevo encontrado al implementar este fix): (1) devolvía Future<void>
  // -- End Trip reseteaba el botón y recargaba Recent Trips sin confirmar
  // que el viaje de verdad terminó; si el update final a `sessions`
  // fallaba, la sesión se quedaba abierta en DB para siempre mientras la
  // UI ya mostraba "viaje terminado". (2) no chequeaba el resultado de
  // endCurrentSection() -- si esa cerradura fallaba, igual seguía de
  // largo y marcaba la SESIÓN completa como cerrada con una sección
  // todavía abierta adentro (inconsistencia que nunca se hubiera notado
  // en la UI). Ahora aborta ahí si falla, y solo devuelve true cuando la
  // sesión de verdad quedó cerrada en DB.
  /// [askPurposeInApp]: the End trip button asks the purpose on screen right
  /// after, so no "tell us what it was for" notification is posted.
  /// [endedAt]: when the trip really ended (the car stopped), for a trip the
  /// phone closes later on; null = now.
  static int _stopsInProgress = 0;

  /// [reason]: who ended it, saved on the trip (sessions.end_reason):
  /// [TripEndReason.manual] (End trip) or [TripEndReason.still] (the phone, after the
  /// car stood still).
  static Future<bool> stopTracking({
    bool askPurposeInApp = false,
    DateTime? endedAt,
    String reason = TripEndReason.manual,
    bool keepEngine = false,
    bool forgetParking = false,
  }) async {
    _stopsInProgress++;
    try {
      final stopped = await _stopTrackingNow(
        askPurposeInApp: askPurposeInApp,
        endedAt: endedAt,
        reason: reason,
        keepEngine: keepEngine,
        forgetParking: forgetParking,
      );
      // A trip closed for not moving has its own notice, which this one replaces
      // (TripInactivity.check). The others have none.
      if (stopped && !lastStopDiscarded && reason != TripEndReason.still) {
        unawaited(FirstTrip.congratulate());
      }
      return stopped;
    } finally {
      _stopsInProgress--;
    }
  }

  static Future<bool> _stopTrackingNow({
    bool askPurposeInApp = false,
    DateTime? endedAt,
    String reason = TripEndReason.manual,
    bool keepEngine = false,
    bool forgetParking = false,
  }) async {
    if (currentState == TrackingState.idle || activeSessionId == null) {
      // BUG FIX: this guard used to return false completely silently --
      // if this were ever hit for a trip the user could still see on
      // screen (a desync between currentState and activeSessionId), there
      // was zero trace of why "End Trip" did nothing. Logged now so a
      // future occurrence is diagnosable instead of a mystery report.
      _logError(
        'STOP_GUARD_REJECTED',
        'currentState=$currentState activeSessionId=$activeSessionId',
      );
      return false;
    }

    try {
      if (!keepEngine) await BackgroundGpsService.stopTracking();

      final sectionClosed = await endCurrentSection(endedAt: endedAt);
      if (!sectionClosed) {
        // No cerrar la sesión completa con una sección todavía abierta
        // adentro -- mejor dejar todo como estaba (running/paused) que
        // marcar 'closed' sobre datos a medio cerrar. El usuario puede
        // reintentar End Trip.
        _logError(
          'STOP_ABORTED',
          'endCurrentSection falló, sesión no se marca cerrada',
        );
        return false;
      }

      // BUG FIX: total_duration_seconds de la sesión nunca se guardaba (0 en
      // el 100% de las sesiones reales revisadas en la DB). Se suma la
      // duración real de todas las secciones ya cerradas de esta sesión —
      // así el tiempo pausado o entre cambios de gig app no cuenta de más.
      int sessionDurationSeconds = 0;
      double sectionsMiles = 0;
      // The gig app of every section: a trip tied to a gig app end to end has a lower
      // minimum than a General one (TripMinimum).
      final sectionApps = <String?>[];
      // The last segment's miles as STORED (endCurrentSection may cap them
      // below _totalSectionMiles) -- what the DB's empty-segment rule sees.
      double? lastSegmentStoredMiles;
      try {
        final sections = await Supabase.instance.client
            .from('session_sections')
            .select('id, gig_app, total_duration_seconds, total_miles')
            .eq('session_id', activeSessionId!);
        for (final s in sections as List) {
          sectionApps.add(s['gig_app'] as String?);
          if (s['id'] == activeSection?.id) {
            lastSegmentStoredMiles = (s['total_miles'] as num?)?.toDouble() ?? 0;
          }
        }

        sessionDurationSeconds = (sections as List).fold<int>(
          0,
          (sum, s) =>
              sum + ((s['total_duration_seconds'] as num?)?.toInt() ?? 0),
        );
        sectionsMiles = sections.fold<double>(
          0,
          (sum, s) => sum + ((s['total_miles'] as num?)?.toDouble() ?? 0),
        );
      } catch (e) {
        _logError('SESSION_DURATION_SUM_ERROR', e.toString());
      }

      await Supabase.instance.client
          .from('sessions')
          .update({
            'session_status': 'closed',
            'is_closed': true,
            'end_time': (endedAt ?? DateTime.now()).toUtc().toIso8601String(),
            'end_reason': reason,
            // A trip's miles are the sum of its gig-app segments (the DB
            // enforces the same on close, trg_session_miles_from_sections).
            'total_miles': sectionsMiles > 0 ? sectionsMiles : _totalSessionMiles,
            'total_duration_seconds': sessionDurationSeconds,
          })
          .eq('id', activeSessionId!);

      // Same test as the DB trigger: the update above just made the DB
      // delete this trip. Nothing left to seal.
      final discarded = TripMinimum.isTooShort(
        sessionMiles: _totalSessionMiles,
        sectionsMiles: sectionsMiles,
        gigApps: sectionApps,
      );
      lastStopDiscardedWasGig = discarded && TripMinimum.forSections(sectionApps) == TripMinimum.gigApp;
      _lastLoggedStopMiles = _totalSessionMiles;

      // Trip kept, but its LAST segment tracked nothing: the DB removes
      // that segment on close (fn_fold_empty_trip_sections) -- when the
      // trip's other segments hold the miles.
      final lastSegmentApp = activeSection?.gigApp;
      final lastSegmentDropped = !discarded &&
          lastSegmentApp != null &&
          lastSegmentStoredMiles != null &&
          lastSegmentStoredMiles < minTrackedMiles &&
          sectionsMiles - lastSegmentStoredMiles >= minTrackedMiles;

      // CGC Core governance sealing (see cgc_governance_service.dart):
      // captured BEFORE _resetState() zeroes these, fired in the
      // background (not awaited) -- sealing is evidentiary, done
      // best-effort after the fact, and must never delay the trip-close
      // UX the way a synchronous call to a Vercel cold start could.
      if (!discarded) {
        CgcGovernanceService.sealTrip(
          sessionId: activeSessionId!,
          totalGpsTicks: _totalGpsTicks,
          rejectedGpsTicks: _rejectedGpsTicks,
          minDrivingSignatureScore: _minDrivingSignatureScore,
        );
      }

      // Captured BEFORE _resetState() clears the flag -- red flash only
      // for a trip that auto-detect itself started (explicit user
      // request, 2026-09-08); a manually-started trip's end is already an
      // intentional user action and doesn't need the extra cue.
      final wasAutoDetect = startedViaAutoDetect;
      final closedSectionId = activeSection?.id;

      _resetState();

      // Nothing may keep the GPS (and its notice) on once the trip is over, except the
      // drive check that comes right after (which turns it off itself).
      if (!keepEngine) await BackgroundGpsService.stopTracking();

      // Route drawing of the last segment (the trip's earlier segments were
      // sent at each switch). A discarded trip has nothing to draw.
      if (closedSectionId != null) {
        unawaited(discarded
            ? RouteRecorder.discard(closedSectionId)
            : RouteRecorder.upload(closedSectionId));
      }

      if (wasAutoDetect) {
        autoFlashEvent.value = 'end';
      }

      lastStopDiscarded = discarded;
      // A trip closed for not moving already waited [TripInactivity.stillFor]: the
      // restart cooldown counts from when the car stopped, or the next drive would
      // lose its first minutes.
      lastStopAt = endedAt ?? DateTime.now();
      DiagLog.add('trip stopped', {'by': reason, 'discarded': discarded, 'miles': _lastLoggedStopMiles.toStringAsFixed(3)});
      // The car is parked here: the next exit fence goes on the trip's own end point
      // (precise GPS), or where the phone is if there is none.
      if (forgetParking) await TrackingController.forgetParking();
      final parkedAt = await _savedParking();
      unawaited(DriveWake.refreshFence(lat: parkedAt?.$1, lng: parkedAt?.$2));
      // A General trip has no purpose yet: ask once it is over. Closed from the
      // End trip button the app asks right away (lastClosedGeneralSectionId);
      // closed by the phone itself, the dashboard asks at once if it is open, or when it
      // next opens. A trip picked up by this isolate after a restart lost its automatic
      // flag, so that flash is sent here.
      final isGeneralTrip = !discarded && closedSectionId != null && lastSegmentApp == 'custom';
      lastClosedGeneralSectionId = isGeneralTrip ? closedSectionId : null;
      if (isGeneralTrip && !wasAutoDetect && !askPurposeInApp) {
        autoFlashEvent.value = 'end';
      }
      if (lastSegmentDropped) segmentDiscarded.value = lastSegmentApp;
      _logDebug(
        'TRACKING_STOP_OK',
        discarded ? 'No miles tracked, trip discarded' : 'Session closed successfully',
      );
      return true;
    } catch (e) {
      _logError('STOP_ERROR', e.toString());
      return false;
    }
  }

  // ============================================================
  // GPS TICK
  // ============================================================
  static Future<void> processGpsTick({
    required double latitude,
    required double longitude,
    required double speed,
    required double accuracy,
    required DateTime timestamp,
    bool isMock = false,
  }) async {
    // BUG FIX: un tick real llegando con activeSection == null casi siempre
    // significa que este isolate no tiene el estado cargado en memoria (ver
    // _recoverActiveState arriba) — no necesariamente que no hay viaje
    // activo. Se intenta recuperar antes de descartarlo. Si en verdad no
    // hay sesión activa, la recuperación deja todo en null/idle y el guard
    // de abajo descarta el tick igual, sin efectos secundarios.
    if (activeSection == null) {
      await _recoverActiveState(startGps: false, throttleDb: true);
    }

    if (activeSection == null || currentState != TrackingState.running) return;

    lastGpsTickAt = DateTime.now();

    // 2026-11-20 (diagnostic of the S926 phone, 11/17-11/20): about once a minute the location
    // plugin hands over the SAME fix again (same or older timestamp). The antifraud engine rejects it
    // ("Invalid timestamp") with no harm to the miles, but each one was counted as a rejected GPS tick,
    // which pushes the rejected/total ratio sealed with the trip (CGC) up for a trip that was driven
    // normally, and it filled the diagnostic with noise. A repeat is not a bad fix: skip it quietly.
    final lastTs = AntifraudEngine.lastTimestamp;
    if (lastTs != null && !timestamp.isAfter(lastTs)) {
      DiagLog.addSampled('tick repeat', const Duration(minutes: 10), const {}, 'repeated fix ignored');
      return;
    }

    final prevLat = AntifraudEngine.lastLat;
    final prevLng = AntifraudEngine.lastLng;

    final result = AntifraudEngine.evaluate(
      latitude: latitude,
      longitude: longitude,
      speed: speed,
      accuracy: accuracy,
      timestamp: timestamp,
      isMock: isMock,
    );

    // CGC Core governance sealing aggregates (see cgc_governance_service.dart):
    // counted for every tick, accepted or rejected -- a rejected tick's own
    // score (e.g. 0.5 for low GPS precision, 0.0 for a mock location) is
    // real diagnostic signal too, not noise to discard.
    _totalGpsTicks++;
    if (result.drivingSignatureScore < _minDrivingSignatureScore) {
      _minDrivingSignatureScore = result.drivingSignatureScore;
    }

    if (!result.isValid) {
      // Antes un punto rechazado desaparecía sin dejar rastro (ni log de
      // debug). Esto solo ayuda a diagnosticar en desarrollo — no escribe
      // en la DB ni en el audit log, para no llenarlo de ruido.
      _rejectedGpsTicks++;
      // Once a minute per reason: the same rejection repeated every second.
      DiagLog.addSampled('tick rejected', const Duration(seconds: 60), {'why': result.reason},
          'tick rejected ${result.reason}');
      _logDebug(
        'GPS_TICK_REJECTED',
        '${result.reason} (score: ${result.drivingSignatureScore})',
      );
      if (result.reason == AntifraudEngine.relocatedReason) {
        unawaited(_auditJump(prevLat, prevLng, latitude, longitude));
      }
      return;
    }
    if (_offGap != null) _noteOffGap(latitude, longitude);

    // Real-time self-map (DriverOperationsScreen) -- only fed with ticks
    // that already passed the antifraud check above, same trust boundary
    // as everything else this file writes.
    unawaited(_rememberFix(latitude, longitude));
    livePosition.value = (lat: latitude, lng: longitude);
    liveRoute.value = [...liveRoute.value, (lat: latitude, lng: longitude)];
    // Route drawing of this segment (uploaded once when it closes).
    final routeSectionId = activeSection?.id;
    if (routeSectionId != null) {
      unawaited(RouteRecorder.add(routeSectionId, latitude, longitude));
    }

    // BUG FIX: start_latitude/start_longitude nunca se guardaban en ningún
    // punto del código vivo (quedaban null en el 100% de las secciones
    // reales). prevLat/prevLng nulos identifican el primer punto GPS válido
    // de esta sección — se usa como coordenada de inicio.
    // 2026-11-04: no longer needs prevLat == null. That engine state lives in
    // one isolate only, so a section picked up by another isolate (or after a
    // restart) never got its start point -- about 1 in 5 trips. The update
    // only writes when the column is still empty, so the first point wins.
    if (activeSection!.startLatitude == null) {
      // A trip the phone started by itself begins a little late (Android takes a
      // moment to be sure it is a drive). The place it was parked is where the trip
      // really started, so that is the start point and the miles from there to this
      // first GPS point count too (a straight line: never more than the road).
      var startLat = latitude;
      var startLng = longitude;
      try {
        final taken = await _takeTripAnchor(activeSection!.startTime);
        final anchor = taken?.point;
        // Automatic trips start where the car was parked (2026-11-10, see
        // trip_start_point.dart); a trip started by hand starts where the driver is.
        // After a walk away from the fence the walk's end is the start, not the old
        // parking spot (2026-12-06).
        final automatic = startedViaAutoDetect || anchor != null;
        final afterWalk = taken?.afterWalk ?? false;
        final parking = automatic && !afterWalk ? await _lastParking(activeSection!.startTime) : null;
        final left = await _takeParkingLeft();
        final from = TripStartPoint.choose(
          parking: parking,
          fence: anchor,
          lat: latitude,
          lng: longitude,
          sinceFenceExit: taken?.sinceExit,
          sinceParkingLeft: parking == null ? null : left,
        );
        if (from != null) {
          final meters = TripStartPoint.meters(from.$1, from.$2, latitude, longitude);
          DiagLog.add('trip start point', {'from': from == parking ? 'parking' : 'fence', 'meters': meters.round(), if (left != null) 'car_left_min': left.inMinutes});
          startLat = from.$1;
          startLng = from.$2;
          // The drawn route starts there too, not at the first GPS point (2026-11-11:
          // the address said "219 Allendale" while the map began 250 m away).
          await RouteRecorder.startAt(activeSection!.id, startLat, startLng);
          liveRoute.value = [(lat: startLat, lng: startLng), ...liveRoute.value];
          // The miles from there to this first point count too (a straight line:
          // never more than the road).
          final miles = meters / 1609.34;
          _totalSectionMiles += miles;
          _totalSessionMiles += miles;
          activeSection = activeSection!.copyWith(totalMiles: _totalSectionMiles);
          await LocalStorageService.updateTotalMiles(_totalSectionMiles, _totalSessionMiles);
        }
      } catch (e) {
        _logError('TRIP_ANCHOR_ERROR', e.toString());
      }
      activeSection = activeSection!.copyWith(
        startLatitude: startLat,
        startLongitude: startLng,
      );

      try {
        await Supabase.instance.client
            .from('session_sections')
            .update({'start_latitude': startLat, 'start_longitude': startLng})
            .eq('id', activeSection!.id)
            .isFilter('start_latitude', null);
      } catch (e) {
        _logError('START_COORDS_SAVE_ERROR', e.toString());
      }
    }

    if (prevLat != null && prevLng != null) {
      final meters = _calculateHaversine(prevLat, prevLng, latitude, longitude);
      final miles = meters / 1609.34;

      unawaited(TripInactivity.onFix(speedMps: speed, jumpMeters: meters));

      if (miles > 0.0012) {
        _totalSectionMiles += miles;
        _totalSessionMiles += miles;
        DiagLog.addSampled('miles', const Duration(seconds: 60),
            {'add': miles.toStringAsFixed(3), 'section': _totalSectionMiles.toStringAsFixed(3)});

        activeSection = activeSection!.copyWith(totalMiles: _totalSectionMiles);

        await LocalStorageService.updateTotalMiles(
          _totalSectionMiles,
          _totalSessionMiles,
        );

        // Distancia en la notificación persistente (máx. 1 vez por minuto,
        // ver tracking_notification.dart). No se espera: un fallo o demora
        // acá nunca debe frenar el registro del viaje.
        unawaited(BackgroundGpsService.refreshNotificationDistance());

        final hasConnection = await _hasGoodConnection();
        if (!hasConnection) {
          await LocalStorageService.saveOfflineBuffer(
            sectionId: activeSection!.id,
            milesToAdd: miles,
            timestamp: timestamp,
          );
        }

        await _smartSync(
          result.drivingSignatureScore,
          latitude: latitude,
          longitude: longitude,
          speed: speed,
        );
      }
    }
  }

  /// A far jump that stayed: the trip goes on from the new place, the distance is not
  /// counted, and the audit trail keeps how far it was.
  static Future<void> _auditJump(double? fromLat, double? fromLng, double lat, double lng) async {
    final sessionId = activeSessionId;
    if (sessionId == null || fromLat == null || fromLng == null) return;
    try {
      await AuditService.logEvent(
        sessionId: sessionId,
        sectionId: activeSection?.id,
        eventType: 'GPS_JUMP_IGNORED',
        payload: {
          'miles': double.parse((_calculateHaversine(fromLat, fromLng, lat, lng) / 1609.34).toStringAsFixed(2)),
        },
      );
    } catch (e) {
      _logError('JUMP_AUDIT_ERROR', e.toString());
    }
  }

  /// Straight-line meters from the parking spot to the first GPS point when they are
  /// far enough apart to be real movement (30 m) and close enough to be the same
  /// drive (2.5 km, about two minutes at highway speed); otherwise null.
  static double? anchorBackfillMeters(double anchorLat, double anchorLng, double lat, double lng) {
    final meters = _calculateHaversine(anchorLat, anchorLng, lat, lng);
    return meters >= 30 && meters <= 2500 ? meters : null;
  }

  static const _parkingPrefKey = 'controlmiles_last_parking';

  /// The phone moved without its location: the car is not known to be there any more.
  static Future<void> forgetParking() async {
    try {
      await (await SharedPreferences.getInstance()).remove(_parkingPrefKey);
    } catch (_) {}
  }

  /// Where the car was left when the last trip closed, for a trip that just began.
  static Future<(double, double)?> _lastParking(DateTime sectionStart) async {
    if (DateTime.now().difference(sectionStart) > const Duration(minutes: 4)) return null;
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    return TripStartPoint.parse(prefs.getString(_parkingPrefKey));
  }

  static const _parkingLeftPrefKey = 'controlmiles_parking_left_at';

  /// How long a "the car left its parking spot" mark stays useful: the gig-app window.
  static const Duration parkingLeftValid = Duration(minutes: 15);

  /// A drive check saw the car drive off without starting a trip (see
  /// AutoTripDetectionService): the next trip, if it starts soon, begins at the
  /// parking spot even after the fence has moved.
  static Future<void> markParkingLeft(DateTime at) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      // Only the first check after the car was parked: that is when it left.
      if (prefs.getString(_parkingLeftPrefKey) != null) {
        final old = int.tryParse(prefs.getString(_parkingLeftPrefKey)!);
        if (old != null && DateTime.now().millisecondsSinceEpoch - old <= parkingLeftValid.inMilliseconds) return;
      }
      await prefs.setString(_parkingLeftPrefKey, '${at.millisecondsSinceEpoch}');
    } catch (_) {}
  }

  /// Time since the car was seen leaving its parking spot, once, or null when there is
  /// no such mark, it is older than [parkingLeftValid] or the parking spot is newer.
  static Future<Duration?> _takeParkingLeft() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      final raw = prefs.getString(_parkingLeftPrefKey);
      if (raw == null) return null;
      await prefs.remove(_parkingLeftPrefKey);
      return parkingLeftAge(
        leftAtMs: int.tryParse(raw),
        parkedAtMs: int.tryParse(prefs.getString(_parkingPrefKey)?.split(',').elementAtOrNull(2) ?? ''),
        nowMs: DateTime.now().millisecondsSinceEpoch,
      );
    } catch (_) {
      return null;
    }
  }

  @visibleForTesting
  static Duration? parkingLeftAge({int? leftAtMs, int? parkedAtMs, required int nowMs}) {
    if (leftAtMs == null || parkedAtMs == null || parkedAtMs > leftAtMs) return null;
    final age = Duration(milliseconds: nowMs - leftAtMs);
    return age.isNegative || age > parkingLeftValid ? null : age;
  }

  /// The end point the trip that just closed saved (within the last 2 minutes), or null.
  static Future<(double, double)?> _savedParking() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_parkingPrefKey);
      final at = int.tryParse(raw?.split(',').elementAtOrNull(2) ?? '');
      if (at == null || DateTime.now().millisecondsSinceEpoch - at > 120000) return null;
      return TripStartPoint.parse(raw);
    } catch (_) {
      return null;
    }
  }

  /// The parking spot saved when the phone woke up for this trip (see
  /// AutoTripDetectionService.onWake), once, and only for a trip that just began.
  static Future<({(double, double) point, bool afterWalk, Duration? sinceExit})?> _takeTripAnchor(
    DateTime sectionStart,
  ) async {
    if (DateTime.now().difference(sectionStart) > const Duration(minutes: 4)) return null;
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    final raw = prefs.getString('controlmiles_trip_anchor');
    if (raw == null) return null;
    await prefs.remove('controlmiles_trip_anchor');
    final p = raw.split(',');
    if (p.length < 3) return null;
    final lat = double.tryParse(p[0]);
    final lng = double.tryParse(p[1]);
    final savedAt = int.tryParse(p[2]);
    if (lat == null || lng == null || savedAt == null) return null;
    // Saved for THIS wake-up, a few minutes before the trip got going.
    final age = Duration(milliseconds: DateTime.now().millisecondsSinceEpoch - savedAt);
    if (age > const Duration(minutes: 6)) return null;
    // A fourth field: "walk", the start is where a walk ended (see WalkBeforeDrive);
    // "exit", the phone really was inside that fence until that moment.
    final tag = p.length > 3 ? p[3] : '';
    return (point: (lat, lng), afterWalk: tag == 'walk', sinceExit: tag == 'exit' ? age : null);
  }

  // ============================================================
  // HELPERS
  // ============================================================

  /// Checkpoint for AppLifecycleObserver (background / swipe-away).
  ///
  /// BUG FIX (2026-10-03, live trip: 15.7 mi saved with a 7 s duration): the
  /// observer wrote its own checkpoint with base = elapsed and WITHOUT
  /// runSegmentStartedAtMs, which removed the saved segment start. Any later
  /// recovery then restarted the clock from "now", so a trip started and
  /// immediately backgrounded (switching to the gig app) kept only the
  /// seconds before the switch plus the seconds after reopening. The swipe-
  /// away path also marked the trip as paused. Both now go through the same
  /// checkpoint the controller uses (base + segment start, real state).
  static Future<void> saveCheckpoint() => _saveLocalCheckpoint();

  static Future<void> _saveLocalCheckpoint() async {
    if (activeSessionId == null || activeSection == null) return;

    await LocalStorageService.saveTripCheckpoint(
      sessionId: activeSessionId!,
      sectionId: activeSection!.id,
      userId: activeSection!.userId,
      gigApp: currentGigApp ?? 'custom',
      sectionStartTime: activeSection!.startTime,
      // Base de duración confirmada al momento del checkpoint (0 si la
      // sección recién arrancó y aún no se ha pausado nunca).
      sectionDurationSeconds: activeSection!.totalDurationSeconds ?? 0,
      totalSessionMiles: _totalSessionMiles,
      totalSectionMiles: _totalSectionMiles,
      isPaused: currentState == TrackingState.paused,
      // Cuándo arrancó el tramo de manejo activo (null en pausa): sin esto
      // la duración se reinicia al recuperar tras cerrar la app.
      runSegmentStartedAtMs: currentState == TrackingState.running
          ? _runSegmentStartedAt?.millisecondsSinceEpoch
          : null,
    );
  }

  static Future<bool> _hasGoodConnection() async {
    try {
      return Supabase.instance.client.auth.currentUser != null;
    } catch (_) {
      return false;
    }
  }

  // Recovery can be asked for by the app opening, the dashboard and the service at
  // once: they share one run, so one of them cannot restart the GPS while another
  // is closing the trip.
  static final SingleFlight _recovery = SingleFlight();

  static Future<void> initializeOrRecover() => _recovery.run(_initializeOrRecoverNow);

  /// Recovery wants the GPS on, unless the trip is being closed right now.
  static Future<void> _startGpsAfterRecovery() async {
    if (_stopsInProgress > 0) return;
    await BackgroundGpsService.startTracking();
    // The trip may have closed while the engine was starting.
    if (currentState != TrackingState.running) {
      await BackgroundGpsService.stopTracking();
    }
  }

  static Future<void> _initializeOrRecoverNow() async {
    await _recoverActiveState(startGps: true);
    // A trip left open while the phone sat still (the app was closed, or forced
    // to stop) ends now, at the moment it really stopped.
    if (currentState == TrackingState.running && activeOrganizationId == null) {
      TripInactivity.ensureWatching();
      await TripInactivity.check();
    }
    GpsWatchdog.start();
    // Routes of segments that closed while offline (or before the app died).
    unawaited(RouteRecorder.uploadPending(exceptSectionId: activeSection?.id));
  }

  // ============================================================
  // RECUPERACIÓN DE ESTADO (compartida entre arranque en frío y ticks GPS)
  // ============================================================
  //
  // BUG FIX (millas/tiempo muerto en viajes largos): TrackingController es
  // una clase completamente `static`. Cuando Android mata el proceso de la
  // app durante un viaje largo (pantalla apagada, horas de manejo) y luego
  // despierta un isolate headless nuevo para procesar un evento GPS
  // (enableHeadless: true en background_gps_service.dart), ese isolate
  // arranca con activeSection = null y currentState = idle por defecto —
  // los campos static NO sobreviven entre isolates. processGpsTick()
  // descartaba silenciosamente cada tick real de ese tramo porque su guard
  // de seguridad (no contar millas sin sección activa) no distinguía "no
  // hay viaje" de "el estado simplemente no está cargado en este isolate".
  //
  // Además, el propio initializeOrRecover() tenía el mismo problema en su
  // camino "rápido" por local storage: restauraba sessionId/millas/gigApp
  // pero JAMÁS reconstruía `activeSection` (solo lo hacía el camino de DB).
  // Así que incluso un reinicio normal de la app (sin nada headless de por
  // medio) podía dejar currentState=running con activeSection=null, y la
  // UI mostrando "tracking activo" mientras cada tick se descartaba.
  //
  // _recoverActiveState() unifica ambos caminos y siempre reconstruye
  // activeSection (vía _hydrateSectionFromDb) antes de darse por
  // satisfecho. Se usa tanto desde initializeOrRecover() (arranque normal,
  // startGps: true) como reactivamente desde processGpsTick() cuando un
  // tick llega con activeSection == null (startGps: false, porque un tick
  // real ya es la prueba de que el plugin de GPS está corriendo).
  // BUG FIX (bateria/datos con auto-detect armado): mientras auto-detect esta
  // armado SIN viaje, el motor entrega un punto GPS cada ~10 m al conducir, y
  // cada uno llegaba aqui con activeSection == null: sin checkpoint local se
  // iba al respaldo de base de datos, una consulta de red por punto (y un
  // clearAllCheckpoint) durante todo el trayecto, sin ningun viaje que
  // recuperar. La recuperacion LOCAL (barata) sigue corriendo en cada tick;
  // solo la consulta a la DB disparada por ticks se limita a una vez cada 2
  // min cuando la ultima ya confirmo que no hay viaje. Un fallo de red NO
  // arma la espera (se reintenta en el siguiente tick), y el arranque de la
  // app (startGps: true) nunca se limita.
  static DateTime? _lastTickDbNoTripAt;
  static const Duration _tickDbRecoveryCooldown = Duration(minutes: 2);

  static Future<void> _recoverActiveState({
    required bool startGps,
    bool throttleDb = false,
  }) async {
    final user = Supabase.instance.client.auth.currentUser;
    if (user == null) {
      _resetState();
      return;
    }

    // Recuperar desde local storage primero (más rápido).
    final localState = await LocalStorageService.getRecoverableState();
    if (localState != null && localState['sectionId'] != null) {
      // BUG FIX (offline hardening): el checkpoint ahora guarda user_id y
      // section_start_time, así que la sección se puede reconstruir sin
      // red. Antes esto SIEMPRE necesitaba un query a la DB — un teléfono
      // sin señal justo cuando el SO despierta el isolate headless no
      // podía recuperarse y ese tramo del viaje se perdía igual.
      final hydratedLocally = _hydrateSectionFromLocalCheckpoint(localState);

      if (hydratedLocally) {
        _applyRecoveredCheckpointFields(localState);
        if (currentState == TrackingState.running && startGps) {
          await _startGpsAfterRecovery();
        }
        unawaited(_resumeLiveHeartbeat());
        _logDebug(
          'RECOVERY_OK',
          'Recovered 100% offline from local checkpoint',
        );
        return;
      }

      // Checkpoint viejo (guardado antes de este fix, sin section_start_time
      // ni user_id) o incompleto — intentar hidratar vía DB como respaldo.
      final sectionId = localState['sectionId'] as String;
      final hydratedFromDb = await _hydrateSectionFromDb(sectionId);

      if (hydratedFromDb) {
        _applyRecoveredCheckpointFields(localState);
        if (currentState == TrackingState.running && startGps) {
          await _startGpsAfterRecovery();
        }
        unawaited(_resumeLiveHeartbeat());
        _logDebug(
          'RECOVERY_OK',
          'Recovered from local storage (section hydrated via DB)',
        );
        return;
      }
      // Ni la reconstrucción local ni la de DB funcionaron (sección cerrada
      // desde otro lado, datos viejos, o sin red y checkpoint incompleto) —
      // seguir al fallback de DB completo de abajo.
    }

    if (throttleDb) {
      final last = _lastTickDbNoTripAt;
      if (last != null &&
          DateTime.now().difference(last) < _tickDbRecoveryCooldown) {
        return;
      }
    }

    // Recuperar desde base de datos (fuente de verdad completa)
    try {
      // BUG FIX (2026-09-16, hallazgo de auditoría): esto usaba
      // .maybeSingle(), que LANZA excepción si la query devuelve más de una
      // fila. Una cuenta puede acumular varias sesiones con is_closed=false
      // (se verificó en vivo: la cuenta real tenía 8, la más vieja de 8 días,
      // todas de 0 millas) porque stopTracking no siempre llega a cerrar la
      // sesión si el proceso muere antes. Con 2+ sesiones abiertas este
      // camino tiraba excepción -> el catch de abajo hacía _resetState() y el
      // viaje en curso se perdía entero. Hoy no se notaba porque el
      // checkpoint local resuelve antes y retorna, pero en cuanto el
      // checkpoint falta (reinstalación, limpieza de datos, isolate headless
      // sin prefs todavía) este era el único camino y reventaba.
      //
      // Ahora se pide explícitamente la MÁS RECIENTE y se toma la primera:
      // misma semántica de "la sesión activa" sin depender de que haya
      // exactamente una.
      // Each app resumes only its own kind of trip: with both installed, the
      // gig app must never pick up a fleet trip (or the other way round).
      final openTrips = Supabase.instance.client
          .from('sessions')
          .select('*, session_sections(*)')
          .eq('user_id', user.id)
          .eq('is_closed', false);
      final sessions = await openTrips
          .isFilter('organization_id', null)
          .order('start_time', ascending: false)
          .limit(1);

      final session = sessions.isNotEmpty ? sessions.first : null;

      if (session == null) {
        // Confirmado: no hay viaje abierto. Los ticks no vuelven a preguntar
        // durante _tickDbRecoveryCooldown.
        _lastTickDbNoTripAt = DateTime.now();
        _resetState();
        return;
      }
      if (await _recordingOnAnotherPhone(session)) {
        // The same account on a second phone (2026-12-15): that trip is the other
        // phone's. Picking it up here would mix two cars in one trip.
        DiagLog.add('open trip left alone: another phone is recording it');
        _lastTickDbNoTripAt = DateTime.now();
        _resetState();
        return;
      }
      _lastTickDbNoTripAt = null;

      activeSessionId = session['id'];
      _totalSessionMiles = (session['total_miles'] as num?)?.toDouble() ?? 0.0;

      final activeSections =
          (session['session_sections'] as List?)
              ?.where((s) => ['active', 'paused'].contains(s['section_status']))
              .toList() ??
          [];

      if (activeSections.isNotEmpty) {
        final sectionData = activeSections.first;
        activeSection = SessionSection.fromMap(sectionData);
        currentGigApp = activeSection?.gigApp;
        _totalSectionMiles =
            (sectionData['total_miles'] as num?)?.toDouble() ?? 0.0;

        currentState = sectionData['section_status'] == 'paused'
            ? TrackingState.paused
            : TrackingState.running;

        // BUG FIX #3: igual que en _applyRecoveredCheckpointFields — el
        // reloj de manejo activo arranca de "ahora"; la base ya viene
        // correcta desde SessionSection.fromMap (total_duration_seconds).
        // Sin checkpoint local no hay inicio de tramo guardado; para una
        // sección que nunca se pausó (base 0) su propio start_time es el
        // inicio exacto del tramo (ver run_segment_anchor.dart).
        _runSegmentStartedAt = currentState == TrackingState.running
            ? restoreRunSegmentStart(
                now: DateTime.now(),
                sectionStart: activeSection?.startTime,
                baseSeconds: activeSection?.totalDurationSeconds ?? 0,
              )
            : null;

        if (currentState == TrackingState.running && startGps) {
          await _startGpsAfterRecovery();
        }

        await _saveLocalCheckpoint();
        unawaited(_resumeLiveHeartbeat());
        _logDebug('RECOVERY_OK', 'Recovered from database');
      } else {
        // Sesión abierta pero sin ninguna sección activa/pausada — estado
        // inconsistente, mejor resetear que quedar a medias (activeSessionId
        // seteado sin activeSection nunca debe pasar).
        final interrupted = isInterruptedTrip(
          sectionStatuses: [
            for (final s in (session['session_sections'] as List?) ?? const []) s['section_status'] as String,
          ],
          startTime: DateTime.parse(session['start_time'] as String),
          now: DateTime.now(),
        );
        if (interrupted) await _closeInterruptedTrip(session['id'] as String);
        _resetState();
      }
    } catch (e) {
      _logError('RECOVERY_ERROR', e.toString());
      _resetState();
    }
  }

  /// A trip started by another phone and written to in the last half hour (a paused trip
  /// writes nothing). An older one is a trip that phone lost (broken, reinstalled): whoever
  /// is in use may pick it up. claim_active_device uses the same half hour.
  static const Duration otherPhoneQuiet = Duration(minutes: 30);

  static bool isOtherPhonesTrip({
    required String? tripDevice,
    required String thisDevice,
    required DateTime? lastWrite,
    required DateTime now,
  }) =>
      tripDevice != null &&
      tripDevice != thisDevice &&
      lastWrite != null &&
      now.difference(lastWrite) < otherPhoneQuiet;

  /// The miles of a trip in progress are saved on its section; the session row itself stays
  /// as it was when the trip started, so both are looked at.
  static DateTime? lastWriteOf(Map<String, dynamic> session) {
    DateTime? last;
    for (final row in [session, ...(session['session_sections'] as List? ?? const [])]) {
      final at = DateTime.tryParse((row as Map)['updated_at'] as String? ?? '');
      if (at != null && (last == null || at.isAfter(last))) last = at;
    }
    return last;
  }

  static Future<bool> _recordingOnAnotherPhone(Map<String, dynamic> session) async => isOtherPhonesTrip(
        tripDevice: session['device_id'] as String?,
        thisDevice: await ActiveDeviceService.deviceId(),
        lastWrite: lastWriteOf(session),
        now: DateTime.now(),
      );

  static Future<bool> _hydrateSectionFromDb(String sectionId) async {
    try {
      final data = await Supabase.instance.client
          .from('session_sections')
          .select()
          .eq('id', sectionId)
          .maybeSingle();

      if (data == null ||
          !['active', 'paused'].contains(data['section_status'])) {
        return false;
      }
      activeSection = SessionSection.fromMap(data);
      return true;
    } catch (e) {
      _logError('SECTION_HYDRATE_ERROR', e.toString());
      return false;
    }
  }

  /// Reconstruye `activeSection` sin ningún query a la DB, usando solo lo
  /// guardado en el checkpoint local. Campos que el checkpoint no guarda
  /// (coordenadas, odómetro, hash, irs_purpose) quedan null — se rellenan
  /// solos según avanza el viaje (ej. start_latitude en el próximo tick
  /// válido) o no son necesarios para seguir contando millas/tiempo, que es
  /// lo único crítico de recuperar en el momento.
  ///
  /// Devuelve false (sin tocar `activeSection`) si el checkpoint es de una
  /// versión anterior a este fix y le faltan campos, o algo no calza — en
  /// ese caso el llamador cae al respaldo por DB.
  static bool _hydrateSectionFromLocalCheckpoint(
    Map<String, dynamic> localState,
  ) {
    try {
      final sectionId = localState['sectionId'] as String?;
      final sessionId = localState['sessionId'] as String?;
      final userId = localState['userId'] as String?;
      final gigApp = localState['gigApp'] as String?;
      final startTimeStr = localState['sectionStartTime'] as String?;

      final hasAllFields =
          sectionId != null &&
          sectionId.isNotEmpty &&
          sessionId != null &&
          sessionId.isNotEmpty &&
          userId != null &&
          userId.isNotEmpty &&
          gigApp != null &&
          gigApp.isNotEmpty &&
          startTimeStr != null &&
          startTimeStr.isNotEmpty;

      if (!hasAllFields) return false;

      activeSection = SessionSection(
        id: sectionId,
        sessionId: sessionId,
        userId: userId,
        gigApp: gigApp,
        status: (localState['isPaused'] == true) ? 'paused' : 'active',
        startTime: DateTime.parse(startTimeStr),
        totalMiles: (localState['totalSectionMiles'] as double?) ?? 0.0,
        // BUG FIX #3: sin esto, la base de duración confirmada se perdía en
        // cada recuperación 100% offline y el tiempo volvía a arrancar de
        // cero — exactamente el bug de "la pausa no sobrevive un reinicio".
        totalDurationSeconds: localState['sectionDurationSeconds'] as int?,
      );
      return true;
    } catch (e) {
      _logError('LOCAL_SECTION_HYDRATE_ERROR', e.toString());
      return false;
    }
  }

  static void _applyRecoveredCheckpointFields(Map<String, dynamic> localState) {
    activeSessionId = localState['sessionId'];
    _totalSessionMiles = localState['totalSessionMiles'] ?? 0.0;
    _totalSectionMiles = localState['totalSectionMiles'] ?? 0.0;
    currentGigApp = localState['gigApp'];
    currentState = (localState['isPaused'] == true)
        ? TrackingState.paused
        : TrackingState.running;

    // BUG FIX #3: el reloj de manejo activo se resetea a "ahora" al
    // recuperar — no hace falta reconstruir pausas históricas porque la
    // base (activeSection.totalDurationSeconds) ya viene descontada, tanto
    // si se hidrató localmente como desde la DB.
    //
    // BUG FIX (reportado en vivo: cerré la app deslizándola y el timer de la
    // notificación y el de la app quedaron desincronizados): "ahora" a secas
    // perdía todo el tiempo manejado desde el último inicio/reanudación --
    // una duración de 3 h sin pausas volvía a 00:00:00. Ahora se restaura el
    // inicio real del tramo guardado en el checkpoint (ver
    // run_segment_anchor.dart), el mismo instante del que parte el cronómetro
    // de la notificación.
    _runSegmentStartedAt = currentState == TrackingState.running
        ? restoreRunSegmentStart(
            now: DateTime.now(),
            persistedMs: localState['runSegmentStartedAtMs'] as int?,
            sectionStart: activeSection?.startTime,
            baseSeconds: activeSection?.totalDurationSeconds ?? 0,
          )
        : null;
  }

  // BUG FIX (hallazgo nuevo, encontrado al arreglar stopTracking): antes
  // devolvía Future<void> y tragaba su propia excepción -- stopTracking()
  // la llamaba sin chequear el resultado y seguía de largo marcando la
  // SESIÓN como cerrada aunque esta sección jamás se hubiera cerrado en
  // DB. Eso dejaba una sesión "closed" con una sección todavía
  // 'active'/'paused' adentro -- inconsistencia silenciosa que nunca se
  // hubiera notado en la UI. Ahora devuelve bool y stopTracking() aborta
  // si esto falla, en vez de seguir de largo.
  static Future<bool> endCurrentSection({DateTime? endedAt}) async {
    if (activeSection == null) return true;

    try {
      // BUG FIX: total_duration_seconds nunca se guardaba aquí — solo se
      // guardaba al pausar. Una sección que nunca se pausó quedaba con 0
      // para siempre. Ahora se calcula igual que en pauseTracking.
      // The time parked before the phone closed the trip is not driving time.
      // (A paused trip's clock already stopped: there is nothing to take off.)
      final idle = endedAt == null || currentState != TrackingState.running
          ? Duration.zero
          : DateTime.now().difference(endedAt);
      final elapsedSeconds = (elapsedSectionDuration - idle).inSeconds.clamp(0, 1 << 31);

      // BUG FIX: end_latitude/end_longitude nunca se llenaban en el flujo
      // real (SectionTrackingService.finalizeSection sí lo hacía, pero es
      // código muerto que nada invoca). Usamos la última posición válida
      // que tiene el motor antifraude como coordenada de cierre.
      var endLat = AntifraudEngine.lastLat;
      var endLng = AntifraudEngine.lastLng;
      if (endLat == null || endLng == null) {
        // The engine's memory is per isolate: fall back to the last valid fix
        // any isolate saved, then to the phone's last known position.
        final last = await _lastKnownFix();
        endLat = last?.lat;
        endLng = last?.lng;
      }

      // REAL BUG (found in prod data 2026-09-29): after a gig-app switch
      // the last section was saved with the WHOLE trip's miles (e.g.
      // sections 9.56 + 165.30 on a 165.30 mi trip), double-counting the
      // switched sections in History and the per-app IRS breakdown. The
      // switched sections' own miles are stored correctly by
      // switch_gig_app_section, and _totalSessionMiles matches the trip
      // total -- so the last section can never be more than the trip
      // total minus what the earlier sections already hold.
      var sectionMiles = _totalSectionMiles;
      try {
        final earlier = await Supabase.instance.client
            .from('session_sections')
            .select('total_miles')
            .eq('session_id', activeSection!.sessionId)
            .neq('id', activeSection!.id);
        final earlierMiles = (earlier as List).fold<double>(
          0,
          (sum, s) => sum + ((s['total_miles'] as num?)?.toDouble() ?? 0),
        );
        if (earlier.isNotEmpty) {
          final remaining = _totalSessionMiles - earlierMiles;
          if (sectionMiles > remaining) {
            sectionMiles = remaining < 0 ? 0 : remaining;
          }
        }
      } catch (e) {
        _logError('SECTION_MILES_CAP_ERROR', e.toString());
      }

      await Supabase.instance.client
          .from("session_sections")
          .update({
            "section_status": "closed",
            "end_time": (endedAt ?? DateTime.now()).toUtc().toIso8601String(),
            "total_miles": sectionMiles,
            "total_duration_seconds": elapsedSeconds,
            "end_latitude": endLat,
            "end_longitude": endLng,
          })
          .eq("id", activeSection!.id);

      final closedSectionId = activeSection!.id;
      activeSection = null;
      // The car is parked here: the next automatic trip starts from this point.
      if (endLat != null && endLng != null) {
        try {
          final prefs = await SharedPreferences.getInstance();
          await prefs.setString(_parkingPrefKey, '$endLat,$endLng,${DateTime.now().millisecondsSinceEpoch}');
          // A new parking spot: an old "the car left" mark is about the one before.
          await prefs.remove(_parkingLeftPrefKey);
        } catch (e) {
          _logError('PARKING_SAVE_ERROR', e.toString());
        }
      }
      // Street addresses of the start and end, looked up on the phone once.
      unawaited(TripAddressService.fillSection(closedSectionId));

      try {
        await LocalStorageService.clearAllCheckpoint();
      } catch (e) {
        _logError('SECTION_END_SIDE_EFFECT_ERROR', e.toString());
      }

      return true;
    } catch (e) {
      _logError('SECTION_END_ERROR', e.toString());
      return false;
    }
  }

  // BUG FIX (real crash found in production via CGC Core monitoring, 92
  // occurrences in under an hour on 2026-09-10, "Null check operator used
  // on a null value" at this method): this whole method reads the mutable
  // static fields (activeSection, activeSessionId) repeatedly across
  // multiple `await` points. processGpsTick fires on every GPS tick while
  // a trip is running -- if the user pauses/ends the trip (or a recovery
  // cycle resets state) WHILE one of this method's own awaited DB calls is
  // still in flight, activeSection/activeSessionId can go null mid-
  // function, and the next `!` on them throws. The first two blocks below
  // (total_miles update, GPS_TICK audit log) also had NO try/catch at all
  // -- unlike every other block in this method -- so both that race AND
  // an ordinary network hiccup here were escaping uncaught (confirmed
  // live: the same monitoring table is full of raw ClientException/
  // SocketException reports pointing at this exact method for the plain
  // network-flake case). Fix: snapshot both into local, non-null
  // variables ONCE at entry, use only the locals for the rest of the
  // method (immune to a concurrent state change), and wrap every DB call
  // in try/catch, matching the "must never interrupt mileage tracking"
  // discipline the later blocks already documented but the first two
  // never actually followed.
  static Future<void> _smartSync(
    double score, {
    required double latitude,
    required double longitude,
    required double speed,
  }) async {
    final now = DateTime.now().toUtc();
    final section = activeSection;
    final sessionId = activeSessionId;
    if (section == null || sessionId == null) return;

    if (now.difference(_lastDbUpdateTime).inSeconds >= 10) {
      _lastDbUpdateTime = now;
      try {
        await Supabase.instance.client
            .from("session_sections")
            .update({"total_miles": _totalSectionMiles, if (_activeSyncPending) ..._activeAgain})
            .eq("id", section.id);
        _activeSyncPending = false;
      } catch (e) {
        _logError('MILES_SYNC_ERROR', e.toString());
      }
    }

    if (now.difference(_lastAuditLogTime).inSeconds >= 30) {
      _lastAuditLogTime = now;
      try {
        await AuditService.logEvent(
          sessionId: sessionId,
          sectionId: section.id,
          eventType: "GPS_TICK",
          payload: {"score": score, "miles": _totalSessionMiles},
        );
      } catch (e) {
        _logError('GPS_TICK_AUDIT_ERROR', e.toString());
      }
    }

    // Fleet Phase 5: live map. Fleet-only (update_vehicle_location itself
    // also no-ops on a Gig vehicle server-side, but skipping the call
    // entirely here avoids a useless round-trip on every Gig trip tick).
    // Failures are swallowed -- a live-map write is not trip-critical, and
    // must never be able to interrupt mileage tracking the way a thrown
    // exception here would (this whole method is awaited from
    // processGpsTick's hot path).
    if (activeOrganizationId != null &&
        activeVehicleId != null &&
        now.difference(_lastLocationUpdateTime).inSeconds >= 15) {
      _lastLocationUpdateTime = now;
      try {
        await Supabase.instance.client.rpc(
          'update_vehicle_location',
          params: {
            'p_vehicle_id': activeVehicleId,
            'p_latitude': latitude,
            'p_longitude': longitude,
            'p_speed': speed,
          },
        );
      } catch (e) {
        _logError('LIVE_LOCATION_SYNC_ERROR', e.toString());
      }
    }

    // Continuous GPS trail for the trip -- originally Fleet-only (IFTA
    // state-mileage attribution, Phase 6), now extended to EVERY trip
    // (explicit user request, 2026-09-20: "esto se va a extender a Gig
    // también") to power live route-drawing on the map and the web
    // Report Portal's per-trip route image. Throttled to 60s, same as
    // before -- neither use case needs tighter resolution than that.
    //
    // BUG FIX / architecture change (same request): no longer a direct
    // client insert into session_gps_breadcrumbs. Routed through the
    // ingest-gps-breadcrumb edge function instead ("lanzar un servidor,
    // que es el que recibirá estas coordenadas limpias y de allí se
    // enviará a Supabase") -- it verifies the caller's JWT, looks up
    // organization_id/vehicle_id from the session row server-side (never
    // trusts them from the client), and drops obviously-invalid fixes
    // before they ever reach the table. Failures are swallowed for the
    // same reason as the blocks above: not trip-critical, must never
    // interrupt mileage tracking itself.
    // 2026-10-04: gig trips draw their route from RouteRecorder's polyline,
    // so their breadcrumb drops to one every 5 min (still enough for the
    // abandoned-trip check); fleet trips keep 60 s (IFTA state miles, idle,
    // fuel anomalies are computed from breadcrumbs).
    final breadcrumbEverySeconds = activeOrganizationId != null ? 60 : 300;
    if (now.difference(_lastBreadcrumbTime).inSeconds >= breadcrumbEverySeconds) {
      _lastBreadcrumbTime = now;
      try {
        await Supabase.instance.client.functions.invoke(
          'ingest-gps-breadcrumb',
          body: {
            'session_id': sessionId,
            'section_id': section.id,
            'latitude': latitude,
            'longitude': longitude,
            'recorded_at': now.toIso8601String(),
          },
        );
      } catch (e) {
        _logError('BREADCRUMB_SYNC_ERROR', e.toString());
      }
    }

    // Driver safety events (harsh braking / hard acceleration / speeding)
    // -- see driver_safety_monitor.dart's own header comment for why this
    // is a separate class from AntifraudEngine. Fleet-only, same gate as
    // the two blocks above, but deliberately UNthrottled (unlike
    // breadcrumbs/live-location) -- a harsh-braking episode needs
    // per-tick evaluation, not a once-every-15-60s sample. _smartSync
    // itself is only reached from processGpsTick after result.isValid
    // already gated it (see processGpsTick's own early return), so no
    // extra validity check is needed here.
    if (activeOrganizationId != null && activeVehicleId != null) {
      final safetyEvent = DriverSafetyMonitor.evaluate(
        speed: speed,
        timestamp: now,
      );
      if (safetyEvent != null) {
        // Real fix (explicit user request, 2026-09-18): 'speeding' used
        // to be logged purely off DriverSafetyMonitor's fixed ~75mph
        // ceiling -- that ceiling now only marks a CANDIDATE. Confirm it
        // against the real posted limit for this exact spot before
        // deciding whether to actually write the event. Harsh
        // braking/hard acceleration aren't road-limit events, so they
        // skip this entirely and log exactly as before.
        double? speedLimitMps;
        String? speedLimitSource;
        var shouldLog = true;

        if (safetyEvent.type == 'speeding') {
          final limitResult = await SpeedLimitService.lookup(
            latitude: latitude,
            longitude: longitude,
          );
          final confirmedLimitMps = limitResult.limitMps;
          if (confirmedLimitMps != null) {
            speedLimitMps = confirmedLimitMps;
            speedLimitSource = limitResult.source;
            // 10% tolerance over the real posted limit -- the same
            // margin real-world speed-enforcement/telematics products
            // use, so a driver doing 57 in a 55 doesn't get flagged for
            // GPS/rounding noise while someone genuinely speeding still
            // does.
            shouldLog = safetyEvent.speedMps > confirmedLimitMps * 1.10;
          } else {
            // No tagged road found nearby, or the lookup failed/timed
            // out -- never silently drop a real candidate just because
            // enrichment didn't come back; fall back to the original
            // fixed-threshold judgment, honestly labeled as such.
            speedLimitSource = 'fixed_fallback';
          }
        }

        if (shouldLog) {
          try {
            await Supabase.instance.client.from('driver_safety_events').insert({
              'organization_id': activeOrganizationId,
              'vehicle_id': activeVehicleId,
              'user_id': Supabase.instance.client.auth.currentUser!.id,
              'session_id': sessionId,
              'section_id': section.id,
              'event_type': safetyEvent.type,
              'speed_mps': safetyEvent.speedMps,
              'speed_limit_mps': speedLimitMps,
              'speed_limit_source': speedLimitSource,
              'latitude': latitude,
              'longitude': longitude,
              'recorded_at': now.toIso8601String(),
            });
          } catch (e) {
            _logError('SAFETY_EVENT_SYNC_ERROR', e.toString());
          }
        }
      }
    }
  }

  /// After a trip is recovered (app restarted, or the background GPS
  /// isolate woke up): the vehicle/fleet of the trip were never restored,
  /// so the live map and safety events silently stopped for the rest of
  /// the trip (found 2026-09-30). Read them back from the session row,
  /// then make sure the heartbeat runs.
  static Future<void> _resumeLiveHeartbeat() async {
    final sessionId = activeSessionId;
    if (sessionId != null && (activeVehicleId == null || activeOrganizationId == null)) {
      try {
        final row = await Supabase.instance.client
            .from('sessions')
            .select('vehicle_id, organization_id')
            .eq('id', sessionId)
            .maybeSingle();
        activeVehicleId ??= row?['vehicle_id'] as String?;
        activeOrganizationId ??= row?['organization_id'] as String?;
      } catch (e) {
        _logError('RECOVER_TRIP_VEHICLE_ERROR', e.toString());
      }
    }
    if (_liveHeartbeat?.isActive ?? false) return;
    _startLiveHeartbeat();
  }

  static void _startLiveHeartbeat() {
    _liveHeartbeat?.cancel();
    if (activeOrganizationId == null || activeVehicleId == null) return;
    _sendHeartbeatLocation(force: true);
    _liveHeartbeat = Timer.periodic(const Duration(seconds: 60), (_) => _sendHeartbeatLocation());
  }

  static Future<void> _sendHeartbeatLocation({bool force = false}) async {
    final vehicleId = activeVehicleId;
    if (vehicleId == null || activeOrganizationId == null) return;
    if (!force && DateTime.now().difference(_lastLocationUpdateTime).inSeconds < 55) return;
    try {
      final pos = await geo.Geolocator.getLastKnownPosition() ??
          await geo.Geolocator.getCurrentPosition(
            locationSettings: const geo.LocationSettings(
              accuracy: geo.LocationAccuracy.high,
              timeLimit: Duration(seconds: 15),
            ),
          );
      _lastLocationUpdateTime = DateTime.now();
      await Supabase.instance.client.rpc(
        'update_vehicle_location',
        params: {
          'p_vehicle_id': vehicleId,
          'p_latitude': pos.latitude,
          'p_longitude': pos.longitude,
          'p_speed': pos.speed < 0 ? 0 : pos.speed,
        },
      );
    } catch (e) {
      _logError('LIVE_LOCATION_HEARTBEAT_ERROR', e.toString());
    }
  }

  static DateTime _lastFixWrite = DateTime.fromMillisecondsSinceEpoch(0);

  /// Saves the last valid fix (at most every 10 s) so the end point of a trip
  /// exists even when the isolate that closes it never saw a fix.
  static Future<void> _rememberFix(double lat, double lng) async {
    final now = DateTime.now();
    if (now.difference(_lastFixWrite) < const Duration(seconds: 10)) return;
    _lastFixWrite = now;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setDouble('trip_last_fix_lat', lat);
      await prefs.setDouble('trip_last_fix_lng', lng);
    } catch (_) {}
  }

  static Future<({double lat, double lng})?> _lastKnownFix() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      final lat = prefs.getDouble('trip_last_fix_lat');
      final lng = prefs.getDouble('trip_last_fix_lng');
      if (lat != null && lng != null) return (lat: lat, lng: lng);
    } catch (_) {}
    try {
      final pos = await geo.Geolocator.getLastKnownPosition();
      if (pos != null) return (lat: pos.latitude, lng: pos.longitude);
    } catch (_) {}
    return null;
  }

  static double _calculateHaversine(
    double lat1,
    double lon1,
    double lat2,
    double lon2,
  ) {
    const r = 6371000.0;
    final dLat = (lat2 - lat1) * pi / 180.0;
    final dLon = (lon2 - lon1) * pi / 180.0;
    final a =
        sin(dLat / 2) * sin(dLat / 2) +
        cos(lat1 * pi / 180.0) *
            cos(lat2 * pi / 180.0) *
            sin(dLon / 2) *
            sin(dLon / 2);
    return r * 2 * atan2(sqrt(a), sqrt(1 - a));
  }

  static void _logDebug(String event, String message) =>
      debugPrint('[ControlMiles] $event: $message');

  static void _logError(String event, String message) =>
      debugPrint('[ControlMiles ERROR] $event: $message');
}

/// Why a trip ended, as saved in sessions.end_reason (2026-12-06, owner: the database
/// must know whether the driver or the phone did it). The hourly clean-up job writes
/// 'abandoned' itself.
class TripEndReason {
  TripEndReason._();

  /// The driver tapped End trip.
  static const String manual = 'manual';

  /// The phone ended it after the car stood still (TripInactivity).
  static const String still = 'still';

  /// The app found it open with nothing running and closed it.
  static const String interrupted = 'interrupted';
}

/// Why a segment is paused, as saved in session_sections.pause_reason (null while
/// it runs).
class TripPauseReason {
  TripPauseReason._();

  /// The driver tapped Pause.
  static const String manual = 'manual';

  /// The phone paused it: location services were turned off.
  static const String gpsOff = 'gps_off';

  /// The phone paused it: the location permission was taken away.
  static const String locationPermissionOff = 'location_permission_off';

  /// Resume could not start the GPS, so the segment stayed paused.
  static const String resumeFailed = 'resume_failed';
}
