// Olympus Mont Systems LLC - ControlMiles
// lib/screens/tolls_screen.dart
//
// Tolls (2026-12-15, Premium): what the driver paid on business and gig-app trips, month
// by month, for deduction purposes. A toll counts in the month of its trip, as in the
// report. Without Premium the tolls already saved are still shown; only adding is locked.

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../i18n/app_texts.dart';
import '../logic/app_state.dart';
import '../models/gig_app.dart';
import '../models/session_section.dart';
import '../models/trip_toll.dart';
import '../services/toll_service.dart';
import '../theme/cm_colors.dart';
import '../widgets/brand_loader.dart';
import '../widgets/cm_dark_app_bar.dart';
import '../widgets/toll_sheet.dart';
import '../widgets/trip_card.dart' show tripDistance, tripMoney, tripUnit;
import '../widgets/trip_edits.dart';

typedef TollsPreview = ({List<TripToll> tolls, List<SessionSection> sections});

class TollsScreen extends StatefulWidget {
  /// Test/preview only: what to show without a connection.
  final TollsPreview? preview;
  const TollsScreen({super.key, this.preview});

  @override
  State<TollsScreen> createState() => _TollsScreenState();
}

class _TollsScreenState extends State<TollsScreen> {
  bool _loading = true;
  bool _failed = false;
  List<TripToll> _tolls = [];
  Map<String, SessionSection> _sections = {};
  late DateTime _month;

  static const _sectionFields = 'id, session_id, user_id, gig_app, section_status, start_time, end_time, '
      'total_miles, irs_purpose, start_address, end_address';

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    _month = DateTime(now.year, now.month);
    TollService.changes.addListener(_load);
    _load();
  }

  @override
  void dispose() {
    TollService.changes.removeListener(_load);
    super.dispose();
  }

  Future<void> _load() async {
    final preview = widget.preview;
    if (preview != null) {
      _tolls = preview.tolls;
      _sections = {for (final s in preview.sections) s.id: s};
      _loading = false;
      return;
    }
    try {
      final tolls = await TollService.all();
      final sections = <String, SessionSection>{};
      final ids = {for (final t in tolls) t.sectionId}.toList();
      // In parts: every id goes in the address of the request.
      for (var i = 0; i < ids.length; i += 100) {
        final rows = await Supabase.instance.client
            .from('session_sections')
            .select(_sectionFields)
            .inFilter('id', ids.sublist(i, i + 100 > ids.length ? ids.length : i + 100));
        for (final row in rows) {
          final s = SessionSection.fromMap(row);
          sections[s.id] = s;
        }
      }
      if (!mounted) return;
      setState(() {
        _tolls = tolls;
        _sections = sections;
        _loading = false;
        _failed = false;
      });
    } catch (e) {
      debugPrint('[TollsScreen] load: $e');
      if (mounted) {
        setState(() {
          _loading = false;
          _failed = true;
        });
      }
    }
  }

  DateTime _at(TripToll t) => _sections[t.sectionId]?.startTime.toLocal() ?? t.paidOn;

  List<TripToll> get _monthTolls => [
        for (final t in _tolls)
          if (_at(t).year == _month.year && _at(t).month == _month.month) t,
      ]..sort((a, b) => _at(b).compareTo(_at(a)));

  Future<void> _add() async {
    final s = context.read<AppState>();
    if (!s.canAddTolls) {
      await TollSheet.showPremium(context);
      return;
    }
    final section = await showModalBottomSheet<SessionSection>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (_) => const _PickTrip(fields: _sectionFields),
    );
    if (section != null && mounted) await TollSheet.open(context, section);
  }

  void _move(int months) => setState(() => _month = DateTime(_month.year, _month.month + months));

  @override
  Widget build(BuildContext context) {
    final s = context.watch<AppState>();
    final dark = Theme.of(context).brightness == Brightness.dark;
    final dim = dark ? Colors.white60 : CmColors.inkDim;
    final month = _monthTolls;
    final totals = TollTotals.of(month, _sections);
    final now = DateTime.now();

    return Scaffold(
      backgroundColor: dark ? CmColors.night : CmColors.cream,
      appBar: cmDarkAppBar(context, s.tr('tolls_title')),
      floatingActionButton: _loading || _failed
          ? null
          : FloatingActionButton.extended(
              onPressed: _add,
              icon: Icon(s.canAddTolls ? Icons.add_rounded : Icons.lock_outline_rounded),
              label: Text(s.tr('toll_add')),
            ),
      body: _loading
          ? const Center(child: BrandLoader())
          : _failed
              ? Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(s.tr('something_went_wrong'), style: TextStyle(color: dim)),
                      const SizedBox(height: 8),
                      TextButton(
                        onPressed: () {
                          setState(() => _loading = true);
                          _load();
                        },
                        child: Text(s.tr('retry')),
                      ),
                    ],
                  ),
                )
              : RefreshIndicator(
                  onRefresh: _load,
                  child: ListView(
                    physics: const AlwaysScrollableScrollPhysics(),
                    padding: const EdgeInsets.fromLTRB(16, 10, 16, 100),
                    children: [
                      Row(
                        children: [
                          IconButton(onPressed: () => _move(-1), icon: const Icon(Icons.chevron_left_rounded)),
                          Expanded(
                            child: Text(
                              DateFormat('MMMM yyyy', s.currentLanguage.code).format(_month),
                              textAlign: TextAlign.center,
                              style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
                            ),
                          ),
                          IconButton(
                            onPressed: _month.isBefore(DateTime(now.year, now.month)) ? () => _move(1) : null,
                            icon: const Icon(Icons.chevron_right_rounded),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      _card(
                        dark,
                        Column(
                          children: [
                            _line(s.tr('tolls_paid'), tripMoney(totals.paid), dim),
                            const SizedBox(height: 6),
                            _line(s.tr('tolls_reimbursed'), tripMoney(totals.reimbursed), dim),
                            const Divider(height: 18),
                            _line(
                              s.tr('tolls_possible'),
                              tripMoney(totals.deductible),
                              dark ? Colors.white : CmColors.ink,
                              strong: true,
                            ),
                          ],
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(4, 8, 4, 12),
                        child: Text(s.tr('tolls_note'), style: TextStyle(fontSize: 12, height: 1.4, color: dim)),
                      ),
                      if (month.isEmpty)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 36),
                          child: Column(
                            children: [
                              Icon(Icons.toll_rounded, size: 46, color: dim),
                              const SizedBox(height: 10),
                              Text(s.tr('tolls_empty'), textAlign: TextAlign.center, style: TextStyle(color: dim)),
                            ],
                          ),
                        ),
                      for (final t in month) _row(s, t, dark, dim),
                    ],
                  ),
                ),
    );
  }

  Widget _card(bool dark, Widget child) => Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: dark ? CmColors.nightCard : Colors.white,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: dark ? CmColors.ink : CmColors.sand),
        ),
        child: child,
      );

  Widget _line(String label, String value, Color color, {bool strong = false}) => Row(
        children: [
          Expanded(
            child: Text(label,
                style: TextStyle(color: color, fontSize: strong ? 15 : 13.5, fontWeight: strong ? FontWeight.w700 : null)),
          ),
          Text(value, style: TextStyle(color: color, fontSize: strong ? 20 : 14, fontWeight: FontWeight.w800)),
        ],
      );

  Widget _row(AppState s, TripToll t, bool dark, Color dim) {
    final section = _sections[t.sectionId];
    final app = GigAppCatalog.byId(section?.gigApp ?? 'custom');
    final counts = section != null && TripToll.allowedOn(section);
    final what = section == null || section.gigApp == 'custom'
        ? s.tr(IrsPurposeCatalog.labelKeyFor(section?.irsPurpose) ?? 'trips_no_category')
        : app.shortName;
    final status = t.reimbursed
        ? s.tr('tolls_reimbursed')
        : counts
            ? null
            : s.tr('toll_not_counted');
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: dark ? CmColors.nightCard : Colors.white,
        borderRadius: BorderRadius.circular(14),
        child: ListTile(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: BorderSide(color: dark ? CmColors.ink : CmColors.sand),
          ),
          leading: Icon(app.icon, color: app.color),
          title: Text((t.place ?? '').isEmpty ? what : t.place!, maxLines: 1, overflow: TextOverflow.ellipsis),
          subtitle: Text(
            [
              DateFormat('EEE d MMM', s.currentLanguage.code).format(t.paidOn),
              if ((t.place ?? '').isNotEmpty) what,
              ?status,
            ].join(' · '),
            style: TextStyle(fontSize: 12.5, color: dim),
          ),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (t.receiptPath != null) ...[
                Icon(Icons.receipt_long_rounded, size: 16, color: dim),
                const SizedBox(width: 6),
              ],
              Text(
                tripMoney(t.amount),
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w800,
                  color: status == null ? null : dim,
                ),
              ),
            ],
          ),
          onTap: section == null ? null : () => TollSheet.open(context, section, toll: t),
        ),
      ),
    );
  }
}

/// The last business and gig-app trips, to say which one the toll was on.
class _PickTrip extends StatefulWidget {
  final String fields;
  const _PickTrip({required this.fields});

  @override
  State<_PickTrip> createState() => _PickTripState();
}

class _PickTripState extends State<_PickTrip> {
  List<SessionSection>? _trips;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final user = Supabase.instance.client.auth.currentUser;
      if (user == null) return;
      final rows = await Supabase.instance.client
          .from('session_sections')
          .select(widget.fields)
          .eq('user_id', user.id)
          .isFilter('organization_id', null)
          .inFilter('section_status', ['closed', 'switched'])
          .gte('start_time', DateTime.now().toUtc().subtract(const Duration(days: 120)).toIso8601String())
          .order('start_time', ascending: false)
          .limit(400);
      final trips = [for (final row in rows) SessionSection.fromMap(row)].where(TripToll.allowedOn).toList();
      if (mounted) setState(() => _trips = trips);
    } catch (e) {
      if (!mounted) return;
      TripEdits.showError(context, e);
      Navigator.pop(context);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = context.watch<AppState>();
    final dark = Theme.of(context).brightness == Brightness.dark;
    final dim = dark ? Colors.white60 : CmColors.inkDim;
    final trips = _trips;
    return SizedBox(
      height: MediaQuery.sizeOf(context).height * 0.7,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
            child: Text(s.tr('toll_pick_trip'), style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
          ),
          Expanded(
            child: trips == null
                ? const Center(child: BrandLoader(size: 36))
                : trips.isEmpty
                    ? Center(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 32),
                          child: Text(s.tr('toll_no_trips'), textAlign: TextAlign.center, style: TextStyle(color: dim)),
                        ),
                      )
                    : ListView.builder(
                        itemCount: trips.length,
                        itemBuilder: (_, i) {
                          final t = trips[i];
                          final app = GigAppCatalog.byId(t.gigApp);
                          final name = t.gigApp == 'custom'
                              ? s.tr(IrsPurposeCatalog.labelKeyFor(t.irsPurpose) ?? 'business')
                              : app.shortName;
                          final route = [t.startAddress, t.endAddress]
                              .where((a) => (a ?? '').isNotEmpty)
                              .map((a) => a!.split(',').first)
                              .join(' → ');
                          return ListTile(
                            leading: Icon(app.icon, color: app.color),
                            title: Text(
                              '$name · ${DateFormat('EEE d MMM, h:mm a', s.currentLanguage.code).format(t.startTime.toLocal())}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            subtitle: route.isEmpty ? null : Text(route, maxLines: 1, overflow: TextOverflow.ellipsis),
                            trailing: Text('${tripDistance(s, t.totalMiles)} ${tripUnit(s)}', style: TextStyle(color: dim)),
                            onTap: () => Navigator.pop(context, t),
                          );
                        },
                      ),
          ),
        ],
      ),
    );
  }
}
