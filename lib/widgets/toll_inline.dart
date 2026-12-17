// Olympus Mont Systems LLC - ControlMiles
// lib/widgets/toll_inline.dart
//
// A toll typed inside the trip's own card (2026-12-15): the amount and Save. On a trip with
// several legs the driver says which one it was on. The day, the place and the receipt are
// in the whole form (toll_sheet.dart), one tap away.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../logic/app_state.dart';
import '../models/gig_app.dart';
import '../models/session_section.dart';
import '../models/trip_toll.dart';
import '../services/toll_service.dart';
import '../theme/cm_colors.dart';
import 'toll_sheet.dart';
import 'trip_edits.dart';

class TollInline extends StatefulWidget {
  /// The legs that can have a toll, in order. Never empty.
  final List<SessionSection> sections;

  /// Saved here or in the whole form: the card closes this.
  final VoidCallback onDone;

  /// Only tests pass one.
  final Future<void> Function(SessionSection section, double amount, bool reimbursed)? save;

  const TollInline({super.key, required this.sections, required this.onDone, this.save});

  @override
  State<TollInline> createState() => _TollInlineState();
}

class _TollInlineState extends State<TollInline> {
  final _amount = TextEditingController();
  late String _leg = widget.sections.last.id;
  bool _reimbursed = false;
  bool _saving = false;
  String? _error;

  SessionSection get _section =>
      widget.sections.firstWhere((s) => s.id == _leg, orElse: () => widget.sections.last);

  @override
  void dispose() {
    _amount.dispose();
    super.dispose();
  }

  static Future<void> _store(SessionSection section, double amount, bool reimbursed) => TollService.save(
        sessionId: section.sessionId,
        sectionId: section.id,
        amount: amount,
        paidOn: DateUtils.dateOnly(section.startTime.toLocal()),
        reimbursed: reimbursed,
      );

  Future<void> _save() async {
    if (_saving) return;
    final s = context.read<AppState>();
    final amount = TripToll.parseAmount(_amount.text);
    if (amount == null) {
      setState(() => _error = s.tr('toll_amount_error'));
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await (widget.save ?? _store)(_section, amount, _reimbursed);
      if (mounted) widget.onDone();
    } catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      TripEdits.showError(context, e);
    }
  }

  Future<void> _more() async {
    final saved = await TollSheet.open(context, _section, amount: _amount.text);
    if (saved && mounted) widget.onDone();
  }

  String _legName(AppState s, SessionSection leg) {
    final name = leg.gigApp == 'custom'
        ? s.tr(IrsPurposeCatalog.labelKeyFor(leg.irsPurpose ?? 'business') ?? 'business')
        : GigAppCatalog.byId(leg.gigApp).shortName;
    return '$name · ${DateFormat('h:mm a').format(leg.startTime.toLocal())}';
  }

  @override
  Widget build(BuildContext context) {
    final s = context.watch<AppState>();
    final dark = Theme.of(context).brightness == Brightness.dark;
    final dim = dark ? Colors.white70 : CmColors.inkDim;
    return Material(
      color: dark ? CmColors.night : CmColors.cream,
      child: Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (widget.sections.length > 1) ...[
            Text(s.tr('toll_which_leg'), style: TextStyle(fontSize: 13, color: dim)),
            const SizedBox(height: 6),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                for (final leg in widget.sections)
                  ChoiceChip(
                    label: Text(_legName(s, leg)),
                    selected: leg.id == _leg,
                    onSelected: _saving ? null : (_) => setState(() => _leg = leg.id),
                  ),
              ],
            ),
            const SizedBox(height: 10),
          ],
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: TextField(
                  controller: _amount,
                  autofocus: true,
                  enabled: !_saving,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]'))],
                  textInputAction: TextInputAction.done,
                  onSubmitted: (_) => _save(),
                  style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700),
                  decoration: InputDecoration(
                    labelText: s.tr('toll_amount'),
                    prefixText: r'$ ',
                    errorText: _error,
                    errorMaxLines: 3,
                    filled: true,
                    fillColor: dark ? CmColors.nightCard : Colors.white,
                    border: const OutlineInputBorder(),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              FilledButton(
                onPressed: _saving ? null : _save,
                style: FilledButton.styleFrom(
                  minimumSize: const Size(84, 56),
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                ),
                child: _saving
                    ? const SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2.2))
                    : Text(s.tr('save')),
              ),
            ],
          ),
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            visualDensity: VisualDensity.compact,
            controlAffinity: ListTileControlAffinity.leading,
            value: _reimbursed,
            onChanged: _saving ? null : (v) => setState(() => _reimbursed = v ?? false),
            title: Text(s.tr('toll_reimbursed'), style: const TextStyle(fontSize: 15)),
          ),
          TextButton.icon(
            onPressed: _saving ? null : _more,
            icon: const Icon(Icons.receipt_long_rounded, size: 18),
            label: Text(s.tr('toll_more')),
          ),
        ],
      ),
      ),
    );
  }
}
