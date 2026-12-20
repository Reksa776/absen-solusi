import 'dart:io';

import 'package:absensi_mobile/models/offline_attendance.dart';
import 'package:absensi_mobile/services/offline_attendance_queue.dart';
import 'package:flutter_test/flutter_test.dart';

OfflineAttendanceEntry entry(
  String key, {
  String type = 'CHECK_IN',
  DateTime? capturedAt,
  String? photoPath,
  String? deviceId,
}) {
  return OfflineAttendanceEntry(
    type: type,
    latitude: -6.2,
    longitude: 106.8,
    accuracyMeters: 5,
    isMockLocation: false,
    clientCapturedAt: capturedAt ?? DateTime.utc(2026, 11, 20, 3),
    photoPath: photoPath ?? '/tmp/$key.jpg',
    idempotencyKey: key,
    deviceId: deviceId,
  );
}

void main() {
  test('antrean tersimpan persisten dan payload lengkap', () async {
    final storage = MemoryOfflineQueueStorage();
    final first = OfflineAttendanceQueue(storage: storage);
    await first.add(entry('key-1', deviceId: 'device-123'));
    await first.add(entry('key-2', type: 'CHECK_OUT'));

    final reopened = OfflineAttendanceQueue(storage: storage);
    final rows = await reopened.pending();
    expect(rows.length, 2);
    expect(rows.first.latitude, -6.2);
    expect(rows.first.photoPath, '/tmp/key-1.jpg');
    expect(rows.first.clientCapturedAt.isUtc, true);
    expect(rows.first.deviceId, 'device-123');
    expect(rows.last.type, 'CHECK_OUT');
    expect(await reopened.count(), 2);
  });

  test(
    'sinkronisasi menghapus yang sukses dan berhenti pada kegagalan sementara',
    () async {
      final queue = OfflineAttendanceQueue(
        storage: MemoryOfflineQueueStorage(),
      );
      await queue.add(entry('key-1'));
      await queue.add(entry('key-2'));
      final attempted = <String>[];

      final synced = await queue.sync((item) async {
        attempted.add(item.idempotencyKey);
        if (item.idempotencyKey == 'key-2') throw Exception('offline');
      });

      expect(synced, 1);
      expect(attempted, ['key-1', 'key-2']);
      expect((await queue.pending()).single.idempotencyKey, 'key-2');
    },
  );

  test('sukses menghapus item antrean beserta file foto lokal', () async {
    final dir = await Directory.systemTemp.createTemp('absensi-offline-test-');
    addTearDown(() => dir.delete(recursive: true));
    final photo = File('${dir.path}/key-1.jpg');
    await photo.writeAsBytes([1, 2, 3]);
    final queue = OfflineAttendanceQueue(
      storage: MemoryOfflineQueueStorage(),
    );
    await queue.add(entry('key-1', photoPath: photo.path));

    final synced = await queue.sync((_) async {});

    expect(synced, 1);
    expect(await queue.all(), isEmpty);
    expect(await photo.exists(), false);
  });

  test(
    'kegagalan permanen 400/403/409 ditandai FAILED beserta alasan dan tidak looping',
    () async {
      final queue = OfflineAttendanceQueue(
        storage: MemoryOfflineQueueStorage(),
      );
      await queue.add(entry('key-1'));
      await queue.add(entry('key-2', type: 'CHECK_OUT'));
      final attempted = <String>[];

      final synced = await queue.sync(
        (item) async {
          attempted.add(item.idempotencyKey);
          throw Exception('GEOFENCE_VIOLATION');
        },
        isPermanentFailure: (_) => true,
      );

      expect(synced, 0);
      expect(attempted, ['key-1', 'key-2']);
      expect(await queue.pending(), isEmpty);
      final failed = await queue.failed();
      expect(failed.length, 2);
      expect(failed.first.lastError, contains('GEOFENCE_VIOLATION'));
      expect(failed.first.isFailed, true);

      // Auto-sync berikutnya tidak mengulang item yang sudah FAILED.
      final retried = <String>[];
      await queue.sync(
        (item) async => retried.add(item.idempotencyKey),
        isPermanentFailure: (_) => true,
      );
      expect(retried, isEmpty);

      // Tombol manual boleh mencoba ulang item FAILED.
      final manual = await queue.sync(
        (item) async {
          if (item.idempotencyKey == 'key-2') {
            throw Exception('masih ditolak');
          }
        },
        retryFailed: true,
        isPermanentFailure: (_) => true,
      );
      expect(manual, 1);
      expect(await queue.failed(), hasLength(1));
      expect(await queue.count(), 0);
    },
  );

  test('cegah antrean ganda untuk aksi yang sama di hari lokal yang sama', () async {
    final queue = OfflineAttendanceQueue(
      storage: MemoryOfflineQueueStorage(),
    );
    final captured = DateTime.utc(2026, 11, 20, 3);
    expect(
      await queue.hasDuplicateSession(type: 'CHECK_IN', capturedAt: captured),
      false,
    );
    await queue.add(entry('key-1', capturedAt: captured));
    expect(
      await queue.hasDuplicateSession(type: 'CHECK_IN', capturedAt: captured),
      true,
    );
    // Check-out sesi yang sama tetap boleh mengikuti antrean.
    expect(
      await queue.hasDuplicateSession(type: 'CHECK_OUT', capturedAt: captured),
      false,
    );
    // Hari berbeda tidak dianggap ganda.
    expect(
      await queue.hasDuplicateSession(
        type: 'CHECK_IN',
        capturedAt: captured.add(const Duration(days: 1)),
      ),
      false,
    );
  });

  test('idempotency key adalah UUID v4 unik dan aman dipakai retry', () {
    final pattern = RegExp(
      r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
    );
    final keys = List.generate(100, (_) => createIdempotencyKey());
    expect(keys.every(pattern.hasMatch), true);
    expect(keys.toSet().length, 100);
  });

  test('storage rusak ditandai dan tidak ditimpa antrean kosong', () async {
    final storage = MemoryOfflineQueueStorage();
    await storage.write('{bukan json');
    final queue = OfflineAttendanceQueue(storage: storage);
    await expectLater(
      queue.pending(),
      throwsA(isA<OfflineQueueDataException>()),
    );
    expect(await storage.read(), '{bukan json');
  });
}
