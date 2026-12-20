import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../models/offline_client_visit.dart';
import 'offline_attendance_queue.dart';

/// Penyimpanan antrean kunjungan offline di `flutter_secure_storage` dengan
/// kunci terpisah dari antrean absensi. Di lingkungan test, platform channel
/// tidak menjawab sehingga default jatuh ke memori kecuali injeksi diberikan.
class SecureOfflineVisitQueueStorage implements OfflineQueueStorage {
  SecureOfflineVisitQueueStorage({FlutterSecureStorage? storage})
    : _storage = storage ?? const FlutterSecureStorage();

  static const _key = 'absensi.offline.client_visits.v1';
  final FlutterSecureStorage _storage;

  @override
  Future<String?> read() => _storage.read(key: _key);

  @override
  Future<void> write(String value) => _storage.write(key: _key, value: value);
}

class MemoryOfflineVisitQueueStorage implements OfflineQueueStorage {
  String? _value;

  @override
  Future<String?> read() async => _value;

  @override
  Future<void> write(String value) async {
    _value = value;
  }
}

class OfflineClientVisitQueue {
  OfflineClientVisitQueue({OfflineQueueStorage? storage})
    : _storage = storage ?? _defaultStorage();

  static OfflineQueueStorage _defaultStorage() {
    final isTest =
        const bool.fromEnvironment('FLUTTER_TEST') ||
        Platform.environment.containsKey('FLUTTER_TEST');
    return isTest
        ? MemoryOfflineVisitQueueStorage()
        : SecureOfflineVisitQueueStorage();
  }

  final OfflineQueueStorage _storage;

  Future<List<OfflineClientVisitEntry>> _readAll() async {
    String? raw;
    try {
      raw = await _storage.read();
    } catch (error) {
      throw OfflineQueueDataException(
        'Antrean kunjungan offline tidak dapat dibaca: $error',
      );
    }
    if (raw == null || raw.isEmpty) return const [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) {
        throw const FormatException('format antrean bukan daftar');
      }
      if (decoded.any((row) => row is! Map)) {
        throw const FormatException('format item antrean tidak valid');
      }
      return decoded
          .map(
            (row) => OfflineClientVisitEntry.fromJson(
              Map<String, dynamic>.from(row as Map),
            ),
          )
          .toList(growable: false);
    } catch (error) {
      throw OfflineQueueDataException(
        'Data antrean kunjungan offline rusak dan dipertahankan agar tidak tertimpa: $error',
      );
    }
  }

  Future<List<OfflineClientVisitEntry>> all() => _readAll();

  Future<List<OfflineClientVisitEntry>> pending() async => (await _readAll())
      .where((entry) => !entry.isFailed)
      .toList(growable: false);

  Future<List<OfflineClientVisitEntry>> failed() async => (await _readAll())
      .where((entry) => entry.isFailed)
      .toList(growable: false);

  Future<int> count() async => (await pending()).length;

  Future<int> failedCount() async => (await failed()).length;

  /// Tambah item tanpa menggandakan kunci idempotensi yang sama.
  Future<void> add(OfflineClientVisitEntry entry) async {
    final entries = (await _readAll())
        .where((row) => row.idempotencyKey != entry.idempotencyKey)
        .toList();
    entries.add(entry);
    await _save(entries);
  }

  Future<void> remove(String idempotencyKey) async {
    final entries = (await _readAll())
        .where((entry) => entry.idempotencyKey != idempotencyKey)
        .toList(growable: false);
    await _save(entries);
  }

  Future<void> _update(
    String idempotencyKey,
    OfflineClientVisitEntry Function(OfflineClientVisitEntry entry) update,
  ) async {
    final entries = await _readAll();
    await _save(
      entries
          .map(
            (entry) =>
                entry.idempotencyKey == idempotencyKey ? update(entry) : entry,
          )
          .toList(growable: false),
    );
  }

  /// Kirim antrean kunjungan FIFO. Sukses (atau replay idempotent server)
  /// menghapus item dan file foto. Kegagalan sementara menghentikan antrean;
  /// kegagalan permanen ditandai FAILED beserta alasannya.
  Future<int> sync(
    Future<void> Function(OfflineClientVisitEntry entry) send, {
    bool retryFailed = false,
    PermanentSyncErrorPredicate? isPermanentFailure,
    void Function(OfflineClientVisitEntry entry, Object error)?
    onPermanentFailure,
  }) async {
    final entries = await _readAll();
    var synced = 0;
    for (final original in entries) {
      if (original.isFailed && !retryFailed) continue;
      final entry = original.isFailed
          ? original.copyWith(status: 'PENDING', clearLastError: true)
          : original;
      if (original.isFailed) {
        await _update(entry.idempotencyKey, (_) => entry);
      }
      try {
        await send(entry);
        await remove(entry.idempotencyKey);
        await _deletePhoto(entry.photoPath);
        synced += 1;
      } catch (error) {
        final permanent = isPermanentFailure?.call(error) ?? false;
        if (permanent) {
          final message = _errorMessage(error);
          await _update(
            entry.idempotencyKey,
            (row) => row.copyWith(
              status: 'FAILED',
              lastError: message,
              lastAttemptAt: DateTime.now().toUtc(),
            ),
          );
          onPermanentFailure?.call(entry, error);
          continue;
        }
        await _update(
          entry.idempotencyKey,
          (row) => row.copyWith(
            lastError: _errorMessage(error),
            lastAttemptAt: DateTime.now().toUtc(),
          ),
        );
        break;
      }
    }
    return synced;
  }

  Future<void> _deletePhoto(String path) async {
    if (path.isEmpty) return;
    try {
      final file = File(path);
      if (await file.exists()) await file.delete();
    } catch (_) {
      // Item antrean tetap dihapus walau file sudah tidak ada.
    }
  }

  String _errorMessage(Object error) {
    final text = error.toString();
    return text.length > 500 ? text.substring(0, 500) : text;
  }

  Future<void> _save(List<OfflineClientVisitEntry> entries) async {
    await _storage.write(
      jsonEncode(entries.map((entry) => entry.toJson()).toList()),
    );
  }
}
