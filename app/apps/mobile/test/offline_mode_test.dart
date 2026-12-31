import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:absensi_mobile/api/api_client.dart';
import 'package:absensi_mobile/app.dart';
import 'package:absensi_mobile/models/session.dart';
import 'package:absensi_mobile/screens/home_screen.dart';
import 'package:absensi_mobile/screens/login_screen.dart';
import 'package:absensi_mobile/services/auth_service.dart';
import 'package:absensi_mobile/services/location_service.dart';
import 'package:absensi_mobile/services/offline_attendance_queue.dart';
import 'package:absensi_mobile/services/session_store.dart';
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

Map<String, dynamic> profileJson({int workspaces = 1}) => {
  'user': {
    'id': 'u1',
    'email': 'a@example.com',
    'name': 'Ayu',
    'status': 'ACTIVE',
  },
  'activeTenantId': 't1',
  'workspaces': [
    {
      'id': 't1',
      'name': 'Tenant A',
      'slug': 'tenant-a',
      'roleKeys': ['EMPLOYEE'],
    },
    if (workspaces > 1)
      {'id': 't2', 'name': 'Tenant B', 'slug': 'tenant-b'},
  ],
};

class FakeLocation extends LocationService {
  FakeLocation(this.callback);

  final Future<GpsReading> Function() callback;

  @override
  Future<GpsReading> current() => callback();
}

Future<AuthService> onlineAuth({
  required TokenStore tokenStore,
  required SessionStore sessionStore,
  int workspaces = 1,
}) async {
  final auth = AuthService(
    api: ApiClient(
      baseUrl: 'https://absensi.test',
      tokenStore: tokenStore,
      client: MockClient((request) async {
        if (request.url.path == '/api/auth/login') {
          return http.Response(
            jsonEncode({...profileJson(workspaces: workspaces), 'token': 'token-abc'}),
            200,
          );
        }
        if (request.url.path == '/api/auth/me') {
          return http.Response(jsonEncode(profileJson(workspaces: workspaces)), 200);
        }
        return http.Response(jsonEncode({'ok': true}), 200);
      }),
    ),
    sessionStore: sessionStore,
  );
  await auth.login('a@example.com', 'rahasia');
  return auth;
}

/// Pump terbatas agar animasi indikator tidak membuat pumpAndSettle menunggu.
Future<void> settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 450));
}

/// Beri giliran event loop asli untuk operasi file, lalu pump microtask UI.
Future<void> flushIo(WidgetTester tester, {int cycles = 8}) async {
  for (var index = 0; index < cycles; index += 1) {
    await tester.pump(const Duration(milliseconds: 50));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 30)),
    );
  }
  await settle(tester);
}

ApiClient offlineApi(TokenStore tokenStore) {
  return ApiClient(
    baseUrl: 'https://absensi.test',
    tokenStore: tokenStore,
    client: MockClient((_) async => throw const SocketException('offline')),
  );
}

void main() {
  test('sesi aktif dipertahankan saat server tidak dapat dijangkau', () async {
    final tokenStore = MemoryTokenStore();
    final sessionStore = SessionStore(storage: MemorySessionKeyValueStore());
    await onlineAuth(tokenStore: tokenStore, sessionStore: sessionStore);
    expect(await tokenStore.read(), 'token-abc');

    final auth = AuthService(
      api: offlineApi(tokenStore),
      sessionStore: sessionStore,
    );
    final restored = await auth.restore();

    expect(restored, isTrue);
    expect(auth.isAuthenticated, isTrue);
    expect(auth.isOfflineSession, isTrue);
    expect(auth.user?.name, 'Ayu');
    expect(auth.activeWorkspace?.name, 'Tenant A');
    expect(auth.activeWorkspace?.roleKeys, ['EMPLOYEE']);
    // Token tidak dihapus hanya karena gagal terhubung.
    expect(await tokenStore.read(), 'token-abc');
  });

  test('refreshSession gagal jaringan tidak logout dan pulih saat online', () async {
    final tokenStore = MemoryTokenStore();
    final sessionStore = SessionStore(storage: MemorySessionKeyValueStore());
    var online = true;
    await onlineAuth(tokenStore: tokenStore, sessionStore: sessionStore);

    final auth = AuthService(
      api: ApiClient(
        baseUrl: 'https://absensi.test',
        tokenStore: tokenStore,
        client: MockClient((request) async {
          if (!online) throw const SocketException('offline');
          if (request.url.path == '/api/auth/me') {
            return http.Response(jsonEncode(profileJson()), 200);
          }
          return http.Response(jsonEncode({'ok': true}), 200);
        }),
      ),
      sessionStore: sessionStore,
    );
    expect(await auth.restore(), isTrue);

    online = false;
    await auth.refreshSession();
    expect(auth.isAuthenticated, isTrue);
    expect(auth.isOfflineSession, isTrue);
    expect(await tokenStore.read(), 'token-abc');

    online = true;
    await auth.refreshSession();
    expect(auth.isAuthenticated, isTrue);
    expect(auth.isOfflineSession, isFalse);
  });

  test('401 saat verifikasi sesi memicu refresh token sekali sebelum logout', () async {
    final tokenStore = MemoryTokenStore();
    await tokenStore.write('token-lama');
    final sessionStore = SessionStore(storage: MemorySessionKeyValueStore());
    var refreshCalls = 0;
    var meCalls = 0;
    final auth = AuthService(
      api: ApiClient(
        baseUrl: 'https://absensi.test',
        tokenStore: tokenStore,
        client: MockClient((request) async {
          if (request.url.path == '/api/auth/refresh') {
            refreshCalls += 1;
            return http.Response(
              jsonEncode({'ok': true, 'token': 'token-baru'}),
              200,
            );
          }
          if (request.url.path == '/api/auth/me') {
            meCalls += 1;
            if (request.headers['authorization'] != 'Bearer token-baru') {
              return http.Response(
                jsonEncode({
                  'error': {'code': 'UNAUTHENTICATED', 'message': 'Sesi tidak valid'},
                }),
                401,
              );
            }
            return http.Response(jsonEncode(profileJson()), 200);
          }
          return http.Response(jsonEncode({'ok': true}), 200);
        }),
      ),
      sessionStore: sessionStore,
    );

    expect(await auth.restore(), isTrue);
    expect(refreshCalls, 1);
    expect(meCalls, 2);
    expect(await tokenStore.read(), 'token-baru');
    expect(auth.isAuthenticated, isTrue);
  });

  test('401 dan refresh gagal mencabut sesi lokal', () async {
    final tokenStore = MemoryTokenStore();
    await tokenStore.write('token-lama');
    final sessionStore = SessionStore(storage: MemorySessionKeyValueStore());
    var refreshCalls = 0;
    final auth = AuthService(
      api: ApiClient(
        baseUrl: 'https://absensi.test',
        tokenStore: tokenStore,
        client: MockClient((request) async {
          if (request.url.path == '/api/auth/refresh') {
            refreshCalls += 1;
            return http.Response(
              jsonEncode({
                'error': {'code': 'UNAUTHENTICATED', 'message': 'Sesi dicabut'},
              }),
              401,
            );
          }
          if (request.url.path == '/api/auth/me') {
            return http.Response(
              jsonEncode({
                'error': {'code': 'UNAUTHENTICATED', 'message': 'Sesi tidak valid'},
              }),
              401,
            );
          }
          return http.Response('{}', 404);
        }),
      ),
      sessionStore: sessionStore,
    );

    expect(await auth.restore(), isFalse);
    expect(refreshCalls, 1);
    expect(auth.isAuthenticated, isFalse);
    expect(await tokenStore.read(), isNull);
  });

  testWidgets('tidak terpental ke login saat offline dengan sesi aktif', (
    tester,
  ) async {
    final tokenStore = MemoryTokenStore();
    final sessionStore = SessionStore(storage: MemorySessionKeyValueStore());
    await onlineAuth(tokenStore: tokenStore, sessionStore: sessionStore);

    final auth = AuthService(
      api: offlineApi(tokenStore),
      sessionStore: sessionStore,
    );
    await tester.pumpWidget(AbsensiApp(auth: auth, checkForUpdates: false));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 450));

    expect(auth.isAuthenticated, isTrue);
    expect(auth.isOfflineSession, isTrue);
    expect(find.byKey(const Key('login-email')), findsNothing);
    expect(find.byKey(const Key('main-nav')), findsOneWidget);
    expect(find.byKey(const Key('offline-session-badge')), findsOneWidget);

    // Dispose agar timer periodik layar utama berhenti.
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  test('login offline hanya untuk akun tersimpan dengan password cocok', () async {
    final tokenStore = MemoryTokenStore();
    final sessionStore = SessionStore(storage: MemorySessionKeyValueStore());
    await onlineAuth(tokenStore: tokenStore, sessionStore: sessionStore);

    final auth = AuthService(
      api: offlineApi(tokenStore),
      sessionStore: sessionStore,
    );
    expect(await auth.login('a@example.com', 'salah'), isFalse);
    expect(auth.isAuthenticated, isFalse);
    expect(auth.error, 'Email atau password salah.');

    expect(await auth.login('baru@example.com', 'rahasia'), isFalse);
    expect(
      auth.error,
      'Login pertama kali membutuhkan koneksi ke server.',
    );

    expect(await auth.login('a@example.com', 'rahasia'), isTrue);
    expect(auth.isAuthenticated, isTrue);
    expect(auth.isOfflineSession, isTrue);
    expect(auth.user?.name, 'Ayu');
  });

  testWidgets('login screen mengizinkan masuk offline dengan akun tersimpan', (
    tester,
  ) async {
    final tokenStore = MemoryTokenStore();
    final sessionStore = SessionStore(storage: MemorySessionKeyValueStore());
    await onlineAuth(tokenStore: tokenStore, sessionStore: sessionStore);
    final auth = AuthService(
      api: offlineApi(tokenStore),
      sessionStore: sessionStore,
    );
    var loggedIn = false;

    await tester.pumpWidget(
      MaterialApp(
        home: LoginScreen(auth: auth, onLoggedIn: () => loggedIn = true),
      ),
    );
    await tester.enterText(
      find.byKey(const Key('login-email')),
      'a@example.com',
    );
    await tester.enterText(
      find.byKey(const Key('login-password')),
      'rahasia',
    );
    await tester.tap(find.byKey(const Key('login-submit')));
    await tester.pumpAndSettle();

    expect(loggedIn, isTrue);
    expect(auth.isAuthenticated, isTrue);
    expect(auth.isOfflineSession, isTrue);
  });

  test('kredensial offline tidak menyimpan plain password dan sesi bisa dibaca ulang', () async {
    final storage = MemorySessionKeyValueStore();
    final store = SessionStore(storage: storage);
    final profile = AuthResult.fromJson({
      ...profileJson(workspaces: 2),
      'token': 'token-abc',
    });
    await store.saveAccount(profile: profile, password: 'rahasia-sekali');

    final raw = await storage.read('absensi.session.accounts.v1');
    expect(raw, isNotNull);
    expect(raw, isNot(contains('rahasia-sekali')));

    final active = await store.readActive();
    expect(active?.user.email, 'a@example.com');
    expect(active?.workspaces.length, 2);
    expect(
      await store.verifyCredential(
        email: 'A@Example.com',
        password: 'rahasia-sekali',
      ),
      isTrue,
    );
    expect(
      await store.verifyCredential(email: 'a@example.com', password: 'salah'),
      isFalse,
    );

    await store.clearActive();
    expect(await store.readActive(), isNull);
  });

  testWidgets('absensi offline tersimpan lalu tersinkron otomatis saat online', (
    tester,
  ) async {
    final tokenStore = MemoryTokenStore();
    final sessionStore = SessionStore(storage: MemorySessionKeyValueStore());
    var online = true;
    final checkInRequests = <http.Request>[];
    var checkInAccepted = 0;

    final api = ApiClient(
      baseUrl: 'https://absensi.test',
      tokenStore: tokenStore,
      client: MockClient((request) async {
        if (!online) throw const SocketException('offline');
        final path = request.url.path;
        if (path == '/api/auth/login') {
          return http.Response(
            jsonEncode({...profileJson(), 'token': 'token-abc'}),
            200,
          );
        }
        if (path == '/api/attendance/office') {
          return http.Response(jsonEncode({'office': officeJson}), 200);
        }
        if (path == '/api/attendance/me') {
          return http.Response(jsonEncode({'attendance': []}), 200);
        }
        if (path == '/api/wfh/me') {
          return http.Response(jsonEncode({'wfh': []}), 200);
        }
        if (path == '/api/broadcasts/me') {
          return http.Response(jsonEncode({'broadcasts': []}), 200);
        }
        if (path == '/api/warning-letters/me') {
          return http.Response(jsonEncode({'letters': []}), 200);
        }
        if (path == '/api/mobile/work-plans/today') {
          return http.Response(jsonEncode({'workPlan': null}), 200);
        }
        if (path == '/api/attendance/check-in') {
          checkInRequests.add(request);
          checkInAccepted += 1;
          return http.Response(
            jsonEncode({
              'id': 'a1',
              'type': 'CHECK_IN',
              'timestampServer': DateTime.now().toUtc().toIso8601String(),
              'distanceMeters': 3,
              'accuracyMeters': 5,
              'isSuspicious': false,
              'photoUrl': '/uploads/attendance/a.jpg',
            }),
            201,
          );
        }
        return http.Response(jsonEncode({'ok': true}), 200);
      }),
    );
    final auth = AuthService(api: api, sessionStore: sessionStore);
    await auth.login('a@example.com', 'rahasia');

    final queueStorage = MemoryOfflineQueueStorage();
    final queue = OfflineAttendanceQueue(storage: queueStorage);
    final dir = Directory.systemTemp.createTempSync('absensi-offline-ui-');
    addTearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });

    online = false;
    await tester.pumpWidget(
      MaterialApp(
        home: HomeScreen(
          auth: auth,
          offlineQueue: queue,
          offlineDirectory: () async => dir,
          locationService: FakeLocation(
            () async => const GpsReading(
              latitude: -6.2,
              longitude: 106.8,
              accuracyMeters: 5,
              isMocked: false,
            ),
          ),
          photoTaker: (_) async => Uint8List.fromList([1, 2, 3]),
        ),
      ),
    );
    await settle(tester);

    await tester.tap(find.byKey(const Key('attendance-submit')));
    await flushIo(tester);

    expect(find.byKey(const Key('offline-queue-banner')), findsOneWidget);
    final pending = await queue.pending();
    expect(pending.length, 1);
    expect(pending.single.type, 'CHECK_IN');
    expect(pending.single.workMode, 'OFFICE');
    expect(pending.single.idempotencyKey, isNotEmpty);
    final photo = File(pending.single.photoPath);
    expect(photo.existsSync(), isTrue);
    expect(pending.single.photoPath.startsWith(dir.path), isTrue);
    expect(checkInAccepted, 0);

    // Server kembali terhubung: timer berkala memicu sinkronisasi FIFO.
    online = true;
    await tester.pump(const Duration(seconds: 16));
    await flushIo(tester, cycles: 10);

    expect(checkInAccepted, 1);
    expect(
      checkInRequests.single.headers['idempotency-key'],
      pending.single.idempotencyKey,
    );
    expect(await queue.count(), 0);
    expect(photo.existsSync(), isFalse);
    expect(find.byKey(const Key('offline-queue-banner')), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });
}
