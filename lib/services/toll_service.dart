// Olympus Mont Systems LLC - ControlMiles
// lib/services/toll_service.dart
//
// Reads and writes trip_tolls and the receipt photos (2026-12-15). Adding one is Premium;
// the database decides (TOLLS_PREMIUM), the app only says it before.

import 'package:flutter/foundation.dart';
import 'package:flutter_image_compress/flutter_image_compress.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';

import '../models/trip_toll.dart';

class TollService {
  TollService._();

  static const _table = 'trip_tolls';
  static const _bucket = 'toll_receipts';

  /// Goes up after every change, so the screens that show tolls reload them.
  static final ValueNotifier<int> changes = ValueNotifier(0);

  static SupabaseClient get _db => Supabase.instance.client;

  static String _day(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  /// Every toll of the driver, newest first.
  static Future<List<TripToll>> all() async {
    final user = _db.auth.currentUser;
    if (user == null) return const [];
    final tolls = <TripToll>[];
    for (var from = 0;; from += 500) {
      final page = await _db
          .from(_table)
          .select('id, session_id, section_id, amount, paid_on, place, reimbursed, receipt_path')
          .eq('user_id', user.id)
          .order('paid_on', ascending: false)
          .order('created_at', ascending: false)
          .range(from, from + 499);
      tolls.addAll([for (final row in page) TripToll.fromMap(row)]);
      if (page.length < 500) return tolls;
    }
  }

  /// The same for a screen that must show its trips with or without them.
  static Future<List<TripToll>> allOrNone() async {
    try {
      return await all();
    } catch (e) {
      debugPrint('[TollService] tolls not read: $e');
      return const [];
    }
  }

  /// Saves a new toll, or the changes to [existing]. [photo]: a new receipt picture.
  static Future<void> save({
    TripToll? existing,
    required String sessionId,
    required String sectionId,
    required double amount,
    required DateTime paidOn,
    String? place,
    required bool reimbursed,
    Uint8List? photo,
    bool removePhoto = false,
  }) async {
    final user = _db.auth.currentUser;
    if (user == null) throw const AuthException('JWT expired');
    final id = existing?.id ?? const Uuid().v4();
    final trimmed = place?.trim() ?? '';

    String? uploaded;
    if (photo != null) {
      // A new name each time: there is nothing to overwrite, and a failed save leaves the
      // old picture as it was.
      uploaded = '${user.id}/${id}_${DateTime.now().millisecondsSinceEpoch}.jpg';
      await _db.storage.from(_bucket).uploadBinary(
            uploaded,
            await _asJpeg(photo),
            fileOptions: const FileOptions(contentType: 'image/jpeg'),
          );
    }
    final values = <String, dynamic>{
      'amount': amount,
      'paid_on': _day(paidOn),
      'place': trimmed.isEmpty ? null : trimmed,
      'reimbursed': reimbursed,
      'receipt_path': uploaded ?? (removePhoto ? null : existing?.receiptPath),
    };
    try {
      if (existing == null) {
        await _db.from(_table).insert({
          'id': id,
          'user_id': user.id,
          'session_id': sessionId,
          'section_id': sectionId,
          ...values,
        });
      } else {
        await _db.from(_table).update(values).eq('id', id);
      }
    } catch (_) {
      if (uploaded != null) await _removePhotos([uploaded]);
      rethrow;
    }
    final old = existing?.receiptPath;
    if (old != null && (uploaded != null || removePhoto)) await _removePhotos([old]);
    changes.value++;
  }

  static Future<void> delete(TripToll toll) async {
    await _db.from(_table).delete().eq('id', toll.id);
    if (toll.receiptPath != null) await _removePhotos([toll.receiptPath!]);
    changes.value++;
  }

  /// After a trip is deleted the database drops its tolls; their pictures go here.
  static Future<void> removePhotosOf(Iterable<TripToll> tolls) async {
    final paths = [for (final t in tolls) ?t.receiptPath];
    if (paths.isNotEmpty) await _removePhotos(paths);
  }

  static Future<void> _removePhotos(List<String> paths) async {
    try {
      await _db.storage.from(_bucket).remove(paths);
    } catch (e) {
      debugPrint('[TollService] photo not removed: $e');
    }
  }

  /// A link that works for five minutes (the bucket is private).
  static Future<String> photoUrl(String path) => _db.storage.from(_bucket).createSignedUrl(path, 300);

  static Future<Uint8List> _asJpeg(Uint8List original) =>
      FlutterImageCompress.compressWithList(original, minWidth: 1600, minHeight: 1600, quality: 80);
}
