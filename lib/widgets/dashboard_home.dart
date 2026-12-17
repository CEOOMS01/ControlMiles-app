// Olympus Mont Systems LLC - ControlMiles
// lib/widgets/dashboard_home.dart
//
// What the home screen shows (2026-12-15, owner's pick: "option B"): the greeting, the
// vehicle in use, a ring with the miles of each app, the possible deduction and the
// detection state. No map, and everything on one screen without scrolling (owner's
// request): the ring takes the height that is left. Only a very small phone with very
// large text, or a long notice, can scroll. It only draws: the dashboard
// (dashboard_screen.dart) reads the data and owns every action, so this can be tested and
// drawn without a connection.

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../logic/app_state.dart';
import '../models/gig_app.dart';
import '../services/dashboard_summary.dart';
import '../theme/cm_colors.dart';
import '../theme/greeting_style.dart';
import 'full_bleed.dart';
import 'greeting_icon.dart';
import 'miles_ring.dart';
import 'trip_card.dart';

/// The trip being recorded.
class LiveTrip {
  /// Miles per app, in the order driven; the last app is the current one.
  final List<AppMiles> legs;
  final String currentApp;

  /// The whole trip, not only the current app.
  final double miles;
  final Duration elapsed;
  final double deduction;
  final bool paused;
  const LiveTrip({
    required this.legs,
    required this.currentApp,
    required this.miles,
    required this.elapsed,
    required this.deduction,
    this.paused = false,
  });
}

/// The automatic detection line. [hidden] in Simple mode (there is none) and while a
/// location notice is on screen, which already says what is wrong.
enum DetectionLine { hidden, on, off }

/// Parts the product tour points at.
enum DashboardSpot { vehicle, ring, app }

/// 24:18, or 1:24:18 from one hour on.
String tripClockFace(Duration d) {
  String two(int n) => n.toString().padLeft(2, '0');
  final rest = '${d.inHours > 0 ? two(d.inMinutes.remainder(60)) : d.inMinutes}:${two(d.inSeconds.remainder(60))}';
  return d.inHours > 0 ? '${d.inHours}:$rest' : rest;
}

String appLabel(AppState s, String id) => id == 'custom' ? s.tr('work_mode_general') : GigAppCatalog.byId(id).shortName;

String _oneDecimal(AppState s, double miles) => (s.useMetricSystem ? miles * 1.60934 : miles).toStringAsFixed(1);

class _Ink {
  final bool dark;
  _Ink(BuildContext context) : dark = Theme.of(context).brightness == Brightness.dark;
  Color get text => dark ? CmColors.cream : CmColors.ink;
  Color get dim => dark ? const Color(0xFFB5AB97) : CmColors.inkDim;
  Color get card => dark ? CmColors.nightCard : Colors.white;
  Color get line => dark ? CmColors.ink : const Color(0xFFEBE3D3);
  Color get blue => dark ? const Color(0xFF7DB9E0) : CmColors.blue;
  Color get green => dark ? const Color(0xFF8FD3A6) : const Color(0xFF2F7D4F);
}

/// The top of the screen: "Good morning" with a cup of coffee, a sun or a moon, the
/// driver's name big under it, and the miles of the week, month or year. Its color is the
/// driver's choice (menu > Greeting color, theme/greeting_style.dart).
class DashboardHeader extends StatelessWidget implements PreferredSizeWidget {
  final GreetingMoment moment;

  /// Null while the profile has no name: the greeting takes its place.
  final String? name;
  final double? miles;

  /// 'week' | 'month' | 'year'.
  final String period;

  /// False inside another page (the color picker): no room for the status bar, no miles.
  final bool primary;
  final Widget Function(Widget child)? milesSpot;
  const DashboardHeader({
    super.key,
    required this.moment,
    this.name,
    required this.miles,
    required this.period,
    this.primary = true,
    this.milesSpot,
  });

  static const double height = 98;

  @override
  Size get preferredSize => const Size.fromHeight(height);

  @override
  Widget build(BuildContext context) {
    final s = context.watch<AppState>();
    final dark = Theme.of(context).brightness == Brightness.dark;
    final style = s.greetingStyle;
    final c = style.colors(moment, dark: dark);
    final greeting = s.tr(moment.greetingKey);

    // Never cut: a long name, or large text, makes the line smaller.
    Widget line(String text, TextStyle style) => Expanded(
          child: FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(text, maxLines: 1, style: style),
          ),
        );
    final big = TextStyle(fontSize: 38, height: 1.1, fontWeight: FontWeight.w800, letterSpacing: -1, color: c.text);

    final total = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Text(
          '${miles == null ? '--' : _oneDecimal(s, miles!)} ${tripUnit(s)}',
          style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600, color: c.text),
        ),
        Text(
          s.tr(switch (period) { 'month' => 'this_month', 'year' => 'this_year', _ => 'this_week' }).toLowerCase(),
          style: TextStyle(fontSize: 14, color: c.dim),
        ),
      ],
    );
    // White on white needs an edge; the others are told apart by their color.
    final shadow = style == GreetingStyle.neutral && !dark ? 3.0 : 0.0;
    return AppBar(
      primary: primary,
      backgroundColor: c.background,
      surfaceTintColor: Colors.transparent,
      elevation: shadow,
      scrolledUnderElevation: shadow,
      shadowColor: const Color(0x662E281F),
      automaticallyImplyLeading: false,
      toolbarHeight: style.isLine ? height - 1.5 : height,
      titleSpacing: kPageGutter,
      shape: style.isLine
          ? null
          : const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(bottom: Radius.circular(28))),
      bottom: style.isLine
          ? PreferredSize(
              preferredSize: const Size.fromHeight(1.5),
              child: Container(
                height: 1.5,
                margin: const EdgeInsets.symmetric(horizontal: kPageGutter),
                color: dark ? CmColors.inkStrong : CmColors.sandDeep,
              ),
            )
          : null,
      title: Row(
        children: [
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    GreetingIcon(moment: moment, color: c.accent),
                    const SizedBox(width: 8),
                    line(
                      greeting,
                      name == null
                          ? big.copyWith(fontSize: 32)
                          : TextStyle(fontSize: 22, fontWeight: FontWeight.w600, color: c.accent),
                    ),
                  ],
                ),
                if (name != null) Row(children: [line(name!, big)]),
              ],
            ),
          ),
          // The preview of the color picker has no miles to show.
          if (primary) ...[
            const SizedBox(width: 16),
            // Long words at large text shrink, and leave the room to the name.
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 150),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerRight,
                child: milesSpot == null ? total : milesSpot!(total),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class DashboardHome extends StatelessWidget {
  final DashboardSummary? summary;
  final LiveTrip? live;

  final String? vehicleName;
  final bool vehicleLoading;
  final VoidCallback onVehicle;

  final DetectionLine detection;

  /// App found by automatic detection, about to start the trip.
  final String? detectedApp;
  final VoidCallback onDetection;

  /// Start, or Pause / End; null while they are hidden.
  final Widget? controls;
  final VoidCallback? onClock;
  final bool controlsOpen;

  /// The app a trip started by hand is for (null: none picked yet).
  final String? selectedApp;
  final VoidCallback onChangeApp;

  final VoidCallback onDeduction;
  final VoidCallback onLiveRoute;

  /// Notices (location off, app switched), under the vehicle.
  final List<Widget> notices;
  final Color? flash;
  final Widget Function(DashboardSpot spot, Widget child)? spot;

  const DashboardHome({
    super.key,
    required this.summary,
    required this.live,
    required this.vehicleName,
    required this.onVehicle,
    required this.onDetection,
    required this.onChangeApp,
    required this.onDeduction,
    required this.onLiveRoute,
    this.vehicleLoading = false,
    this.detection = DetectionLine.hidden,
    this.detectedApp,
    this.controls,
    this.onClock,
    this.controlsOpen = false,
    this.selectedApp,
    this.notices = const [],
    this.flash,
    this.spot,
  });

  Widget _spot(DashboardSpot s, Widget child) => spot == null ? child : spot!(s, child);

  /// The ring's apps and colors. An app keeps its color all day, waiting or driving:
  /// the order is the one in which the apps first appeared today.
  List<(AppMiles, Color)> _parts(bool dark) {
    final order = <String>[for (final a in summary?.todayByApp ?? const <AppMiles>[]) a.appId];
    for (final l in live?.legs ?? const <AppMiles>[]) {
      if (!order.contains(l.appId)) order.add(l.appId);
    }
    final shown = live?.legs ?? summary?.todayByApp ?? const <AppMiles>[];
    return [for (final a in shown) (a, RingColors.at(order.indexOf(a.appId), dark))];
  }

  @override
  Widget build(BuildContext context) {
    final s = context.watch<AppState>();
    final ink = _Ink(context);
    final parts = _parts(ink.dark);
    final live = this.live;

    return Padding(
      padding: const EdgeInsets.fromLTRB(kPageGutter, 16, kPageGutter, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Center(child: _spot(DashboardSpot.vehicle, _vehicle(s, ink))),
          const SizedBox(height: 14),
          ...notices,
          Expanded(
            child: RingSpace(
              min: 150,
              child: LayoutBuilder(
                builder: (_, box) {
                  final size = math.min(math.min(box.maxWidth * 0.78, box.maxHeight), 340.0);
                  return Center(
                    child: _spot(
                      DashboardSpot.ring,
                      MilesRing(
                        size: size,
                        stroke: size * 0.048,
                        flash: flash,
                        segments: [for (final (a, c) in parts) RingSegment(a.miles, c)],
                        // Long words at large text shrink instead of touching the ring.
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 250),
                            child: live != null ? _clock(s, ink, live) : _today(s, ink),
                          ),
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
          if (controls != null) ...[const SizedBox(height: 16), _controlsRow(s, ink)],
          const SizedBox(height: 8),
          if (parts.isNotEmpty) _legend(s, ink, parts),
          const SizedBox(height: 8),
          if (live != null || !_firstTime) _figures(s, ink),
          if (live != null)
            Center(
              child: TextButton.icon(
                onPressed: onLiveRoute,
                icon: const Icon(Icons.route_rounded, size: 20),
                label: _linkText(s.tr('dash_see_route')),
                style: _link(ink),
              ),
            )
          else if (detection != DetectionLine.hidden)
            _detection(s, ink),
        ],
      ),
    );
  }

  /// Read, and no trip of any date: nothing to count yet.
  bool get _firstTime => summary != null && !summary!.hasTrips;

  static ButtonStyle _link(_Ink ink) => TextButton.styleFrom(foregroundColor: ink.blue);
  static Widget _linkText(String text) =>
      Text(text, textAlign: TextAlign.center, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600));

  Widget _vehicle(AppState s, _Ink ink) {
    final name = vehicleName;
    return Material(
      color: ink.card,
      shape: const StadiumBorder(),
      child: InkWell(
        customBorder: const StadiumBorder(),
        onTap: onVehicle,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 52),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 8),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(name == null && !vehicleLoading ? Icons.add_rounded : Icons.directions_car_outlined,
                    size: 24, color: ink.blue),
                const SizedBox(width: 10),
                Flexible(
                  child: Text(
                    name ?? (vehicleLoading ? '…' : s.tr('add_vehicle')),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600, color: ink.text),
                  ),
                ),
                if (name != null) ...[
                  const SizedBox(width: 8),
                  Text(s.tr('dash_in_use'), style: TextStyle(fontSize: 15, color: ink.dim)),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _center(_Ink ink, {required String above, required String value, String? unit, required Widget below}) => Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(above, maxLines: 1, style: TextStyle(fontSize: 17, color: ink.dim, fontFeatures: const [FontFeature.tabularFigures()])),
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Text.rich(
              TextSpan(
                text: value,
                children: [
                  if (unit != null)
                    TextSpan(
                      text: ' $unit',
                      style: TextStyle(fontSize: 24, letterSpacing: 0, fontWeight: FontWeight.w400, color: ink.dim),
                    ),
                ],
              ),
              maxLines: 1,
              style: TextStyle(
                fontSize: 74,
                height: 1.12,
                fontWeight: FontWeight.w300,
                letterSpacing: -2.5,
                color: ink.text,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
          below,
        ],
      );

  Widget _today(AppState s, _Ink ink) {
    if (_firstTime) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.directions_car_outlined, size: 46, color: ink.blue),
          const SizedBox(height: 14),
          Text(
            s.tr(detection == DetectionLine.on ? 'dash_first_auto' : 'dash_first_manual'),
            textAlign: TextAlign.center,
            maxLines: 4,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 18, height: 1.35, fontWeight: FontWeight.w500, color: ink.text),
          ),
        ],
      );
    }
    return _center(
      ink,
      above: s.tr('today'),
      value: summary == null ? '--' : _oneDecimal(s, summary!.today.miles),
      below: Text(s.tr(s.useMetricSystem ? 'kilometers' : 'miles').toLowerCase(),
          style: TextStyle(fontSize: 17, color: ink.dim)),
    );
  }

  Widget _clock(AppState s, _Ink ink, LiveTrip live) {
    final state = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 9,
          height: 9,
          decoration: BoxDecoration(shape: BoxShape.circle, color: live.paused ? CmColors.amber : ink.green),
        ),
        const SizedBox(width: 8),
        Flexible(
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(s.tr(live.paused ? 'dash_paused' : 'dash_recording'),
                maxLines: 1, style: TextStyle(fontSize: 17, color: ink.dim)),
          ),
        ),
        if (onClock != null)
          Icon(controlsOpen ? Icons.expand_less_rounded : Icons.expand_more_rounded, size: 22, color: ink.dim),
      ],
    );
    final face = _center(
      ink,
      // The miles are what the driver looks for; the time only says how long (2026-12-16).
      above: tripClockFace(live.elapsed),
      value: _oneDecimal(s, live.miles),
      unit: tripUnit(s),
      below: state,
    );
    if (onClock == null) return face;
    return Semantics(
      button: true,
      hint: s.tr('dash_clock_hint'),
      child: InkWell(customBorder: const CircleBorder(), onTap: onClock, child: face),
    );
  }

  Widget _controlsRow(AppState s, _Ink ink) {
    // Waiting: the app a trip started by hand would be for, next to Start.
    if (live != null) return controls!;
    // No app picked in Gig apps mode: the mode itself, as General says General.
    final label = selectedApp != null
        ? appLabel(s, selectedApp!)
        : s.tr(s.workMode == 'gig' ? 'work_mode_apps' : 'dash_pick_app');
    return Row(
      children: [
        Expanded(
          child: _spot(
            DashboardSpot.app,
            OutlinedButton(
              onPressed: onChangeApp,
              style: OutlinedButton.styleFrom(
                minimumSize: const Size.fromHeight(54),
                foregroundColor: ink.text,
                side: BorderSide(color: ink.dark ? const Color(0xFF574F40) : CmColors.sandDeep),
                padding: const EdgeInsets.symmetric(horizontal: 12),
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Flexible(
                    child: Text(label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600)),
                  ),
                  const SizedBox(width: 4),
                  Icon(Icons.expand_more_rounded, size: 22, color: ink.dim),
                ],
              ),
            ),
          ),
        ),
        const SizedBox(width: 12),
        Expanded(child: controls!),
      ],
    );
  }

  Widget _legend(AppState s, _Ink ink, List<(AppMiles, Color)> parts) {
    Widget row(Color color, String name, double miles, {bool last = false}) => Container(
          padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 2),
          decoration: last ? null : BoxDecoration(border: Border(bottom: BorderSide(color: ink.line))),
          child: Row(
            children: [
              Container(width: 12, height: 12, decoration: BoxDecoration(shape: BoxShape.circle, color: color)),
              const SizedBox(width: 12),
              Expanded(
                flex: 3,
                child: Text(name,
                    maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 18, color: ink.text)),
              ),
              const SizedBox(width: 8),
              Expanded(
                flex: 2,
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerRight,
                  child: Text(
                    '${_oneDecimal(s, miles)} ${tripUnit(s)}',
                    maxLines: 1, // or its height is measured as if it wrapped
                    style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w600,
                      color: ink.text,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
              ),
            ],
          ),
        );

    String name(AppMiles a) => live != null && a.appId == live!.currentApp
        ? s.tr('dash_app_now').replaceFirst('{app}', appLabel(s, a.appId))
        : appLabel(s, a.appId);

    // The apps past the ring's colors are one line, like their shared color.
    final other = RingColors.other(ink.dark);
    final own = parts.where((p) => p.$2 != other).toList();
    final rest = parts.where((p) => p.$2 == other).toList();
    final rows = [
      for (final p in own) (p.$2, name(p.$1), p.$1.miles),
      if (rest.length == 1) (other, name(rest.single.$1), rest.single.$1.miles),
      if (rest.length > 1) (other, s.tr('dash_other_apps'), rest.fold<double>(0, (a, p) => a + p.$1.miles)),
    ];
    if (rows.length <= 3) {
      return Column(
        children: [for (final (i, r) in rows.indexed) row(r.$1, r.$2, r.$3, last: i == rows.length - 1)],
      );
    }
    // Four or five lines go in two columns, so the screen does not need to scroll.
    return Column(
      children: [
        for (var i = 0; i < rows.length; i += 2)
          Row(
            children: [
              Expanded(child: row(rows[i].$1, rows[i].$2, rows[i].$3, last: true)),
              const SizedBox(width: 28),
              Expanded(
                child: i + 1 < rows.length
                    ? row(rows[i + 1].$1, rows[i + 1].$2, rows[i + 1].$3, last: true)
                    : const SizedBox(),
              ),
            ],
          ),
      ],
    );
  }

  Widget _figures(AppState s, _Ink ink) {
    final live = this.live;
    final value = live?.deduction ?? summary?.today.deduction;
    return Container(
      padding: const EdgeInsets.fromLTRB(20, 12, 12, 12),
      decoration: BoxDecoration(color: ink.card, borderRadius: BorderRadius.circular(24)),
      child: Row(
        children: [
          Expanded(
            child: InkWell(
              onTap: onDeduction,
              borderRadius: BorderRadius.circular(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    value == null ? '--' : tripMoney(value),
                    style: TextStyle(
                      fontSize: 25,
                      fontWeight: FontWeight.w600,
                      color: ink.green,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                  const SizedBox(height: 2),
                  Row(
                    children: [
                      Flexible(
                        child: Text(s.tr(live != null ? 'dash_possible_trip' : 'dash_possible_today'),
                            style: TextStyle(fontSize: 15, color: ink.dim)),
                      ),
                      const SizedBox(width: 5),
                      Icon(Icons.help_outline_rounded, size: 16, color: ink.dim),
                    ],
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(width: 12),
          if (live != null)
            _spot(
              DashboardSpot.app,
              TextButton(onPressed: onChangeApp, style: _link(ink), child: _linkText(s.tr('dash_change_app'))),
            )
          else
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text('${summary?.today.trips ?? '--'}',
                      style: TextStyle(fontSize: 25, fontWeight: FontWeight.w600, color: ink.text)),
                  const SizedBox(height: 2),
                  Text(s.tr('trips_stat_trips'), style: TextStyle(fontSize: 15, color: ink.dim)),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _detection(AppState s, _Ink ink) {
    final on = detection == DetectionLine.on;
    final text = !on
        ? s.tr('dash_detect_off')
        : detectedApp != null
            ? '${s.tr('auto_detect_status_found_label')} ${appLabel(s, detectedApp!)}'
            : s.tr('dash_detect_on');
    return Center(
      child: InkWell(
        onTap: onDetection,
        borderRadius: BorderRadius.circular(24),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 5),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 11,
                height: 11,
                decoration: BoxDecoration(shape: BoxShape.circle, color: on ? ink.green : CmColors.amber),
              ),
              const SizedBox(width: 10),
              Flexible(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(text, style: TextStyle(fontSize: 17, fontWeight: FontWeight.w500, color: ink.text)),
                    // Nothing to press: what starts the trip in each way of working.
                    if (on && detectedApp == null)
                      Text(s.tr(s.workMode == 'gig' ? 'dash_auto_hint_gig' : 'dash_auto_hint'),
                          style: TextStyle(fontSize: 14, height: 1.25, color: ink.dim)),
                  ],
                ),
              ),
              if (!on) Icon(Icons.chevron_right_rounded, size: 22, color: ink.dim),
            ],
          ),
        ),
      ),
    );
  }
}
