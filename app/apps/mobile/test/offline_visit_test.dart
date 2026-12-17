import 'dart:convert';
import 'dart:io';

import 'package:absensi_mobile/api/api_client.dart';
import 'package:absensi_mobile/app.dart';
import 'package:absensi_mobile/core/app_config.dart';
import 'package:absensi_mobile/models/offline_client_visit.dart';
import 'package:absensi_mobile/screens/login_screen.dart';
import 'package:absensi_mobile/services/auth_service.dart';
import 'package:absensi_mobile/services/location_service.dart';
import 'package:absensi_mobile/services/offline_visit_queue.dart';
import 'package:absensi_mobile/services/session_store.dart';
import 'package:absensi_mobile/services/token_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';

Map<String, dynamic> profileJson() => {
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
  ],
};

Map<String, dynamic> visitLogJson({
  required String id,
  String clientName = 'PT Uji',
  String address = 'Jl. Uji 1',
}) => {
  'id': id,
  'scheduleId': null,
  'clientId': null,
  'clientName': clientName,
  'memberName': 'Ayu',
  'type': 'AD_HOC',
  'timestampServer': DateTime.now().toUtc().toIso8601String(),
  'latitude': -6.74381,
  'longitude': 108.551559,
  'address': address,
  'accuracyMeters': 6,
  'distanceMeters': null,
  'isInsideRadius': null,
  'photoUrl': null,
  'notes': 'Bertemu PIC',
  'durationMinutes': null,
  'validationStatus': 'VALID',
  'reviewedAt': null,
};

class FakeVisitLocation extends LocationService {
  @override
  Future<GpsReading> current() async => const GpsReading(
    latitude: -6.74381,
    longitude: 108.551559,
    accuracyMeters: 6,
    isMocked: false,
  );
}

String multipartBody(http.Request request) =>
    utf8.decode(request.bodyBytes, allowMalformed: true);

Future<void> waitForEmpty(OfflineClientVisitQueue queue) async {
  for (var index = 0; index < 100; index += 1) {
    if (await queue.count() == 0 && await queue.failedCount() == 0) {
      await Future<void>.delayed(const Duration(milliseconds: 30));
      return;
    }
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

Future<void> flushIo(WidgetTester tester, {int cycles = 8}) async {
  for (var index = 0; index < cycles; index += 1) {
    await tester.pump(const Duration(milliseconds: 50));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 30)),
    );
  }
  await tester.pump(const Duration(milliseconds: 300));
}

OfflineClientVisitEntry visitEntry({
  required String photoPath,
  String key = 'visit-key-12345',
}) => OfflineClientVisitEntry(
  idempotencyKey: key,
  kind: 'AD_HOC',
  clientName: 'PT Uji',
  clientAddress: 'Jl. Uji 1',
  notes: 'Bertemu PIC',
  latitude: -6.74381,
  longitude: 108.551559,
  accuracyMeters: 6,
  photoPath: photoPath,
  photoName: 'kunjungan.jpg',
  clientCapturedAt: DateTime.now().toUtc(),
);

void main() {
  testWidgets(
    'input kunjungan offline dari halaman Login tersimpan di antrean lokal',
    (tester) async {
      final queue = OfflineClientVisitQueue(
        storage: MemoryOfflineVisitQueueStorage(),
      );
      final auth = AuthService(
        api: ApiClient(
          baseUrl: 'https://absensi.test',
          tokenStore: MemoryTokenStore(),
          client: MockClient((_) async => throw const SocketException('offline')),
        ),
        sessionStore: SessionStore(storage: MemorySessionKeyValueStore()),
        visitQueue: queue,
      );
      final dir = Directory.systemTemp.createTempSync('absensi-offline-visit-');
      addTearDown(() {
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });

      await tester.pumpWidget(
        MaterialApp(
          home: LoginScreen(
            auth: auth,
            onLoggedIn: () {},
            visitLocationService: FakeVisitLocation(),
            visitOfflineDirectory: () async => dir,
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      await tester.ensureVisible(find.byKey(const Key('login-offline-visit')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('login-offline-visit')));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const Key('visit-client-name')),
        'PT Uji',
      );
      await tester.enterText(
        find.byKey(const Key('visit-client-address')),
        'Jl. Uji 1',
      );
      await tester.enterText(
        find.byKey(const Key('visit-notes')),
        'Bertemu PIC untuk survei lokasi.',
      );
      await tester.pump();

      await tester.ensureVisible(find.byKey(const Key('visit-save')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('visit-save')));
      await tester.pumpAndSettle();

      final pending = await queue.pending();
      expect(pending.length, 1);
      final entry = pending.single;
      expect(entry.clientName, 'PT Uji');
      expect(entry.clientAddress, 'Jl. Uji 1');
      expect(entry.latitude, -6.74381);
      expect(entry.longitude, 108.551559);
      expect(entry.idempotencyKey, isNotEmpty);
      expect(entry.isAdHoc, isTrue);

      expect(find.byKey(const Key('login-visit-queue-status')), findsOneWidget);
      expect(find.textContaining('1 kunjungan tertunda'), findsOneWidget);
    },
  );

  test('failover Publik ke Lokal dan sinkronisasi otomatis setelah login', () async {
    final publicVisit = <http.Request>[];
    final localVisit = <http.Request>[];
    final stored = <String, String>{};
    var created = 0;

    Map<String, dynamic> handleVisit(http.Request request) {
      final key = request.headers['idempotency-key'] ?? '';
      final existing = stored[key];
      if (existing != null) {
        return visitLogJson(id: existing);
      }
      created += 1;
      final id = 'visit-$created';
      stored[key] = id;
      return visitLogJson(id: id);
    }

    final api = ApiClient(
      endpointConfig: const ApiEndpointConfig(
        publicUrl: 'https://public.test',
        localUrl: 'http://local.test',
        probeTimeout: Duration(seconds: 1),
        requestTimeout: Duration(seconds: 1),
        uploadTimeout: Duration(seconds: 1),
      ),
      tokenStore: MemoryTokenStore(),
      client: MockClient((request) async {
        final host = request.url.host;
        final path = request.url.path;
        if (path == '/api/health') {
          return http.Response(jsonEncode({'ok': true}), 200);
        }
        if (path == '/api/auth/login') {
          return http.Response(
            jsonEncode({...profileJson(), 'token': 'token-abc'}),
            200,
          );
        }
        if (path == '/api/mobile/client-visits' &&
            request.method == 'POST') {
          if (host == 'public.test') {
            publicVisit.add(request);
            return http.Response(
              jsonEncode({
                'error': {'code': 'UNAVAILABLE', 'message': 'down'},
              }),
              503,
            );
          }
          localVisit.add(request);
          return http.Response(jsonEncode(handleVisit(request)), 201);
        }
        return http.Response(jsonEncode({'ok': true}), 200);
      }),
    );
    final queue = OfflineClientVisitQueue(
      storage: MemoryOfflineVisitQueueStorage(),
    );
    final auth = AuthService(
      api: api,
      sessionStore: SessionStore(storage: MemorySessionKeyValueStore()),
      visitQueue: queue,
    );

    final dir = Directory.systemTemp.createTempSync('absensi-visit-photo-');
    addTearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final photo = File('${dir.path}/visit-key-12345.jpg')
      ..writeAsBytesSync([1, 2, 3, 4]);
    await queue.add(visitEntry(photoPath: photo.path));

    expect(await auth.login('a@example.com', 'rahasia'), isTrue);
    await waitForEmpty(queue);

    expect(publicVisit.length, 1);
    expect(localVisit.length, 1);
    expect(localVisit.single.headers['idempotency-key'], 'visit-key-12345');
    final body = multipartBody(localVisit.single);
    expect(body, contains('name="address"'));
    expect(body, contains('Jl. Uji 1'));
    expect(body, contains('-6.74381'));
    expect(body, contains('108.551559'));
    expect(body, contains('name="client_captured_at"'));
    expect(created, 1);
    expect(await queue.count(), 0);
    expect(photo.existsSync(), isFalse);
    expect(api.connection?.activeBaseUrl, 'http://local.test');
  });

  test('retry dengan Idempotency-Key sama tidak membuat kunjungan ganda', () async {
    final requests = <http.Request>[];
    final stored = <String, String>{};
    var created = 0;
    final tokenStore = MemoryTokenStore();
    await tokenStore.write('token-abc');
    final api = ApiClient(
      baseUrl: 'https://absensi.test',
      tokenStore: tokenStore,
      client: MockClient((request) async {
        if (request.url.path == '/api/mobile/client-visits' &&
            request.method == 'POST') {
          requests.add(request);
          final key = request.headers['idempotency-key'] ?? '';
          final replay = stored[key];
          if (replay != null) {
            return http.Response(jsonEncode(visitLogJson(id: replay)), 201);
          }
          created += 1;
          final id = 'visit-$created';
          stored[key] = id;
          return http.Response(jsonEncode(visitLogJson(id: id)), 201);
        }
        return http.Response(jsonEncode({'ok': true}), 200);
      }),
    );
    final dir = Directory.systemTemp.createTempSync('absensi-visit-retry-');
    addTearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final photo = File('${dir.path}/visit-key-12345.jpg')
      ..writeAsBytesSync([1, 2, 3, 4]);
    final entry = visitEntry(photoPath: photo.path);

    final queue = OfflineClientVisitQueue(
      storage: MemoryOfflineVisitQueueStorage(),
    );
    await queue.add(entry);
    await queue.add(entry);
    expect(await queue.count(), 1);

    final first = await api.syncOfflineClientVisit(entry);
    final second = await api.syncOfflineClientVisit(entry);

    expect(first.id, 'visit-1');
    expect(second.id, 'visit-1');
    expect(created, 1);
    expect(requests.length, 2);
    expect(
      requests.every(
        (row) => row.headers['idempotency-key'] == 'visit-key-12345',
      ),
      isTrue,
    );
  });

  testWidgets('antrean kunjungan tersinkron otomatis saat koneksi pulih', (
    tester,
  ) async {
    var online = true;
    final visitRequests = <http.Request>[];
    final api = ApiClient(
      endpointConfig: const ApiEndpointConfig(
        publicUrl: 'https://public.test',
        localUrl: 'http://local.test',
        probeTimeout: Duration(milliseconds: 20),
        requestTimeout: Duration(milliseconds: 20),
        uploadTimeout: Duration(milliseconds: 20),
      ),
      tokenStore: MemoryTokenStore(),
      client: MockClient((request) async {
        if (!online) throw const SocketException('offline');
        final path = request.url.path;
        if (path == '/api/health') {
          return http.Response(jsonEncode({'ok': true}), 200);
        }
        if (path == '/api/auth/login') {
          return http.Response(
            jsonEncode({...profileJson(), 'token': 'token-abc'}),
            200,
          );
        }
        if (path == '/api/auth/me') {
          return http.Response(jsonEncode(profileJson()), 200);
        }
        if (path == '/api/mobile/client-visits' &&
            request.method == 'POST') {
          visitRequests.add(request);
          return http.Response(jsonEncode(visitLogJson(id: 'visit-1')), 201);
        }
        if (path == '/api/attendance/office') {
          return http.Response(jsonEncode({'office': null}), 200);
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
        if (path == '/api/notifications/me') {
          return http.Response(
            jsonEncode({'notifications': [], 'unreadCount': 0}),
            200,
          );
        }
        return http.Response(jsonEncode({'ok': true}), 200);
      }),
    );
    final queue = OfflineClientVisitQueue(
      storage: MemoryOfflineVisitQueueStorage(),
    );
    final auth = AuthService(
      api: api,
      sessionStore: SessionStore(storage: MemorySessionKeyValueStore()),
      visitQueue: queue,
    );
    await tester.runAsync(() async {
      await auth.login('a@example.com', 'rahasia');
      online = false;
      await api.connection!.refresh();
    });

    final dir = Directory.systemTemp.createTempSync('absensi-visit-auto-');
    addTearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final photo = File('${dir.path}/visit-key-12345.jpg')
      ..writeAsBytesSync([1, 2, 3, 4]);
    await queue.add(visitEntry(photoPath: photo.path));

    await tester.pumpWidget(AbsensiApp(auth: auth, checkForUpdates: false));
    await flushIo(tester, cycles: 4);
    expect(visitRequests, isEmpty);
    expect(await queue.count(), 1);

    online = true;
    await tester.runAsync(() async {
      await api.connection!.refresh();
      await Future<void>.delayed(const Duration(milliseconds: 150));
    });
    await flushIo(tester, cycles: 10);

    expect(visitRequests.length, 1);
    expect(visitRequests.single.headers['idempotency-key'], 'visit-key-12345');
    expect(multipartBody(visitRequests.single), contains('Jl. Uji 1'));
    expect(await queue.count(), 0);
    expect(photo.existsSync(), isFalse);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });
}
