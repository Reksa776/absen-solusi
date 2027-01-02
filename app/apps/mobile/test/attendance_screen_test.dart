import 'dart:convert';
import 'dart:typed_data';

import 'package:absensi_mobile/api/api_client.dart';
import 'package:absensi_mobile/models/offline_attendance.dart';
import 'package:absensi_mobile/screens/home_screen.dart';
import 'package:absensi_mobile/services/auth_service.dart';
import 'package:absensi_mobile/services/offline_attendance_queue.dart';
import 'package:absensi_mobile/services/location_service.dart';
import 'package:absensi_mobile/services/token_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';

const officeJson = {
  'id': 'o1',
  'name': 'HQ',
  'latitude': -6.2,
  'longitude': 106.8,
  'radiusMeters': 100,
  'timezone': 'Asia/Jakarta',
  'workStart': '09:00',
  'workEnd': '17:00',
  'isActive': true,
};

Map<String, dynamic> sessionJson() => {
  'token': 'token-abc',
  'user': {
    'id': 'u1',
    'email': 'a@example.com',
    'name': 'Ayu',
    'status': 'ACTIVE',
  },
  'activeTenantId': 't1',
  'workspaces': [
    {'id': 't1', 'name': 'Tenant A', 'slug': 'tenant-a'},
  ],
};

class FakeLocation extends LocationService {
  FakeLocation(this.callback);

  final Future<GpsReading> Function() callback;
  int calls = 0;

  @override
  Future<GpsReading> current() {
    calls++;
    return callback();
  }
}

class AttendanceMock {
  AttendanceMock({
    this.checkInStatus = 201,
    this.checkInCode = '',
    this.attendance = const [],
    this.overviewExtra = const {},
  });

  final int checkInStatus;
  final String checkInCode;
  final List<Map<String, dynamic>> attendance;
  final Map<String, dynamic> overviewExtra;
  final List<http.Request> requests = [];

  late ApiClient client;
  late AuthService auth;

  Future<void> init() async {
    client = ApiClient(
      baseUrl: 'https://absensi.test',
      tokenStore: MemoryTokenStore(),
      client: MockClient((request) async {
        requests.add(request);
        final path = request.url.path;
        if (path == '/api/auth/login') {
          return http.Response(jsonEncode(sessionJson()), 200);
        }
        if (path == '/api/attendance/office') {
          return http.Response(jsonEncode({'office': officeJson}), 200);
        }
        if (path == '/api/attendance/me') {
          return http.Response(
            jsonEncode({'attendance': attendance, ...overviewExtra}),
            200,
          );
        }
        if (path == '/api/attendance/check-in') {
          if (checkInStatus != 201) {
            return http.Response(
              jsonEncode({
                'error': {'code': checkInCode, 'message': 'Absensi ditolak.'},
              }),
              checkInStatus,
            );
          }
          return http.Response(
            jsonEncode({
              'id': 'a1',
              'type': 'CHECK_IN',
              'timestampServer': '2026-11-19T03:00:00.000Z',
              'distanceMeters': 3,
              'accuracyMeters': 5,
              'isSuspicious': false,
              'photoUrl': '/uploads/attendance/a.jpg',
            }),
            201,
          );
        }
        if (path == '/api/attendance/check-out') {
          return http.Response(
            jsonEncode({
              'id': 'a2',
              'type': 'CHECK_OUT',
              'timestampServer': DateTime.now().toUtc().toIso8601String(),
              'distanceMeters': 3,
              'accuracyMeters': 5,
              'isSuspicious': false,
              'photoUrl': '/uploads/attendance/a.jpg',
            }),
            200,
          );
        }
        if (path == '/api/mobile/schedule') {
          return http.Response(
            jsonEncode({
              'office': {
                'id': 'o1',
                'name': 'HQ',
                'timezone': 'Asia/Jakarta',
                'radiusMeters': 100,
                'workStart': '09:00',
                'workEnd': '17:00',
              },
              'workPattern': {
                'id': 'p1',
                'name': 'Pola kantor',
                'timezone': 'Asia/Jakarta',
              },
              'weekly': [],
              'holidays': [],
            }),
            200,
          );
        }
        return http.Response(jsonEncode({'ok': true}), 200);
      }),
    );
    auth = AuthService(api: client);
    await auth.login('a@example.com', 'benar');
  }
}

Widget shell(Widget child) => MaterialApp(home: child);

void main() {
  testWidgets('home fokus pada jam, tombol absen, dan status hari ini', (
    tester,
  ) async {
    final mock = AttendanceMock();
    await mock.init();
    final location = FakeLocation(
      () async => const GpsReading(
        latitude: -6.2,
        longitude: 106.8,
        accuracyMeters: 5,
        isMocked: false,
      ),
    );
    await tester.pumpWidget(
      shell(HomeScreen(auth: mock.auth, locationService: location)),
    );
    await tester.pumpAndSettle();

    expect(find.text('Status hari ini'), findsOneWidget);
    expect(find.text('Presensi Masuk'), findsOneWidget);
    expect(find.byKey(const Key('home-office')), findsNothing);
    // GPS tidak diminta sebelum tombol absen ditekan.
    expect(location.calls, 0);
  });

  testWidgets('sesi terakhir sudah keluar membuka Presensi Masuk lagi', (
    tester,
  ) async {
    final now = DateTime.now().toUtc();
    final mock = AttendanceMock(
      attendance: [
        {
          'id': 'a1',
          'type': 'CHECK_IN',
          'timestampServer': now
              .subtract(const Duration(hours: 2))
              .toIso8601String(),
          'distanceMeters': 3,
          'accuracyMeters': 5,
          'isSuspicious': false,
          'photoUrl': '',
        },
        {
          'id': 'a2',
          'type': 'CHECK_OUT',
          'timestampServer': now
              .subtract(const Duration(hours: 1))
              .toIso8601String(),
          'distanceMeters': 3,
          'accuracyMeters': 5,
          'isSuspicious': false,
          'photoUrl': '',
        },
      ],
    );
    await mock.init();
    await tester.pumpWidget(shell(HomeScreen(auth: mock.auth)));
    await tester.pumpAndSettle();

    expect(find.text('Presensi Masuk'), findsOneWidget);
    expect(find.text('Presensi hari ini selesai'), findsNothing);
    final button = tester.widget<FilledButton>(
      find.byKey(const Key('attendance-submit')),
    );
    expect(button.onPressed, isNotNull);
  });

  testWidgets('urutan memakai clientCapturedAt: check-out terakhir kembali ke Presensi Masuk', (
    tester,
  ) async {
    final now = DateTime.now().toUtc();
    final mock = AttendanceMock(
      attendance: [
        {
          'id': 'a1',
          'type': 'CHECK_IN',
          // Diterima server lebih lambat walau kejadiannya lebih awal.
          'timestampServer': now.subtract(const Duration(minutes: 10)).toIso8601String(),
          'clientCapturedAt': now.subtract(const Duration(hours: 3)).toIso8601String(),
          'distanceMeters': 3,
          'accuracyMeters': 5,
          'isSuspicious': false,
          'photoUrl': '',
        },
        {
          'id': 'a2',
          'type': 'CHECK_OUT',
          'timestampServer': now.subtract(const Duration(minutes: 20)).toIso8601String(),
          'clientCapturedAt': now.subtract(const Duration(hours: 1)).toIso8601String(),
          'distanceMeters': 3,
          'accuracyMeters': 5,
          'isSuspicious': false,
          'photoUrl': '',
        },
      ],
    );
    await mock.init();
    await tester.pumpWidget(shell(HomeScreen(auth: mock.auth)));
    await tester.pumpAndSettle();

    expect(find.text('Presensi Masuk'), findsOneWidget);
    expect(find.text('Presensi Keluar'), findsNothing);
  });

  testWidgets('check-out overnight ber-workDate kemarin tetap kembali ke Presensi Masuk', (
    tester,
  ) async {
    final now = DateTime.now().toUtc();
    final checkInAt = now.subtract(const Duration(hours: 8));
    final checkOutAt = now.subtract(const Duration(hours: 1));
    final yesterday = checkInAt.toIso8601String().substring(0, 10);
    final mock = AttendanceMock(
      attendance: [
        {
          'id': 'a1',
          'type': 'CHECK_IN',
          'workDate': yesterday,
          'timestampServer': checkInAt.toIso8601String(),
          'distanceMeters': 3,
          'accuracyMeters': 5,
          'isSuspicious': false,
          'photoUrl': '',
        },
        {
          'id': 'a2',
          'type': 'CHECK_OUT',
          'workDate': yesterday,
          'timestampServer': checkOutAt.toIso8601String(),
          'distanceMeters': 3,
          'accuracyMeters': 5,
          'isSuspicious': false,
          'photoUrl': '',
        },
      ],
    );
    await mock.init();
    await tester.pumpWidget(shell(HomeScreen(auth: mock.auth)));
    await tester.pumpAndSettle();

    expect(find.text('Presensi Masuk'), findsOneWidget);
    expect(find.text('Presensi Keluar'), findsNothing);
  });

  testWidgets('antrean offline check-in lalu check-out kembali ke Presensi Masuk', (
    tester,
  ) async {
    final storage = MemoryOfflineQueueStorage();
    final queue = OfflineAttendanceQueue(storage: storage);
    final now = DateTime.now().toUtc();
    await queue.add(
      OfflineAttendanceEntry(
        type: 'CHECK_IN',
        latitude: -6.2,
        longitude: 106.8,
        accuracyMeters: 5,
        isMockLocation: false,
        clientCapturedAt: now.subtract(const Duration(hours: 2)),
        photoPath: '',
        idempotencyKey: 'offline-in-0001',
      ),
    );
    await queue.add(
      OfflineAttendanceEntry(
        type: 'CHECK_OUT',
        latitude: -6.2,
        longitude: 106.8,
        accuracyMeters: 5,
        isMockLocation: false,
        clientCapturedAt: now.subtract(const Duration(hours: 1)),
        photoPath: '',
        idempotencyKey: 'offline-out-0001',
      ),
    );
    // Gagal server sementara agar antrean tetap tersimpan saat tes.
    final mock = AttendanceMock(checkInStatus: 500, checkInCode: 'SERVER_ERROR');
    await mock.init();
    await tester.pumpWidget(
      shell(HomeScreen(auth: mock.auth, offlineQueue: queue)),
    );
    await tester.pumpAndSettle();

    expect(find.text('Presensi Masuk'), findsOneWidget);
    expect(find.text('Presensi Keluar'), findsNothing);
  });

  testWidgets('sesi terakhir masih masuk menampilkan Presensi Keluar', (
    tester,
  ) async {
    final mock = AttendanceMock(
      attendance: [
        {
          'id': 'a1',
          'type': 'CHECK_IN',
          'timestampServer': DateTime.now()
              .toUtc()
              .subtract(const Duration(hours: 1))
              .toIso8601String(),
          'distanceMeters': 3,
          'accuracyMeters': 5,
          'isSuspicious': false,
          'photoUrl': '',
        },
      ],
    );
    await mock.init();
    await tester.pumpWidget(shell(HomeScreen(auth: mock.auth)));
    await tester.pumpAndSettle();

    expect(find.text('Presensi Keluar'), findsOneWidget);
    expect(find.text('Presensi Masuk'), findsNothing);
  });

  testWidgets('check-in overnight kemarin tetap menampilkan Presensi Keluar', (
    tester,
  ) async {
    final now = DateTime.now().toUtc();
    final checkInAt = now.subtract(const Duration(hours: 8));
    final mock = AttendanceMock(
      attendance: [
        {
          'id': 'a1',
          'type': 'CHECK_IN',
          'workDate': checkInAt.toIso8601String().substring(0, 10),
          'timestampServer': checkInAt.toIso8601String(),
          'distanceMeters': 3,
          'accuracyMeters': 5,
          'isSuspicious': false,
          'photoUrl': '',
        },
      ],
    );
    await mock.init();
    await tester.pumpWidget(shell(HomeScreen(auth: mock.auth)));
    await tester.pumpAndSettle();

    expect(find.text('Presensi Keluar'), findsOneWidget);
    expect(find.text('Presensi Masuk'), findsNothing);
  });

  testWidgets('lupa check-out kemarin kurang dari 24 jam tetap mengarahkan Presensi Keluar', (
    tester,
  ) async {
    final now = DateTime.now().toUtc();
    final checkInAt = now.subtract(const Duration(hours: 20));
    final mock = AttendanceMock(
      attendance: [
        {
          'id': 'a1',
          'type': 'CHECK_IN',
          'workDate': checkInAt.toIso8601String().substring(0, 10),
          'timestampServer': checkInAt.toIso8601String(),
          'distanceMeters': 3,
          'accuracyMeters': 5,
          'isSuspicious': false,
          'photoUrl': '',
        },
      ],
    );
    await mock.init();
    await tester.pumpWidget(shell(HomeScreen(auth: mock.auth)));
    await tester.pumpAndSettle();

    expect(find.text('Presensi Keluar'), findsOneWidget);
    expect(find.text('Presensi Masuk'), findsNothing);
  });

  testWidgets('lupa check-out kemarin 24 sampai 48 jam tetap mengarahkan Presensi Keluar', (
    tester,
  ) async {
    final now = DateTime.now().toUtc();
    final checkInAt = now.subtract(const Duration(hours: 36));
    final mock = AttendanceMock(
      attendance: [
        {
          'id': 'a1',
          'type': 'CHECK_IN',
          'workDate': checkInAt.toIso8601String().substring(0, 10),
          'timestampServer': checkInAt.toIso8601String(),
          'distanceMeters': 3,
          'accuracyMeters': 5,
          'isSuspicious': false,
          'photoUrl': '',
        },
      ],
    );
    await mock.init();
    await tester.pumpWidget(shell(HomeScreen(auth: mock.auth)));
    await tester.pumpAndSettle();

    expect(find.text('Presensi Keluar'), findsOneWidget);
    expect(find.text('Presensi Masuk'), findsNothing);
    expect(find.byKey(const Key('attendance-prev-session')), findsOneWidget);
  });

  testWidgets('field openSession dari server memprioritaskan Presensi Keluar', (
    tester,
  ) async {
    final checkInAt = DateTime.now()
        .toUtc()
        .subtract(const Duration(hours: 30));
    final openSession = {
      'id': 'a1',
      'type': 'CHECK_IN',
      'workDate': checkInAt.toIso8601String().substring(0, 10),
      'timestampServer': checkInAt.toIso8601String(),
      'distanceMeters': 3,
      'accuracyMeters': 5,
      'isSuspicious': false,
      'photoUrl': '',
    };
    final mock = AttendanceMock(
      overviewExtra: {
        'openSession': openSession,
        'lastAttendance': openSession,
        'requiresCheckout': true,
      },
    );
    await mock.init();
    await tester.pumpWidget(shell(HomeScreen(auth: mock.auth)));
    await tester.pumpAndSettle();

    expect(find.text('Presensi Keluar'), findsOneWidget);
    expect(find.text('Presensi Masuk'), findsNothing);
    expect(find.byKey(const Key('attendance-prev-session')), findsOneWidget);
  });

  testWidgets('GPS akurasi buruk memblokir pengiriman dan kamera', (
    tester,
  ) async {
    final mock = AttendanceMock();
    await mock.init();
    final location = FakeLocation(
      () async => const GpsReading(
        latitude: -6.2,
        longitude: 106.8,
        accuracyMeters: 150,
        isMocked: false,
      ),
    );
    await tester.pumpWidget(
      shell(
        HomeScreen(
          auth: mock.auth,
          locationService: location,
          photoTaker: (_) async => Uint8List.fromList([1]),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('attendance-submit')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('home-mode-save')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('accuracy-warning')), findsOneWidget);
    expect(
      mock.requests.any(
        (request) => request.url.path == '/api/attendance/check-in',
      ),
      isFalse,
    );
  });

  testWidgets('GPS permission ditolak menampilkan pesan', (tester) async {
    final mock = AttendanceMock();
    await mock.init();
    final location = FakeLocation(
      () async =>
          throw const LocationUnavailableException('Izin lokasi ditolak.'),
    );
    await tester.pumpWidget(
      shell(HomeScreen(auth: mock.auth, locationService: location)),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('attendance-submit')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('home-mode-save')));
    await tester.pumpAndSettle();
    expect(find.text('Izin lokasi ditolak.'), findsOneWidget);
    expect(
      mock.requests.any(
        (request) => request.url.path == '/api/attendance/check-in',
      ),
      isFalse,
    );
  });

  testWidgets('mock location memblokir absensi', (tester) async {
    final mock = AttendanceMock();
    await mock.init();
    final location = FakeLocation(
      () async => const GpsReading(
        latitude: -6.2,
        longitude: 106.8,
        accuracyMeters: 5,
        isMocked: true,
      ),
    );
    await tester.pumpWidget(
      shell(
        HomeScreen(
          auth: mock.auth,
          locationService: location,
          photoTaker: (_) async => Uint8List.fromList([1]),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('attendance-submit')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('home-mode-save')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('mock-warning')), findsOneWidget);
    expect(
      mock.requests.any(
        (request) => request.url.path == '/api/attendance/check-in',
      ),
      isFalse,
    );
  });

  testWidgets('check-in mengambil lokasi lalu mengirim foto', (tester) async {
    final mock = AttendanceMock();
    await mock.init();
    final location = FakeLocation(
      () async => const GpsReading(
        latitude: -6.2,
        longitude: 106.8,
        accuracyMeters: 5,
        isMocked: false,
      ),
    );
    await tester.pumpWidget(
      shell(
        HomeScreen(
          auth: mock.auth,
          locationService: location,
          photoTaker: (_) async => Uint8List.fromList([1, 2, 3]),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('attendance-submit')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('home-mode-save')));
    await tester.pumpAndSettle();

    expect(location.calls, 1);
    expect(
      mock.requests.any(
        (request) => request.url.path == '/api/attendance/check-in',
      ),
      isTrue,
    );
    expect(find.text('Check-in berhasil dicatat.'), findsOneWidget);
  });

  testWidgets('menolak kirim saat foto dibatalkan', (tester) async {
    final mock = AttendanceMock();
    await mock.init();
    final location = FakeLocation(
      () async => const GpsReading(
        latitude: -6.2,
        longitude: 106.8,
        accuracyMeters: 5,
        isMocked: false,
      ),
    );
    await tester.pumpWidget(
      shell(
        HomeScreen(
          auth: mock.auth,
          locationService: location,
          photoTaker: (_) async => null,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('attendance-submit')));
    await tester.pumpAndSettle();
    expect(
      mock.requests.any(
        (request) => request.url.path == '/api/attendance/check-in',
      ),
      isFalse,
    );
  });

  testWidgets('error GEOFENCE dari server ditampilkan jelas', (tester) async {
    final mock = AttendanceMock(
      checkInStatus: 403,
      checkInCode: 'GEOFENCE_VIOLATION',
    );
    await mock.init();
    final location = FakeLocation(
      () async => const GpsReading(
        latitude: -6.2,
        longitude: 106.8,
        accuracyMeters: 5,
        isMocked: false,
      ),
    );
    await tester.pumpWidget(
      shell(
        HomeScreen(
          auth: mock.auth,
          locationService: location,
          photoTaker: (_) async => Uint8List.fromList([1]),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('attendance-submit')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('home-mode-save')));
    await tester.pumpAndSettle();
    expect(find.text('Anda berada di luar radius kantor.'), findsWidgets);
  });
}
