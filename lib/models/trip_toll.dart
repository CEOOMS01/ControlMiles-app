// Olympus Mont Systems LLC - ControlMiles
// lib/models/trip_toll.dart
//
// A toll the driver paid on a business or gig-app trip (2026-12-15, Premium; table
// trip_tolls). It belongs to one leg of the trip (a session section), because the leg is
// what has the category and the gig app: if the driver later changes the trip to
// Personal, its tolls stop counting by themselves.

import 'session_section.dart';

class TripToll {
  final String id;
  final String sessionId;
  final String sectionId;
  final double amount;

  /// Day only (no time).
  final DateTime paidOn;
  final String? place;

  /// A gig app or a client paid it back: kept on record, not counted.
  final bool reimbursed;

  /// File in the private toll_receipts bucket.
  final String? receiptPath;

  const TripToll({
    required this.id,
    required this.sessionId,
    required this.sectionId,
    required this.amount,
    required this.paidOn,
    this.place,
    this.reimbursed = false,
    this.receiptPath,
  });

  static const double maxAmount = 500;

  factory TripToll.fromMap(Map<String, dynamic> map) {
    final raw = map['amount'];
    return TripToll(
      id: map['id'] as String,
      sessionId: map['session_id'] as String,
      sectionId: map['section_id'] as String,
      amount: raw is num ? raw.toDouble() : double.tryParse('$raw') ?? 0,
      paidOn: DateTime.parse(map['paid_on'] as String),
      place: map['place'] as String?,
      reimbursed: map['reimbursed'] == true,
      receiptPath: map['receipt_path'] as String?,
    );
  }

  /// "4.50" or "4,50" -> 4.5. Null when it is not a toll the server would take.
  static double? parseAmount(String text) {
    final v = double.tryParse(text.trim().replaceAll(r'$', '').replaceAll(',', '.'));
    if (v == null || !v.isFinite) return null;
    final cents = (v * 100).round();
    return cents > 0 && cents <= maxAmount * 100 ? cents / 100 : null;
  }

  /// Only these legs may have a toll (fn_trip_tolls_guard enforces the same).
  static bool allowedOn(SessionSection s) => s.gigApp != 'custom' || businessPurposes.contains(s.irsPurpose);

  static const businessPurposes = {'business', 'delivery', 'errand', 'client', 'travel'};
}

/// What a group of tolls adds up to. [sections] are the legs they belong to: a toll whose
/// leg is not business any more counts as paid, never as a possible deduction.
class TollTotals {
  final double paid;
  final double reimbursed;
  final double deductible;
  const TollTotals({this.paid = 0, this.reimbursed = 0, this.deductible = 0});

  factory TollTotals.of(Iterable<TripToll> tolls, Map<String, SessionSection> sections) {
    // In cents, so a long list of tolls never drifts.
    var paid = 0, back = 0, counts = 0;
    for (final t in tolls) {
      final cents = (t.amount * 100).round();
      paid += cents;
      if (t.reimbursed) {
        back += cents;
        continue;
      }
      final s = sections[t.sectionId];
      if (s != null && TripToll.allowedOn(s)) counts += cents;
    }
    return TollTotals(paid: paid / 100, reimbursed: back / 100, deductible: counts / 100);
  }
}
