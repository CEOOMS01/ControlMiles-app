// Olympus Mont Systems LLC - ControlMiles
// lib/widgets/toll_sheet.dart
//
// Adds or changes one toll of a trip (2026-12-15): amount, day, where, whether a gig app
// or a client paid it back, and an optional photo of the receipt.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../i18n/app_texts.dart';
import '../logic/app_state.dart';
import '../models/gig_app.dart';
import '../models/session_section.dart';
import '../models/trip_toll.dart';
import '../routes/app_routes.dart';
import '../services/toll_service.dart';
import '../theme/cm_colors.dart';
import 'trip_edits.dart';

class TollSheet extends StatefulWidget {
  final SessionSection section;
  final TripToll? toll;

  /// Already typed in the trip card.
  final String? amount;
  const TollSheet({super.key, required this.section, this.toll, this.amount});

  /// Opens the form, or says the feature is Premium. True when something changed.
  static Future<bool> open(BuildContext context, SessionSection section, {TripToll? toll, String? amount}) async {
    final s = context.read<AppState>();
    if (toll == null && !s.canAddTolls) {
      await showPremium(context);
      return false;
    }
    return await showModalBottomSheet<bool>(
          context: context,
          isScrollControlled: true,
          useSafeArea: true,
          showDragHandle: true,
          builder: (_) => TollSheet(section: section, toll: toll, amount: amount),
        ) ??
        false;
  }

  static Future<void> showPremium(BuildContext context) {
    final s = context.read<AppState>();
    return showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(s.tr('premium_feature_locked_title')),
        content: Text(s.tr('tolls_premium_body')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(s.tr('cancel'))),
          FilledButton(
            onPressed: () {
              Navigator.pop(ctx);
              Navigator.pushNamed(context, AppRoutes.subscription);
            },
            child: Text(s.tr('upgrade_plan')),
          ),
        ],
      ),
    );
  }

  @override
  State<TollSheet> createState() => _TollSheetState();
}

class _TollSheetState extends State<TollSheet> {
  late final TextEditingController _amount;
  late final TextEditingController _place;
  late DateTime _day;
  late bool _reimbursed;
  Uint8List? _photo;
  bool _dropPhoto = false;
  bool _saving = false;
  String? _amountError;

  DateTime get _tripDay => DateUtils.dateOnly(widget.section.startTime.toLocal());

  @override
  void initState() {
    super.initState();
    final t = widget.toll;
    _amount = TextEditingController(text: t == null ? widget.amount ?? '' : t.amount.toStringAsFixed(2));
    _place = TextEditingController(text: t?.place ?? '');
    _day = t?.paidOn ?? _tripDay;
    _reimbursed = t?.reimbursed ?? false;
  }

  @override
  void dispose() {
    _amount.dispose();
    _place.dispose();
    super.dispose();
  }

  bool get _hasPhoto => _photo != null || (!_dropPhoto && widget.toll?.receiptPath != null);

  Future<void> _pickDay() async {
    // E-ZPass and toll-by-mail post days or weeks later than the trip.
    final today = DateUtils.dateOnly(DateTime.now());
    final late = _tripDay.add(const Duration(days: 90));
    final last = late.isAfter(today) ? today : late;
    final end = last.isBefore(_tripDay) ? _tripDay : last;
    final picked = await showDatePicker(
      context: context,
      initialDate: _day.isBefore(_tripDay) ? _tripDay : (_day.isAfter(end) ? end : _day),
      firstDate: _tripDay,
      lastDate: end,
    );
    if (picked != null && mounted) setState(() => _day = picked);
  }

  Future<void> _pickPhoto(ImageSource source) async {
    try {
      final file = await ImagePicker().pickImage(source: source, maxWidth: 1600, maxHeight: 1600, imageQuality: 80);
      if (file == null) return;
      final bytes = await file.readAsBytes();
      if (mounted) {
        setState(() {
          _photo = bytes;
          _dropPhoto = false;
        });
      }
    } catch (e) {
      debugPrint('[TollSheet] photo: $e');
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(context.read<AppState>().tr('toll_photo_failed'))));
    }
  }

  Future<void> _viewPhoto() async {
    final path = widget.toll?.receiptPath;
    Widget image;
    if (_photo != null) {
      image = Image.memory(_photo!);
    } else {
      try {
        image = Image.network(await TollService.photoUrl(path!));
      } catch (e) {
        if (mounted) TripEdits.showError(context, e);
        return;
      }
    }
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => Dialog(
        clipBehavior: Clip.antiAlias,
        child: InteractiveViewer(maxScale: 5, child: image),
      ),
    );
  }

  Future<void> _save() async {
    final s = context.read<AppState>();
    final amount = TripToll.parseAmount(_amount.text);
    if (amount == null) {
      setState(() => _amountError = s.tr('toll_amount_error'));
      return;
    }
    setState(() {
      _saving = true;
      _amountError = null;
    });
    try {
      await TollService.save(
        existing: widget.toll,
        sessionId: widget.section.sessionId,
        sectionId: widget.section.id,
        amount: amount,
        paidOn: _day,
        place: _place.text,
        reimbursed: _reimbursed,
        photo: _photo,
        removePhoto: _dropPhoto,
      );
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      TripEdits.showError(context, e);
    }
  }

  Future<void> _delete() async {
    final s = context.read<AppState>();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(s.tr('toll_delete_confirm')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(s.tr('cancel'))),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.red.shade700),
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(s.tr('delete')),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _saving = true);
    try {
      await TollService.delete(widget.toll!);
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      TripEdits.showError(context, e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = context.watch<AppState>();
    final dark = Theme.of(context).brightness == Brightness.dark;
    final dim = dark ? Colors.white60 : CmColors.inkDim;
    final app = GigAppCatalog.byId(widget.section.gigApp);
    final appName = widget.section.gigApp == 'custom'
        ? s.tr(IrsPurposeCatalog.labelKeyFor(widget.section.irsPurpose ?? 'business') ?? 'business')
        : app.shortName;
    final lang = s.currentLanguage.code;

    return Padding(
      padding: EdgeInsets.fromLTRB(20, 0, 20, 20 + MediaQuery.viewInsetsOf(context).bottom),
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(s.tr(widget.toll == null ? 'toll_add' : 'toll_edit'),
                style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
            const SizedBox(height: 4),
            Text('$appName · ${DateFormat('EEE d MMM, h:mm a', lang).format(widget.section.startTime.toLocal())}',
                style: TextStyle(fontSize: 13, color: dim)),
            const SizedBox(height: 16),
            TextField(
              controller: _amount,
              autofocus: widget.toll == null,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]'))],
              style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w800),
              decoration: InputDecoration(
                labelText: s.tr('toll_amount'),
                prefixText: r'$ ',
                errorText: _amountError,
                border: const OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _place,
              maxLength: 80,
              textCapitalization: TextCapitalization.words,
              decoration: InputDecoration(
                labelText: s.tr('toll_place'),
                counterText: '',
                border: const OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            OutlinedButton.icon(
              onPressed: _saving ? null : _pickDay,
              icon: const Icon(Icons.calendar_month_rounded, size: 18),
              label: Text(DateFormat.yMMMd(lang).format(_day)),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              value: _reimbursed,
              onChanged: _saving ? null : (v) => setState(() => _reimbursed = v),
              title: Text(s.tr('toll_reimbursed')),
              subtitle: Text(s.tr('toll_reimbursed_hint')),
            ),
            const SizedBox(height: 4),
            Text(s.tr('toll_receipt'), style: const TextStyle(fontWeight: FontWeight.w700)),
            const SizedBox(height: 6),
            if (_hasPhoto)
              Row(
                children: [
                  Icon(Icons.receipt_long_rounded, color: Theme.of(context).colorScheme.primary),
                  const SizedBox(width: 8),
                  Expanded(child: TextButton(onPressed: _viewPhoto, child: Text(s.tr('toll_receipt_view')))),
                  IconButton(
                    tooltip: s.tr('delete'),
                    icon: const Icon(Icons.close_rounded),
                    onPressed: _saving
                        ? null
                        : () => setState(() {
                              _photo = null;
                              _dropPhoto = true;
                            }),
                  ),
                ],
              )
            else
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: _saving ? null : () => _pickPhoto(ImageSource.camera),
                      icon: const Icon(Icons.photo_camera_rounded, size: 18),
                      label: Text(s.tr('toll_photo_camera'), maxLines: 1, overflow: TextOverflow.ellipsis),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: _saving ? null : () => _pickPhoto(ImageSource.gallery),
                      icon: const Icon(Icons.photo_library_rounded, size: 18),
                      label: Text(s.tr('toll_photo_gallery'), maxLines: 1, overflow: TextOverflow.ellipsis),
                    ),
                  ),
                ],
              ),
            const SizedBox(height: 18),
            SizedBox(
              width: double.infinity,
              child: FilledButton(
                onPressed: _saving ? null : _save,
                style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(50)),
                child: _saving
                    ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2.2))
                    : Text(s.tr('save')),
              ),
            ),
            if (widget.toll != null)
              SizedBox(
                width: double.infinity,
                child: TextButton(
                  onPressed: _saving ? null : _delete,
                  style: TextButton.styleFrom(foregroundColor: Colors.red),
                  child: Text(s.tr('toll_delete')),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
