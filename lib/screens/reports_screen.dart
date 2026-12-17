// Olympus Mont Systems LLC - ControlMiles
// lib/screens/reports_screen.dart
// Dark mode · Real DB data (sessions + session_sections) · Clean i18n

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:provider/provider.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:intl/intl.dart';

import '../logic/app_state.dart';
import '../logic/simple_mode.dart';
import '../i18n/app_texts.dart';
import '../models/tracking_session.dart';
import '../models/session_section.dart';
import '../models/gig_app.dart';
import '../models/vehicle.dart';
import '../routes/app_routes.dart';
import '../services/report_service.dart';
import '../services/toll_service.dart';
import '../widgets/cm_card_header.dart';
import '../widgets/pinned_bar.dart';
import '../widgets/simple_mode_banner.dart';
import '../widgets/full_bleed.dart';
import '../widgets/trip_route_image.dart';
import '../utils/duration_format.dart';
import '../onboarding/product_tour.dart';

class ReportsScreen extends StatefulWidget {
  const ReportsScreen({super.key});

  // BUG FIX (pedido explícito, 2026-09-21): "tenemos un aviso [de resumen
  // semanal] y al tocarlo no hay ningún resumen de la semana que lo
  // respalde". La notificación de resumen semanal (notification_service.dart,
  // domingos ~8pm) ya navegaba acá al tocarla, pero Reports abre por
  // defecto con los ÚLTIMOS 12 MESES -- nada relacionado con "esta semana".
  // Esta constante es el contrato compartido entre ambos archivos: pasada
  // como `arguments` en el pushNamed, hace que ESTA apertura puntual arranque
  // acotada al lunes-hoy de la semana en curso en vez del rango de 12 meses,
  // sin tocar el comportamiento normal de Reports abierto desde el drawer/
  // bottom nav (arguments es null ahí, cae al default de siempre).
  static const String argThisWeek = 'this_week';

  @override
  State<ReportsScreen> createState() => _ReportsScreenState();
}

class _ReportsScreenState extends State<ReportsScreen> {
  bool    _isLoading       = false;
  String? _progressMessage;
  bool    _isThisWeekView  = false;
  bool    _routeArgsApplied = false;

  // BUG FIX (pedido explícito): el rango por defecto al abrir Reports pasa
  // de "últimos 3 meses" a "últimos 12 meses" -- mismo motivo que el fix
  // de History (365 días en vez de 30): con el nuevo divisor de mes, un
  // rango de solo 3 meses casi nunca mostraba más de 2-3 secciones de mes
  // agrupadas. Se recalcula respecto a DateTime.now() cada vez que se crea
  // la pantalla, igual que el rolling window de History — no es una fecha
  // fija guardada. El selector de fechas manual (icono de calendario en el
  // AppBar, más abajo en build()) NO se ve afectado por este cambio: sigue
  // permitiendo elegir cualquier rango desde 2024 hasta hoy, sin truncar
  // el historial (que se conserva íntegro en la DB, sin borrado, para
  // sustentar 3+ años de reportes ante el IRS).
  DateTimeRange _dateRange = DateTimeRange(
    start: _subtractMonths(DateTime.now(), 12),
    end:   DateTime.now(),
  );

  /// Resta `months` meses de forma calendario-exacta (no una aproximación
  /// de N días), ajustando el día si el mes destino tiene menos días
  /// (ej.: 31 de mayo - 3 meses = 28/29 de febrero, no un desborde a marzo).
  static DateTime _subtractMonths(DateTime date, int months) {
    var year = date.year;
    var month = date.month - months;
    while (month <= 0) {
      month += 12;
      year -= 1;
    }
    final lastDayOfTargetMonth = DateTime(year, month + 1, 0).day;
    final day = date.day > lastDayOfTargetMonth ? lastDayOfTargetMonth : date.day;
    return DateTime(year, month, day, date.hour, date.minute, date.second);
  }

  List<TrackingSession>                     _sessions = [];
  Map<String, List<SessionSection>>         _sections = {};
  // sessions.map_token per trip: the PDF's route images (2026-10-04).
  Map<String, String>                       _mapTokens = {};
  // Trips whose route map is open (loaded only on tap, like History was).
  final Set<String>                         _openMaps = {};
  // BUG FIX (pedido explícito): el reporte nunca mostraba qué vehículo(s)
  // se usaron -- resuelto acá a partir de los sessions.vehicle_id
  // realmente presentes en el rango cargado (no assume un único vehículo
  // "activo": si el usuario cambió de auto dentro del período, todos
  // aparecen). Incluye vehículos archivados -- el historial de un auto que
  // ya no se usa sigue siendo real evidencia del período reportado.
  List<Vehicle>                             _vehiclesUsed = [];
  double?                                   _periodCheckpointStart;
  // First odometer reading ever captured per vehicle (2026-10-05): the
  // vehicle's own `odometer` column is its CURRENT reading, so it can't be
  // shown as the starting one.
  Map<String, ({double value, DateTime? at})> _firstOdometerByVehicle = {};
  double?                                   _periodCheckpointEnd;

  // ── NUEVO: card Summary (total del día, pedido explícito) ──
  // BUG FIX (mismo criterio que dashboard_screen.dart): este total es del
  // DÍA CALENDARIO en curso, independiente de _dateRange (el filtro de
  // fechas de esta pantalla) -- no tiene sentido que "el total de hoy"
  // cambie según qué rango histórico esté mirando el usuario. Fetch propio,
  // no reutiliza _sessions. Se refresca solo (DateTime.now() se re-evalúa
  // cada vez que _loadTodaySummary corre -- pull-to-refresh, cambio de
  // rango, o volver a abrir la pantalla), efectivamente "resetea" a las
  // 12am porque la ventana de la query siempre arranca en la medianoche
  // local del momento en que se ejecuta.
  double _todayMiles = 0.0;
  int _todayDurationSec = 0;
  bool _summaryLoading = true;

  // BUG FIX (pedido explícito): el card Summary solo mostraba el total del
  // día -- no había ningún total acumulado visible en Reports (History sí
  // lo tiene, ver su propio card "LAST 12 MONTHS"). Estos NO se resetean a
  // medianoche como _todayMiles/_todayDurationSec -- son la suma de
  // _sessions, que ya está cargada para _dateRange (por defecto los
  // últimos 12 meses, o el rango que el usuario elija con el selector de
  // calendario), sin fetch adicional.
  double _periodTotalMiles = 0.0;
  int _periodTotalDurationSec = 0;

  @override
  void initState() {
    super.initState();
    _tourScope.register();
    // BUG FIX (ver ReportsScreen.argThisWeek arriba): la carga inicial ya
    // no dispara acá -- depende de si esta apertura trae el argumento
    // "esta semana" o no, y `ModalRoute.of(context)` solo está disponible
    // una vez que el widget tiene un BuildContext adjunto al árbol de
    // rutas, lo que pasa recién en didChangeDependencies, no en initState.
  }

  // Product tour (2026-10-11): this screen's tips the first time it opens.
  final _tourScope = TourScope('reports');
  String get _tour => _tourScope.name;
  final _tRange = GlobalKey();
  final _tSummary = GlobalKey();
  final _tPdf = GlobalKey();
  bool _tourChecked = false;

  void _startTour({bool force = false}) {
    ProductTour.run(context,
        id: TourIds.reports, scope: _tour, keys: [_tRange, _tSummary, _tPdf], force: force);
  }

  @override
  void dispose() {
    _tourScope.unregister();
    super.dispose();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_routeArgsApplied) return;
    _routeArgsApplied = true;

    final args = ModalRoute.of(context)?.settings.arguments;
    if (args == ReportsScreen.argThisWeek) {
      _isThisWeekView = true;
      _dateRange = _thisWeekRange();
    }

    _loadSessions();
    _loadTodaySummary();
    _loadSimpleReportState();
  }

  /// Simple mode: whether the one emailed report was already used (null = unknown).
  bool? _simpleReportSent;

  Future<void> _loadSimpleReportState() async {
    final user = Supabase.instance.client.auth.currentUser;
    if (user == null || !context.read<AppState>().isSimpleMode) return;
    try {
      final row = await Supabase.instance.client
          .from('simple_mode_reports')
          .select('user_id')
          .eq('user_id', user.id)
          .maybeSingle();
      if (mounted) setState(() => _simpleReportSent = row != null);
    } catch (_) {}
  }

  /// Lunes (ISO) de la semana en curso hasta hoy -- mismo criterio de
  /// "lunes=inicio de semana" que odometer_capture_service.dart's mondayOf()
  /// ya usa para los checkpoints semanales de odómetro, para que "esta
  /// semana" signifique lo mismo en toda la app.
  static DateTimeRange _thisWeekRange() {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final monday = today.subtract(Duration(days: today.weekday - 1));
    return DateTimeRange(start: monday, end: now);
  }

  Future<void> _loadTodaySummary() async {
    try {
      final user = Supabase.instance.client.auth.currentUser;
      if (user == null) {
        if (mounted) setState(() => _summaryLoading = false);
        return;
      }

      final nowLocal = DateTime.now();
      final todayMidnightLocal =
          DateTime(nowLocal.year, nowLocal.month, nowLocal.day, 0, 0, 0);
      final windowStartUtc = todayMidnightLocal.toUtc();

      final rows = await Supabase.instance.client
          .from('sessions')
          .select('total_miles, total_duration_seconds')
          .eq('user_id', user.id)
          // Personal trips only: fleet trips live in ControlMiles Fleet.
          .isFilter('organization_id', null)
          .eq('is_closed', true)
          .gte('start_time', windowStartUtc.toIso8601String());

      final list = List<Map<String, dynamic>>.from(rows);
      final miles = list.fold<double>(0.0,
          (acc, r) => acc + ((r['total_miles'] as num?)?.toDouble() ?? 0.0));
      final durationSec = list.fold<int>(
          0, (acc, r) => acc + ((r['total_duration_seconds'] as int?) ?? 0));

      if (mounted) {
        setState(() {
          _todayMiles = miles;
          _todayDurationSec = durationSec;
          _summaryLoading = false;
        });
      }
    } catch (e) {
      debugPrint('[ReportsScreen] Today summary load error: $e');
      if (mounted) setState(() => _summaryLoading = false);
    }
  }

  // ════════════════════════════════════════════════════════════
  // DATA
  // ════════════════════════════════════════════════════════════
  Future<void> _loadSessions() async {
    setState(() => _isLoading = true);

    try {
      final user = Supabase.instance.client.auth.currentUser;
      if (user == null) return;

      // Simple mode shows only the last 30 days (every trip stays saved).
      final floor = context.read<AppState>().historyFloor;
      final clampedStart = SimpleMode.clampStart(_dateRange.start, floor);
      if (clampedStart != _dateRange.start) {
        _dateRange = DateTimeRange(start: clampedStart, end: _dateRange.end);
      }

      // Pages of 500 so a long history ("Total trips") is never cut at the server's row cap.
      final sessionsRaw = <dynamic>[];
      for (var from = 0;; from += 500) {
        final page = await Supabase.instance.client
          .from('sessions')
          // Sections embedded in the same request. REAL BUG (found live
          // 2026-09-29, ~25 s on a Galaxy S24+): this used to fetch each
          // trip's sections in its own sequential query -- 106 trips meant
          // 106 network round trips before anything rendered.
          .select('*, session_sections(*)')
          .eq('user_id', user.id)
          // Personal trips only: fleet trips live in ControlMiles Fleet.
          .isFilter('organization_id', null)
          .eq('is_closed', true)
          .gte('start_time', _dateRange.start.toIso8601String())
          .lte('start_time',
              _dateRange.end.add(const Duration(days: 1)).toIso8601String())
          .order('start_time', ascending: false)
          .range(from, from + 499);
        sessionsRaw.addAll(page as List);
        if (page.length < 500) break;
      }

      final sessionRows = sessionsRaw.cast<Map<String, dynamic>>();
      final sessions = sessionRows.map(TrackingSession.fromMap).toList();

      final sectionsMap = <String, List<SessionSection>>{};
      final mapTokens = <String, String>{};
      for (final row in sessionRows) {
        final session = TrackingSession.fromMap(row);
        final mapToken = row['map_token'] as String?;
        if (mapToken != null) mapTokens[session.id] = mapToken;
        final raw = List<Map<String, dynamic>>.from(
          row['session_sections'] as List? ?? const [],
        )..sort((a, b) => (a['start_time'] as String? ?? '')
            .compareTo(b['start_time'] as String? ?? ''));

        // BUG FIX: este filtro pedía section_status='closed' directo a la
        // DB, ignorando el status 'switched' (secciones cerradas por
        // cambio de gig app, no por fin de viaje — ver fix #2, switch
        // atómico). El modelo SessionSection.isClosed ya sabe tratar
        // 'closed' y 'switched' como "sección terminada" (así lo usa
        // History); acá se filtraba aparte con una lista de statuses
        // distinta y desactualizada. Ahora usa la misma fuente de verdad
        // en vez de duplicarla, para no volver a desincronizarse.
        sectionsMap[session.id] = raw
            .map(SessionSection.fromMap)
            .where((s) => s.isClosed)
            .toList();
      }

      // No miles, no trip (app rule; the web Report Portal already filters
      // the same way): legacy trips with < 0.05 mi -- from before the rule
      // existed -- stay out of the list, the trip count and the PDF.
      sessions.removeWhere((s) {
        final secs = sectionsMap[s.id] ?? const <SessionSection>[];
        final sum = secs.fold<double>(0, (acc, x) => acc + x.totalMiles);
        return (sum > 0 ? sum : s.totalMiles) < 0.05;
      });

      final vehicleIds = sessions
          .map((s) => s.vehicleId)
          .whereType<String>()
          .toSet()
          .toList();

      List<Vehicle> vehiclesUsed = [];
      if (vehicleIds.isNotEmpty) {
        final vehiclesRaw = await Supabase.instance.client
            .from('vehicles')
            .select()
            .inFilter('id', vehicleIds);
        vehiclesUsed = (vehiclesRaw as List)
            .map((v) => Vehicle.fromMap(v as Map<String, dynamic>))
            .toList();
      }

      // Weekly odometer checkpoint (2026-09-03): a session's own
      // end_odometer_value is no longer written going forward (see
      // TrackingActionButton._handleEndTrip) -- the report's real ODOMETER
      // EVIDENCE now comes from vehicle_odometer_checkpoints instead.
      // Window is (report start - 6 days) so a week that started just
      // before the report's own date range but whose end falls inside it
      // is still picked up. Earliest week's start / latest week's end
      // among the vehicles actually used in this range.
      double? periodCheckpointStart;
      double? periodCheckpointEnd;
      if (vehicleIds.isNotEmpty) {
        final checkpointsRaw = await Supabase.instance.client
            .from('vehicle_odometer_checkpoints')
            .select('week_start_date, start_odometer_value, end_odometer_value')
            .inFilter('vehicle_id', vehicleIds)
            .gte('week_start_date',
                _dateRange.start.subtract(const Duration(days: 6)).toIso8601String().split('T')[0])
            .lte('week_start_date', _dateRange.end.toIso8601String().split('T')[0])
            .order('week_start_date', ascending: true);

        final checkpoints = checkpointsRaw as List;
        for (final row in checkpoints) {
          final startVal = row['start_odometer_value'];
          if (startVal != null && periodCheckpointStart == null) {
            periodCheckpointStart = (startVal as num).toDouble();
          }
          final endVal = row['end_odometer_value'];
          if (endVal != null) {
            periodCheckpointEnd = (endVal as num).toDouble();
          }
        }
      }

      final firstOdometerByVehicle = <String, ({double value, DateTime? at})>{};
      if (vehicleIds.isNotEmpty) {
        final firstRaw = await Supabase.instance.client
            .from('vehicle_odometer_checkpoints')
            .select('vehicle_id, week_start_date, start_odometer_value, start_captured_at')
            .inFilter('vehicle_id', vehicleIds)
            .not('start_odometer_value', 'is', null)
            .order('week_start_date', ascending: true);
        for (final row in firstRaw as List) {
          final vid = row['vehicle_id'] as String;
          if (firstOdometerByVehicle.containsKey(vid)) continue;
          firstOdometerByVehicle[vid] = (
            value: (row['start_odometer_value'] as num).toDouble(),
            at: DateTime.tryParse((row['start_captured_at'] ?? row['week_start_date'] ?? '') as String),
          );
        }
      }

      final periodMiles = sessions.fold<double>(
          0.0, (acc, s) => acc + s.totalMiles);
      final periodDurationSec = sessions.fold<int>(
          0, (acc, s) => acc + (s.effectiveDurationSeconds ?? 0));

      if (mounted) {
        setState(() {
          _sessions = sessions;
          _sections = sectionsMap;
          _mapTokens = mapTokens;
          _vehiclesUsed = vehiclesUsed;
          _periodCheckpointStart = periodCheckpointStart;
          _periodCheckpointEnd = periodCheckpointEnd;
          _firstOdometerByVehicle = firstOdometerByVehicle;
          _periodTotalMiles = periodMiles;
          _periodTotalDurationSec = periodDurationSec;
        });
      }
    } catch (e) {
      debugPrint('[ReportsScreen] Load error: $e');
      if (mounted) {
        _showSnack(
            context.read<AppState>().tr('something_went_wrong'),
            error: true);
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  // ════════════════════════════════════════════════════════════
  // PDF EXPORT
  // BUG FIX (pedido explícito): se eliminó la generación de PDF por
  // sesión individual — ahora solo existe un PDF global, que cubre TODAS
  // las sesiones actualmente cargadas en pantalla (es decir, el rango de
  // fechas ya filtrado por _dateRange / el selector de calendario del
  // AppBar). "Parcial" = ese rango filtrado; no se agregó un selector
  // nuevo de sesiones porque el date-range picker que ya existe cumple
  // ese rol.
  // ════════════════════════════════════════════════════════════
  /// "Generate report" asks for the format first (2026-11-09).
  Future<void> _chooseReportFormat(AppState appState) async {
    final format = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(appState.tr('report_choose_format'),
                  style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
            ),
            ListTile(
              leading: Icon(Icons.picture_as_pdf_rounded, color: Colors.red.shade700),
              title: const Text('PDF'),
              subtitle: Text(appState.tr('report_format_pdf_desc')),
              onTap: () => Navigator.pop(ctx, 'pdf'),
            ),
            ListTile(
              leading: const Icon(Icons.table_chart_rounded, color: Color(0xFF2C6C99)),
              title: const Text('CSV'),
              subtitle: Text(appState.tr('report_format_csv_desc')),
              onTap: () => Navigator.pop(ctx, 'csv'),
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (format == null || !mounted) return;
    await (format == 'csv' ? _exportCsv(appState) : _exportGlobalPdf(appState));
  }

  Future<void> _exportCsv(AppState appState) async {
    if (!await _exportAllowed(appState) || !mounted) return;
    setState(() {
      _isLoading       = true;
      _progressMessage = appState.tr('generating_report_progress');
    });
    try {
      await ReportService.shareCsvReport(
        sessions:          _sessions,
        sectionsBySession: _sections,
        dateRange:         _dateRange,
        mileageMethod:     appState.mileageMethod,
        vehiclesUsed:      _vehiclesUsed,
        periodCheckpointStart: _periodCheckpointStart,
        periodCheckpointEnd:   _periodCheckpointEnd,
        // Read now, and a failure stops the export: a report that quietly left the tolls
        // out would look complete.
        tolls:                 await TollService.all(),
      );
      if (mounted) _showSnack(appState.tr('report_generated'));
    } catch (e) {
      debugPrint('[ReportsScreen] CSV error: $e');
      if (mounted) _showSnack('${appState.tr('error')}: $e', error: true);
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _exportGlobalPdf(AppState appState) async {
    if (!await _exportAllowed(appState) || !mounted) return;

    setState(() {
      _isLoading       = true;
      // BUG FIX (2026-08-29): 'generating_report' was never defined in ANY
      // language file either -- see the 'no_trips_yet' comment below, same
      // root cause. New real key, translated into all 6 fully-covered
      // languages (no existing key fit this specific progress message).
      _progressMessage = appState.tr('generating_report_progress');
    });

    try {
      await ReportService.generateGlobalReport(
        sessions:          _sessions,
        sectionsBySession: _sections,
        dateRange:         _dateRange,
        userName:          _resolveUserName(),
        userDisplayId:     appState.userDisplayId ?? '---',
        mileageMethod:     appState.mileageMethod,
        vehiclesUsed:      _vehiclesUsed,
        periodCheckpointStart: _periodCheckpointStart,
        firstOdometerByVehicle: _firstOdometerByVehicle,
        periodCheckpointEnd:   _periodCheckpointEnd,
        // Read now, and a failure stops the export: a report that quietly left the tolls
        // out would look complete.
        tolls:                 await TollService.all(),
        mapTokens:         _mapTokens,
      );

      // BUG FIX (2026-08-29, exactly what the user saw): 'report_generated_success'
      // was never defined anywhere -- same root cause as above. This is the
      // literal one reported: the success snackbar after generating a PDF
      // showed the raw key instead of a real message. 'report_generated'
      // already exists with the exact right meaning in all languages; no
      // new key needed, just pointing the call site at the real one.
      if (mounted) _showSnack(appState.tr('report_generated'));
    } catch (e) {
      debugPrint('[ReportsScreen] Global PDF error: $e');
      if (mounted) _showSnack('${appState.tr('error')}: $e', error: true);
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  /// Whether this export may go ahead: there are trips and the plan's monthly
  /// limit allows it. A CSV counts the same as a PDF.
  Future<bool> _exportAllowed(AppState appState) async {
    if (_sessions.isEmpty) {
      // BUG FIX (2026-08-29, real bug the user actually hit): 'no_reports_found'
      // was never defined in ANY language file, not even English -- the
      // i18n_validator can't catch this class of bug (it only diffs non-English
      // against English; a key missing everywhere is invisible to it). Every
      // user, every language, saw the literal raw key. Reused the existing,
      // semantically-fitting 'no_trips_yet' key instead of inventing a
      // near-duplicate.
      _showSnack(appState.tr('no_trips_yet'), error: true);
      return false;
    }

    // Subscription-tier enforcement (explicit user requirement,
    // 2026-09-04): Free/Basic capped at 2 PDF exports per calendar month;
    // Premium (and exempt accounts) unlimited. The RPC is the real floor
    // (SECURITY DEFINER, counts pdf_export_log server-side) -- PDF
    // generation itself is 100% client-side with no other server round
    // trip, so this check has to happen here, before generation starts,
    // not as a follow-up validation.
    try {
      final limitCheck = await Supabase.instance.client
          .rpc('check_and_log_pdf_export')
          .single();
      if (limitCheck['allowed'] != true) {
        if (!mounted) return false;
        await showDialog(
          context: context,
          builder: (ctx) => AlertDialog(
            title: Text(appState.tr('export_limit_reached_title')),
            content: Text(appState.tr('export_limit_reached_body')),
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
    } catch (e) {
      // Fails open, same convention as every other best-effort guard in
      // this codebase (e.g. the payload/rate-limit checks in CGC Core) --
      // a broken limit check must never block a real report a user is
      // entitled to generate.
      debugPrint('[ReportsScreen] export limit check failed (failing open): $e');
    }
    return true;
  }

  // ════════════════════════════════════════════════════════════
  // HELPERS
  // ════════════════════════════════════════════════════════════
  // BUG FIX (pedido explícito): el PDF global mostraba el mismo valor en
  // "PROFILE" y en "USER ID" porque _exportGlobalPdf pasaba
  // appState.userDisplayId a ambos parámetros — AppState no guarda el
  // nombre real del usuario, solo el ID corto. El nombre sí existe: vive
  // en Supabase auth user_metadata (first_name/last_name), el mismo
  // origen que usa ProfileScreen._loadUserProfile(). Se resuelve acá en
  // vez de duplicar la lectura en ReportService, que no debe saber de
  // Supabase.
  String _resolveUserName() {
    final user = Supabase.instance.client.auth.currentUser;
    if (user == null) return '---';

    final metadata  = user.userMetadata ?? {};
    final first     = (metadata['first_name'] as String?)?.trim() ?? '';
    final last      = (metadata['last_name']  as String?)?.trim() ?? '';
    final fullName  = '$first $last'.trim();

    if (fullName.isNotEmpty) return fullName;
    if ((user.email ?? '').isNotEmpty) return user.email!;
    return '---';
  }

  void _showSnack(String msg, {bool error = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        content: Text(msg),
        behavior: SnackBarBehavior.floating,
        backgroundColor:
            error ? Colors.red.shade700 : const Color(0xFF22C55E),
      ));
  }

  String _formatDate(DateTime? dt) =>
      dt != null ? DateFormat('MM/dd/yyyy').format(dt.toLocal()) : '---';

  String _formatTime(DateTime? dt) =>
      dt != null ? DateFormat('hh:mm a').format(dt.toLocal()) : '---';

  // BUG FIX: was `s.totalDurationSeconds ?? s.durationSeconds`, which only
  // falls back on null — legacy closed sections stuck at a literal 0 (from
  // before pause-aware persistence) showed "0m" instead of the real trip
  // length. effectiveDurationSeconds treats 0 as "not set" too.
  String _formatSectionDuration(SessionSection s) {
    // With seconds (2026-10-09).
    return formatHms(s.effectiveDurationSeconds);
  }

  // BUG FIX: TrackingSession now maps total_duration_seconds (pause-excluded,
  // persisted by TrackingController.stopTracking()); effectiveDurationSeconds
  // falls back to the raw start/end difference only for legacy sessions
  // closed before that fix, where the column is stuck at 0.
  String _formatSessionDuration(TrackingSession session) {
    final sec = session.effectiveDurationSeconds;
    if (sec == null) return '---';
    // With seconds (2026-10-09).
    return formatHms(sec);
  }

  // ════════════════════════════════════════════════════════════
  // BUILD
  // ════════════════════════════════════════════════════════════
  @override
  Widget build(BuildContext context) {
    final appState = context.watch<AppState>();
    final isDark   = Theme.of(context).brightness == Brightness.dark;

    final scaffoldBg = isDark ? const Color(0xFF12100C) : const Color(0xFFFAF6EE);
    final cardBg     = isDark ? const Color(0xFF1C1812) : Colors.white;
    // BUG FIX (pedido explícito): #E2E8F0 (el borde compartido por casi
    // toda la app) es casi indistinguible del fondo del scaffold
    // (#F8FAFC) en modo día -- las líneas de las cards en Reports (bordes
    // + Dividers internos) quedaban casi invisibles. Escalado a un tono
    // más oscuro de la misma paleta slate (#CBD5E1, ya usado en esta
    // misma pantalla para el ícono del empty state) -- cambio acotado a
    // esta pantalla, no al token compartido de toda la app.
    final border     = isDark ? const Color(0xFF2E281F) : const Color(0xFFCFC3A8);

    return Scaffold(
      backgroundColor: scaffoldBg,
      appBar: AppBar(
        backgroundColor: isDark ? const Color(0xFF1C1812) : Colors.white,
        elevation: 0,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              appState.tr('reports').toUpperCase(),
              style: TextStyle(
                fontWeight: FontWeight.w900,
                color: isDark ? Colors.white : const Color(0xFF1C1812),
              ),
            ),
            // Marca la apertura desde la notificación de resumen semanal
            // (ver ReportsScreen.argThisWeek) -- sin esto, alguien que
            // toca "tu resumen semanal está listo" y ve un rango que no
            // reconoce ("¿por qué hasta hoy y no todo el mes?") no tiene
            // forma de saber que SÍ es justo lo que pidió, solo acotado.
            if (_isThisWeekView)
              Text(
                appState.tr('this_week'),
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: Theme.of(context).colorScheme.primary,
                ),
              ),
          ],
        ),
        iconTheme: IconThemeData(
            color: isDark ? Colors.white : const Color(0xFF1C1812)),
        actions: [
          TourHelpButton(onPressed: () => _startTour(force: true)),
          TourTarget(
            showcaseKey: _tRange,
            scope: _tour,
            step: 1,
            total: 3,
            titleKey: 'ptour_range_title',
            bodyKey: 'ptour_range_body',
            radius: const BorderRadius.all(Radius.circular(24)),
            child: IconButton(
            icon: const Icon(Icons.date_range_rounded),
            onPressed: () async {
              final picked = await showDateRangePicker(
                context: context,
                firstDate:        context.read<AppState>().historyFloor ?? DateTime(2024),
                lastDate:         DateTime.now(),
                // BUG FIX (pedido explícito): el picker abría con el rango
                // actual (hasta 12 meses) ya resaltado en el calendario --
                // esa selección previa quedaba "encima" confundiendo la
                // vista. Ahora abre en blanco, listo para elegir un rango
                // nuevo desde cero cada vez.
                builder: (ctx, child) => Theme(
                  data: Theme.of(ctx).copyWith(
                    colorScheme: isDark
                        ? const ColorScheme.dark(
                            primary: Color(0xFF6FB3E0))
                        : const ColorScheme.light(
                            primary: Color(0xFF2C6C99)),
                  ),
                  child: child!,
                ),
              );
              if (picked != null) {
                // El usuario eligió un rango a mano -- ya no es "la vista
                // de esta semana" que abrió la notificación, aunque el
                // rango elegido coincida por casualidad.
                setState(() {
                  _dateRange = picked;
                  _isThisWeekView = false;
                });
                _loadSessions();
              }
            },
          ),
          ),
        ],
      ),
      body: _isLoading
          ? Center(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  CircularProgressIndicator(
                      color: _accent(isDark), strokeWidth: 2),
                  const SizedBox(height: 20),
                  Text(
                    _progressMessage ?? appState.tr('loading'),
                    style: TextStyle(
                        color: isDark
                            ? Colors.white54
                            : const Color(0xFF6B6250)),
                  ),
                ],
              ),
            )
          : _buildBody(appState, isDark, cardBg, border),
    );
  }

  // Brand blue, lighter in dark mode (2026-10-09): the deep #2C6C99 that
  // replaced the old bright blue was too dark to read on the dark cards.
  Color _accent(bool isDark) => isDark ? const Color(0xFF6FB3E0) : const Color(0xFF2C6C99);

  Widget _buildBody(
      AppState appState, bool isDark, Color cardBg, Color border) {
    if (!_tourChecked) {
      _tourChecked = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _startTour();
      });
    }
    // BUG FIX (pedido explícito, batch de 4 bugs): reemplaza la card
    // de rango de fechas por una card "Summary" con el total del día
    // calendario -- el selector de rango (ícono de calendario en el
    // AppBar) sigue funcionando igual, solo perdió su card dedicada.
    // 2026-10-31: the card sits OUTSIDE the scroll view so it stays on screen
    // while the trips scroll (like History's "Last 12 months" card).
    return Column(
      children: [
        TourTarget(
          showcaseKey: _tSummary,
          scope: _tour,
          step: 2,
          total: 3,
          titleKey: 'ptour_summary_title',
          bodyKey: 'ptour_summary_body',
          child: _buildSummaryCard(appState, isDark, border),
        ),
        Expanded(child: _buildScrollingBody(appState, isDark, cardBg, border)),
      ],
    );
  }

  Widget _buildScrollingBody(
      AppState appState, bool isDark, Color cardBg, Color border) {
    return RefreshIndicator(
      onRefresh: () async {
        await _loadSessions();
        await _loadTodaySummary();
      },
      color: _accent(isDark),
      child: CustomScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          // Pinned (2026-11-06): the three buttons stay on screen while the trips scroll.
          SliverPersistentHeader(
            pinned: true,
            delegate: PinnedBar(
              extent: 96 * (MediaQuery.textScalerOf(context).scale(12) / 12).clamp(1.0, 1.5),
              color: isDark ? const Color(0xFF12100C) : const Color(0xFFFAF6EE),
              child: TourTarget(
                showcaseKey: _tPdf,
                scope: _tour,
                step: 3,
                total: 3,
                titleKey: 'ptour_pdf_title',
                bodyKey: 'ptour_pdf_body',
                child: _buildGlobalPdfButton(appState),
              ),
            ),
          ),
          if (_sessions.isEmpty)
            SliverFillRemaining(
              child: _buildEmptyState(appState, isDark),
            )
          else
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 32),
              sliver: SliverList(
                delegate: SliverChildListDelegate(
                  _buildGroupedSessionCards(appState, isDark, cardBg, border),
                ),
              ),
            ),
        ],
      ),
    );
  }

  // ── card Summary ──
  // BUG FIX (pedido explícito): el card solo mostraba el total del día
  // calendario -- no había ningún total acumulado visible (History sí
  // tiene el suyo, ver su card "LAST 12 MONTHS"). Ahora muestra dos filas:
  // TOTAL (la suma de _sessions para _dateRange, el rango seleccionado --
  // NO se resetea a medianoche) y TODAY (el total del día calendario en
  // curso -- ese sí se "resetea" solo porque _loadTodaySummary reconsulta
  // desde la medianoche local cada vez que corre).
  Widget _buildSummaryCard(AppState appState, bool isDark, Color border) {
    final cardBg = isDark ? const Color(0xFF1C1812) : Colors.white;
    final labelColor = isDark ? Colors.white60 : const Color(0xFF6B6250);
    // The "SUMMARY" title is a CmCardHeader strip now (2026-10-09).

    String fmtMiles(double miles) {
      final display = appState.useMetricSystem
          ? (miles * 1.60934).toStringAsFixed(2)
          : miles.toStringAsFixed(2);
      final unit = appState.useMetricSystem
          ? appState.tr('kilometer_short')
          : appState.tr('mile_short');
      return '$display $unit';
    }

    // With seconds (2026-10-09).
    String fmtDuration(int seconds) => formatHms(seconds);

    Widget subLabel(String text) => Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: Text(
            text.toUpperCase(),
            style: TextStyle(
              fontSize: 10,
              fontWeight: FontWeight.w800,
              letterSpacing: 0.6,
              color: labelColor,
            ),
          ),
        );

    // Full-width band like the Dashboard cards (2026-10-31): hairline top and
    // bottom, no side borders, no rounded corners.
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      decoration: fullBleedCard(color: cardBg, border: border),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          CmCardHeader(title: appState.tr('summary')),
          // BUG FIX (pedido explícito): TOTAL y TODAY vivían apilados uno
          // debajo del otro, sin ninguna separación visual que dejara claro
          // que son dos cifras distintas (una es el total del período, la
          // otra el total del día calendario en curso). Ahora van uno al
          // lado del otro con un divisor vertical entre ambos.
          IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(kPageGutter, 12, 12, 14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        subLabel(appState.tr('total_miles')),
                        // Miles and duration side by side (2026-10-09; the
                        // Wrap used to push the duration below the miles).
                        FittedBox(
                          fit: BoxFit.scaleDown,
                          alignment: Alignment.centerLeft,
                          child: Row(
                            children: [
                              _infoChip(
                                icon: Icons.speed_rounded,
                                label: fmtMiles(_periodTotalMiles),
                                isDark: isDark,
                              ),
                              const SizedBox(width: 8),
                              _infoChip(
                                icon: Icons.timer_outlined,
                                label: fmtDuration(_periodTotalDurationSec),
                                isDark: isDark,
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                VerticalDivider(width: 1, thickness: 1, color: border),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(12, 12, kPageGutter, 14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        subLabel(appState.tr('today')),
                        // BUG FIX (pedido explícito, mismo criterio que
                        // Dashboard): millas y tiempo estaban "flotando"
                        // sueltos en un Row -- ahora cada uno vive en su
                        // propio cuadrito (mismo chip que ya usa _infoChip
                        // en esta pantalla).
                        _summaryLoading
                            ? const SizedBox(
                                height: 20,
                                width: 20,
                                child: CircularProgressIndicator(strokeWidth: 2))
                            // Always side by side, however long the time is
                            // (2026-10-31): it scales down instead of wrapping.
                            : FittedBox(
                                fit: BoxFit.scaleDown,
                                alignment: Alignment.centerLeft,
                                child: Row(
                                  children: [
                                    _infoChip(
                                      icon: Icons.speed_rounded,
                                      label: fmtMiles(_todayMiles),
                                      isDark: isDark,
                                    ),
                                    const SizedBox(width: 8),
                                    _infoChip(
                                      icon: Icons.timer_outlined,
                                      label: fmtDuration(_todayDurationSec),
                                      isDark: isDark,
                                    ),
                                  ],
                                ),
                              ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ── Range shortcuts + report button (2026-11-06) ───────────
  // Three buttons share the row the big red PDF button used to fill: This
  // month and Total trips pick the date range, Generate report makes the PDF
  // of whatever range is showing.
  DateTime? _allTripsStart;

  DateTime get _monthStart {
    final n = DateTime.now();
    return DateTime(n.year, n.month, 1);
  }

  bool _sameDay(DateTime a, DateTime b) => a.year == b.year && a.month == b.month && a.day == b.day;

  bool get _isThisMonth => _sameDay(_dateRange.start, _monthStart);
  bool get _isAllTrips => _allTripsStart != null && _sameDay(_dateRange.start, _allTripsStart!);

  void _useRange(DateTime start) {
    setState(() {
      _dateRange = DateTimeRange(start: start, end: DateTime.now());
      _isThisWeekView = false;
    });
    _loadSessions();
  }

  Future<void> _useAllTrips() async {
    var start = _allTripsStart;
    if (start == null) {
      try {
        final user = Supabase.instance.client.auth.currentUser;
        if (user != null) {
          final first = await Supabase.instance.client
              .from('sessions')
              .select('start_time')
              .eq('user_id', user.id)
              .isFilter('organization_id', null)
              .eq('is_closed', true)
              .order('start_time', ascending: true)
              .limit(1)
              .maybeSingle();
          final t = first?['start_time'] as String?;
          if (t != null) {
            final d = DateTime.parse(t).toLocal();
            start = DateTime(d.year, d.month, d.day);
          }
        }
      } catch (_) {}
      start ??= DateTime(DateTime.now().year, 1, 1);
      _allTripsStart = start;
    }
    if (mounted) _useRange(start);
  }

  Widget _buildGlobalPdfButton(AppState appState) {
    Widget shortcut(IconData icon, String label, bool on, VoidCallback onTap) {
      final blue = const Color(0xFF2C6C99);
      return Expanded(
        child: OutlinedButton(
          onPressed: onTap,
          style: OutlinedButton.styleFrom(
            padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 4),
            foregroundColor: blue,
            backgroundColor: blue.withValues(alpha: on ? 0.20 : 0.08),
            side: BorderSide(color: on ? blue : blue.withValues(alpha: 0.35)),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 18),
              const SizedBox(height: 4),
              Text(label, maxLines: 2, textAlign: TextAlign.center, overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
            ],
          ),
        ),
      );
    }

    final buttons = Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 10),
      child: IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            shortcut(Icons.calendar_month_rounded, appState.tr('this_month'), _isThisMonth, () => _useRange(_monthStart)),
            const SizedBox(width: 8),
            shortcut(Icons.route_rounded, appState.tr('total_trips'), _isAllTrips, _useAllTrips),
            const SizedBox(width: 8),
            if (appState.isSimpleMode)
              Expanded(child: _simpleReportButton(appState))
            else
            Expanded(
              child: ElevatedButton(
                onPressed: _sessions.isEmpty ? null : () => _chooseReportFormat(appState),
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.red.shade700,
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 4),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                  elevation: 0,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.picture_as_pdf_rounded, size: 18),
                    const SizedBox(height: 4),
                    Text(appState.tr('generate_report_btn'), maxLines: 2, textAlign: TextAlign.center, overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
    if (!appState.isSimpleMode) return buttons;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [SimpleModeBanner(textKey: 'simple_mode_history_banner'), buttons],
    );
  }

  /// Simple mode: the one report, sent to the account's email instead of exported.
  Widget _simpleReportButton(AppState appState) {
    final used = _simpleReportSent == true;
    return ElevatedButton(
      onPressed: used
          ? () => Navigator.pushNamed(context, AppRoutes.subscription)
          : (_sessions.isEmpty ? null : () => _emailSimpleReport(appState)),
      style: ElevatedButton.styleFrom(
        backgroundColor: used ? Colors.grey.shade600 : Colors.red.shade700,
        foregroundColor: Colors.white,
        padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 4),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        elevation: 0,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(used ? Icons.lock_rounded : Icons.forward_to_inbox_rounded, size: 18),
          const SizedBox(height: 4),
          Text(appState.tr(used ? 'simple_report_used_btn' : 'simple_report_btn'),
              maxLines: 2, textAlign: TextAlign.center, overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
        ],
      ),
    );
  }

  Future<void> _emailSimpleReport(AppState appState) async {
    final email = Supabase.instance.client.auth.currentUser?.email ?? '';
    final fmt = DateFormat.yMMMd(appState.currentLanguage.code);
    final start = fmt.format(_dateRange.start);
    final end = fmt.format(_dateRange.end);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(appState.tr('simple_report_confirm_title')),
        content: Text(appState.tr('simple_report_confirm_body')
            .replaceFirst('{start}', start)
            .replaceFirst('{end}', end)
            .replaceFirst('{trips}', '${_sessions.length}')
            .replaceFirst('{email}', email)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(appState.tr('cancel'))),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(appState.tr('simple_report_send'))),
        ],
      ),
    );
    if (ok != true || !mounted) return;

    setState(() {
      _isLoading = true;
      _progressMessage = appState.tr('generating_report_progress');
    });
    try {
      final bytes = await ReportService.buildGlobalReport(
        sessions:          _sessions,
        sectionsBySession: _sections,
        dateRange:         _dateRange,
        userName:          _resolveUserName(),
        userDisplayId:     appState.userDisplayId ?? '---',
        mileageMethod:     appState.mileageMethod,
        vehiclesUsed:      _vehiclesUsed,
        periodCheckpointStart: _periodCheckpointStart,
        periodCheckpointEnd:   _periodCheckpointEnd,
        // Read now, and a failure stops the export: a report that quietly left the tolls
        // out would look complete.
        tolls:                 await TollService.all(),
        firstOdometerByVehicle: _firstOdometerByVehicle,
      );
      String day(DateTime d) => DateFormat('yyyy-MM-dd').format(d);
      await Supabase.instance.client.functions.invoke('email-simple-report', body: {
        'pdf_base64': base64Encode(bytes),
        'period_start': day(_dateRange.start),
        'period_end': day(_dateRange.end),
        'trip_count': _sessions.length,
        'lang': appState.currentLanguage.code,
      });
      if (mounted) {
        setState(() => _simpleReportSent = true);
        _showSnack(appState.tr('simple_report_sent').replaceFirst('{email}', email));
      }
    } on FunctionException catch (e) {
      final code = e.details is Map ? (e.details as Map)['error'] : null;
      if (code == 'REPORT_ALREADY_SENT' && mounted) setState(() => _simpleReportSent = true);
      if (mounted) {
        _showSnack(
          appState.tr(code == 'REPORT_ALREADY_SENT' ? 'simple_report_already_sent' : 'simple_report_failed'),
          error: true,
        );
      }
    } catch (e) {
      debugPrint('[ReportsScreen] simple report error: $e');
      if (mounted) _showSnack(appState.tr('simple_report_failed'), error: true);
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  // ── Empty state ────────────────────────────────────────────
  Widget _buildEmptyState(AppState appState, bool isDark) {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(Icons.receipt_long_rounded,
              size: 48,
              color: isDark
                  ? Colors.white24
                  : const Color(0xFFCFC3A8)),
          const SizedBox(height: 16),
          Text(
            // BUG FIX (missing key, real report from user): 'no_reports_found'
            // was never added to any i18n dictionary -- tr() silently fell
            // back to rendering the raw key string on screen. Same fix
            // already applied to the SnackBar above (2026-08-29 comment):
            // reuse the existing, semantically-fitting 'no_trips_yet' key
            // instead of inventing a new one that would need adding to all
            // 11 language files for an identical message.
            appState.tr('no_trips_yet'),
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w600,
              color: isDark ? Colors.white60 : const Color(0xFF6B6250),
            ),
          ),
        ],
      ),
    );
  }

  // ── Sesiones agrupadas por mes (pedido explícito: "que se dividan las
  // sesiones por mes, ejemplo agosto y todas sus sesiones") -- mismo
  // criterio que history_screen.dart's month divider, adaptado a la
  // SliverList plana de esta pantalla en vez de un ListView.builder.
  List<Widget> _buildGroupedSessionCards(
      AppState appState, bool isDark, Color cardBg, Color border) {
    final items = <Widget>[];
    String? previousMonth;

    for (var i = 0; i < _sessions.length; i++) {
      final session = _sessions[i];
      // BUG FIX (2026-08-29): without an explicit locale, DateFormat's
      // month name always rendered in English regardless of the app's
      // selected language -- see main.dart's initializeDateFormatting
      // comment for the full explanation.
      final currentMonth = session.startTime != null
          ? DateFormat('MMMM yyyy', appState.currentLanguage.code)
              .format(session.startTime!.toLocal())
          : null;

      if (currentMonth != null && currentMonth != previousMonth) {
        items.add(Padding(
          padding: EdgeInsets.only(top: i == 0 ? 0 : 24, bottom: 10),
          child: Row(
            children: [
              Text(
                currentMonth.toUpperCase(),
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w900,
                  letterSpacing: 0.6,
                  color: isDark ? Colors.white : const Color(0xFF1C1812),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(child: Divider(color: border, thickness: 1.4)),
            ],
          ),
        ));
        previousMonth = currentMonth;
      }

      items.add(_buildSessionCard(appState, session, isDark, cardBg, border));
    }

    return items;
  }

  // ── Session card ───────────────────────────────────────────
  Widget _buildSessionCard(AppState appState, TrackingSession session,
      bool isDark, Color cardBg, Color border) {
    final sections  = _sections[session.id] ?? [];
    final unitLabel = appState.useMetricSystem
        ? appState.tr('kilometer_short')
        : appState.tr('mile_short');
    final totalDisp = appState.useMetricSystem
        ? (session.totalMiles * 1.60934).toStringAsFixed(2)
        : session.totalMiles.toStringAsFixed(2);

    return Container(
      margin: const EdgeInsets.only(bottom: 14),
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: border),
        boxShadow: isDark
            ? []
            : [
                BoxShadow(
                    color: Colors.black.withValues(alpha: 0.04),
                    blurRadius: 10,
                    offset: const Offset(0, 4))
              ],
      ),
      child: Column(
        children: [
          // ── Header row ──
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 10),
            child: Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: _accent(isDark).withValues(alpha: 0.1),
                    shape: BoxShape.circle,
                  ),
                  child: Icon(Icons.verified_rounded,
                      size: 18, color: _accent(isDark)),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _formatDate(session.startTime),
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w700,
                          color: isDark
                              ? Colors.white
                              : const Color(0xFF1C1812),
                        ),
                      ),
                      Text(
                        '${appState.tr('id_label')}: ${session.id.substring(0, 8).toUpperCase()}',
                        style: TextStyle(
                          fontSize: 11,
                          color: isDark
                              ? Colors.white60
                              : const Color(0xFF6B6250),
                        ),
                      ),
                    ],
                  ),
                ),
                // Miles chip
                Container(
                  padding: const EdgeInsets.symmetric(
                      horizontal: 12, vertical: 6),
                  decoration: BoxDecoration(
                    color: _accent(isDark).withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(
                        color: _accent(isDark).withValues(alpha: 0.3)),
                  ),
                  child: Text(
                    '$totalDisp $unitLabel',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w800,
                      color: _accent(isDark),
                    ),
                  ),
                ),
              ],
            ),
          ),

          // ── Time + duration row ──
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
            child: Row(
              children: [
                _infoChip(
                  icon:  Icons.schedule_rounded,
                  label: '${_formatTime(session.startTime)} → ${_formatTime(session.endTime)}',
                  isDark: isDark,
                ),
                const SizedBox(width: 8),
                if (session.startTime != null && session.endTime != null)
                  _infoChip(
                    icon:   Icons.timer_outlined,
                    label:  _formatSessionDuration(session),
                    isDark: isDark,
                  ),
              ],
            ),
          ),

          // ── Route map (2026-10-04): the trip's map and, when it tracked
          // more than one gig app, one map per gig app -- loaded on tap.
          if (_mapTokens[session.id] != null)
            _buildRouteMapToggle(appState, session, sections, isDark),

          // ── Sections breakdown ──
          if (sections.isNotEmpty) ...[
            Divider(height: 1, color: border),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: CmCardHeader(title: appState.tr('trip_details'), hug: true),
                  ),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: sections
                        .map((s) => _buildSectionChip(s, appState, isDark))
                        .toList(),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  // ── Route map ──────────────────────────────────────────────
  Widget _buildRouteMapToggle(AppState appState, TrackingSession session,
      List<SessionSection> sections, bool isDark) {
    final open = _openMaps.contains(session.id);
    final token = _mapTokens[session.id]!;
    // Segments with miles only (no miles, no segment -- legacy trips can
    // still hold empty ones).
    final tracked = sections.where((s) => s.totalMiles >= 0.05).toList();

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextButton.icon(
            onPressed: () => setState(() =>
                open ? _openMaps.remove(session.id) : _openMaps.add(session.id)),
            icon: Icon(open ? Icons.expand_less_rounded : Icons.map_outlined, size: 18),
            label: Text(appState.tr(open ? 'route_map_hide' : 'route_map_show')),
          ),
          if (open) ...[
            _routeImage(tripMapUrl(session.id, token), isDark),
            if (tracked.length > 1) ...[
              const SizedBox(height: 8),
              GridView.count(
                crossAxisCount: 2,
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                mainAxisSpacing: 8,
                crossAxisSpacing: 8,
                childAspectRatio: 16 / 9,
                children: [
                  for (final s in tracked) _routeImage(tripMapUrl(session.id, token, sectionId: s.id), isDark),
                ],
              ),
            ],
          ],
        ],
      ),
    );
  }

  Widget _routeImage(String url, bool isDark) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(10),
      child: AspectRatio(
        aspectRatio: 16 / 9,
        child: SvgPicture.network(
          url,
          fit: BoxFit.cover,
          placeholderBuilder: (_) => Container(
            color: isDark ? const Color(0xFF2E281F) : const Color(0xFFE8E4DD),
            alignment: Alignment.center,
            child: const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)),
          ),
          errorBuilder: (_, _, _) => const SizedBox.shrink(),
        ),
      ),
    );
  }

  // ── Section chip ───────────────────────────────────────────
  Widget _buildSectionChip(
      SessionSection section, AppState appState, bool isDark) {
    final meta     = _appMeta(section.gigApp);
    final appColor = meta.color;
    final secDisp  = appState.useMetricSystem
        ? (section.totalMiles * 1.60934).toStringAsFixed(1)
        : section.totalMiles.toStringAsFixed(1);
    final secUnit  = appState.useMetricSystem
        ? appState.tr('kilometer_short')
        : appState.tr('mile_short');

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: appColor.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: appColor.withValues(alpha: 0.3)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(meta.icon, size: 13, color: appColor),
          const SizedBox(width: 5),
          // BUG FIX (pedido explícito): mismo gap que history_screen.dart --
          // irs_purpose se guardaba pero nunca aparecía en el reporte.
          Text(
            IrsPurposeCatalog.labelKeyFor(section.irsPurpose) != null
                ? '${meta.name} · ${appState.tr(IrsPurposeCatalog.labelKeyFor(section.irsPurpose)!)}'
                : meta.name,
            style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w700,
                color: appColor),
          ),
          const SizedBox(width: 6),
          Text(
            '$secDisp $secUnit · ${_formatSectionDuration(section)}',
            style: TextStyle(
                fontSize: 10,
                color: appColor.withValues(alpha: 0.75),
                fontWeight: FontWeight.w500),
          ),
        ],
      ),
    );
  }

  // ── Info chip ──────────────────────────────────────────────
  Widget _infoChip(
      {required IconData icon,
      required String label,
      required bool isDark}) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: isDark
            ? const Color(0xFF2E281F)
            : const Color(0xFFF3ECDF),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          // Text/icon follow the mode (2026-10-09): the fixed gray-brown
          // was nearly invisible on the dark chip.
          Icon(icon, size: 12, color: isDark ? const Color(0xFFE3D9C4) : const Color(0xFF574F40)),
          const SizedBox(width: 5),
          Text(label,
              style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                  color: isDark ? const Color(0xFFE3D9C4) : const Color(0xFF574F40))),
        ],
      ),
    );
  }

  // BUG FIX (consolidación pedida explícitamente): este catálogo vivía
  // duplicado a mano en 4 archivos — ver lib/models/gig_app.dart, ahora
  // fuente única de verdad.
  GigApp _appMeta(String appId) => GigAppCatalog.byId(appId);
}

