import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../models/offline_attendance.dart';

abstract class OfflineQueueStorage {
  Future<String?> read();
  Future<void> write(String value);
}

class OfflineQueueDataException implements Exception {
  const OfflineQueueDataException(this.message);

  final String message;

  @override
  String toString() => message;
}

class SecureOfflineQueueStorage implements OfflineQueueStorage {
  SecureOfflineQueueStorage({FlutterSecureStorage? storage})
    : _storage = storage ?? const FlutterSecureStorage();

  static const _key = 'absensi.offline.queue.v1';
  final FlutterSecureStorage _storage;

  @override
  Future<String?> read() => _storage.read(key: _key);

  @override
  Future<void> write(String value) => _storage.write(key: _key, value: value);
}

class MemoryOfflineQueueStorage implements OfflineQueueStorage {
  String? _value;

  @override
  Future<String?> read() async => _value;

  @override
  Future<void> write(String value) async {
    _value = value;
  }
}

typedef PermanentSyncErrorPredicate = bool Function(Object error);

class OfflineAttendanceQueue {
  OfflineAttendanceQueue({OfflineQueueStorage? storage})
    : _storage = storage ?? SecureOfflineQueueStorage();

  final OfflineQueueStorage _storage;

  Future<List<OfflineAttendanceEntry>> _readAll() async {
    String? raw;
    try {
      raw = await _storage.read();
    } catch (error) {
      throw OfflineQueueDataException(
        'Antrean offline tidak dapat dibaca: $error',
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
            (row) => OfflineAttendanceEntry.fromJson(
              Map<String, dynamic>.from(row as Map),
            ),
          )
          .toList(growable: false);
    } catch (error) {
      throw OfflineQueueDataException(
        'Data antrean offline rusak dan dipertahankan agar tidak tertimpa: $error',
      );
    }
  }

  /// Semua item antrean (termasuk yang berstatus gagal).
  Future<List<OfflineAttendanceEntry>> all() => _readAll();

  /// Item yang masih menunggu sinkronisasi (bukan FAILED).
  Future<List<OfflineAttendanceEntry>> pending() async => (await _readAll())
      .where((entry) => !entry.isFailed)
      .toList(growable: false);

  Future<List<OfflineAttendanceEntry>> failed() async => (await _readAll())
      .where((entry) => entry.isFailed)
      .toList(growable: false);

  Future<int> count() async => (await pending()).length;

  Future<int> failedCount() async => (await failed()).length;

  /// Cegah antrean ganda untuk aksi yang sama pada sesi/hari lokal yang sama.
  Future<bool> hasDuplicateSession({
    required String type,
    required DateTime capturedAt,
    List<OfflineAttendanceEntry>? entries,
  }) async {
    final all = entries ?? await _readAll();
    final day = DateTime(
      capturedAt.toLocal().year,
      capturedAt.toLocal().month,
      capturedAt.toLocal().day,
    );
    final sameDay =
        all
            .where((entry) => entry.localCapturedDay == day)
            .toList(growable: false)
          ..sort(
            (left, right) =>
                left.clientCapturedAt.compareTo(right.clientCapturedAt),
          );
    if (sameDay.isEmpty) return false;
    return sameDay.last.type == type;
  }

  Future<void> add(OfflineAttendanceEntry entry) async {
    final entries =
        (await _readAll())
            .where((row) => row.idempotencyKey != entry.idempotencyKey)
            .toList()
          ..add(entry);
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
    OfflineAttendanceEntry Function(OfflineAttendanceEntry entry) update,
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

  /// Kirim antrean secara FIFO. Sukses (atau duplikat idempotent yang
  /// dikonfirmasi server) menghapus item + file foto. Kegagalan sementara
  /// menghentikan antrean; kegagalan permanen ditandai FAILED beserta alasan
  /// agar tidak looping selamanya.
  Future<int> sync(
    Future<void> Function(OfflineAttendanceEntry entry) send, {
    bool retryFailed = false,
    PermanentSyncErrorPredicate? isPermanentFailure,
    void Function(OfflineAttendanceEntry entry, Object error)?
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
        await _update(entry.idempotencyKey, (row) => entry);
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
        // Hentikan antrean pada kegagalan sementara agar urutan check-in/out tetap terjaga.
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
      // File sudah tidak ada atau tidak dapat dihapus; item antrean tetap hilang.
    }
  }

  String _errorMessage(Object error) {
    final text = error.toString();
    return text.length > 500 ? text.substring(0, 500) : text;
  }

  Future<void> _save(List<OfflineAttendanceEntry> entries) async {
    await _storage.write(
      jsonEncode(entries.map((entry) => entry.toJson()).toList()),
    );
  }
}

String createIdempotencyKey() {
  final random = Random.secure();
  final bytes = List<int>.generate(16, (_) => random.nextInt(256));
  bytes[6] = (bytes[6] & 0x0f) | 0x40;
  bytes[8] = (bytes[8] & 0x3f) | 0x80;
  String hex(int value) => value.toRadixString(16).padLeft(2, '0');
  final value = bytes.map(hex).join();
  return '${value.substring(0, 8)}-${value.substring(8, 12)}-'
      '${value.substring(12, 16)}-${value.substring(16, 20)}-'
      '${value.substring(20)}';
}
