import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../models/offline_submission.dart';
import 'offline_attendance_queue.dart';
import 'offline_photo_storage.dart';

class OfflineSubmissionQueue {
  OfflineSubmissionQueue({
    OfflineQueueStorage? storage,
    Future<Directory> Function()? attachmentDirectory,
  }) : _storage = storage ?? _defaultStorage(),
       _attachmentDirectory =
           attachmentDirectory ?? offlineSubmissionAttachmentDirectory;

  static OfflineQueueStorage _defaultStorage() {
    final isTest =
        const bool.fromEnvironment('FLUTTER_TEST') ||
        Platform.environment.containsKey('FLUTTER_TEST');
    return isTest
        ? MemoryOfflineQueueStorage()
        : SecureOfflineSubmissionQueueStorage();
  }

  final OfflineQueueStorage _storage;
  final Future<Directory> Function() _attachmentDirectory;

  Future<List<OfflineSubmissionEntry>> _readAll() async {
    String? raw;
    try {
      raw = await _storage.read();
    } catch (error) {
      throw OfflineQueueDataException(
        'Antrean pengajuan offline tidak dapat dibaca: $error',
      );
    }
    if (raw == null || raw.isEmpty) return const [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) {
        throw const FormatException('format antrean bukan daftar');
      }
      return decoded
          .map(
            (row) => OfflineSubmissionEntry.fromJson(
              Map<String, dynamic>.from(row as Map),
            ),
          )
          .toList(growable: false);
    } catch (error) {
      throw OfflineQueueDataException(
        'Data antrean pengajuan rusak dan dipertahankan agar tidak tertimpa: $error',
      );
    }
  }

  Future<List<OfflineSubmissionEntry>> all() => _readAll();

  Future<List<OfflineSubmissionEntry>> pending() async =>
      (await _readAll()).where((entry) => !entry.isFailed).toList();

  Future<List<OfflineSubmissionEntry>> failed() async =>
      (await _readAll()).where((entry) => entry.isFailed).toList();

  Future<void> add({
    required String idempotencyKey,
    required String kind,
    required Map<String, dynamic> payload,
    Uint8List? attachmentBytes,
    String? attachmentFilename,
    String? attachmentContentType,
  }) async {
    String? attachmentPath;
    if (attachmentBytes != null) {
      final directory = await _attachmentDirectory();
      await directory.create(recursive: true);
      final extension = _extension(attachmentFilename ?? 'attachment.bin');
      attachmentPath = '${directory.path}/$idempotencyKey$extension';
      await File(attachmentPath).writeAsBytes(attachmentBytes, flush: true);
    }
    try {
      final entries = await _readAll();
      if (entries.any((entry) => entry.idempotencyKey == idempotencyKey)) {
        return;
      }
      entries.add(
        OfflineSubmissionEntry(
          idempotencyKey: idempotencyKey,
          kind: kind,
          payload: payload,
          attachmentPath: attachmentPath,
          attachmentFilename: attachmentFilename,
          attachmentContentType: attachmentContentType,
        ),
      );
      await _save(entries);
    } catch (_) {
      if (attachmentPath != null) {
        try {
          await File(attachmentPath).delete();
        } catch (_) {}
      }
      rethrow;
    }
  }

  Future<void> remove(String key) async {
    final entries = (await _readAll())
        .where((entry) => entry.idempotencyKey != key)
        .toList();
    await _save(entries);
  }

  Future<void> _update(
    String key,
    OfflineSubmissionEntry Function(OfflineSubmissionEntry) update,
  ) async {
    final entries = await _readAll();
    await _save(
      entries
          .map((entry) => entry.idempotencyKey == key ? update(entry) : entry)
          .toList(),
    );
  }

  Future<int> sync(
    Future<void> Function(OfflineSubmissionEntry) send, {
    bool retryFailed = false,
    bool Function(Object error)? isPermanentFailure,
  }) async {
    var synced = 0;
    for (final original in await _readAll()) {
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
        await _deleteAttachment(entry.attachmentPath);
        synced += 1;
      } catch (error) {
        if (isPermanentFailure?.call(error) ?? false) {
          await _update(
            entry.idempotencyKey,
            (row) => row.copyWith(
              status: 'FAILED',
              lastError: _errorMessage(error),
              lastAttemptAt: DateTime.now().toUtc(),
            ),
          );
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

  Future<void> _deleteAttachment(String? path) async {
    if (path == null || path.isEmpty) return;
    try {
      final file = File(path);
      if (await file.exists()) await file.delete();
    } catch (_) {}
  }

  Future<void> _save(List<OfflineSubmissionEntry> entries) => _storage.write(
    jsonEncode(entries.map((entry) => entry.toJson()).toList()),
  );

  String _errorMessage(Object error) {
    final text = error.toString();
    return text.length > 500 ? text.substring(0, 500) : text;
  }

  String _extension(String filename) {
    final lower = filename.toLowerCase();
    if (lower.endsWith('.png')) return '.png';
    if (lower.endsWith('.webp')) return '.webp';
    if (lower.endsWith('.pdf')) return '.pdf';
    if (lower.endsWith('.jpg') || lower.endsWith('.jpeg')) return '.jpg';
    return '.bin';
  }
}

class SecureOfflineSubmissionQueueStorage implements OfflineQueueStorage {
  SecureOfflineSubmissionQueueStorage({FlutterSecureStorage? storage})
    : _storage = storage ?? const FlutterSecureStorage();

  static const _key = 'absensi.offline.submissions.v1';
  final FlutterSecureStorage _storage;

  @override
  Future<String?> read() => _storage.read(key: _key);

  @override
  Future<void> write(String value) => _storage.write(key: _key, value: value);
}

class MemoryOfflineSubmissionQueueStorage implements OfflineQueueStorage {
  String? _value;

  @override
  Future<String?> read() async => _value;

  @override
  Future<void> write(String value) async {
    _value = value;
  }
}
