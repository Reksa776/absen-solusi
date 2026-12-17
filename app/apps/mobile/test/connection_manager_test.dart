import 'dart:io';

import 'package:absensi_mobile/core/app_config.dart';
import 'package:absensi_mobile/core/connection_manager.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

ApiEndpointConfig config() => const ApiEndpointConfig(
  publicUrl: 'https://public.test',
  localUrl: 'http://192.168.1.10:3000',
  probeTimeout: Duration(milliseconds: 50),
  requestTimeout: Duration(milliseconds: 200),
  uploadTimeout: Duration(milliseconds: 500),
);

void main() {
  test('memilih Publik bila health public merespons', () async {
    final probed = <String>[];
    final manager = ConnectionManager(
      config: config(),
      probeClient: MockClient((request) async {
        probed.add(request.url.host);
        if (request.url.host == 'public.test') {
          return http.Response('{"status":"ok"}', 200);
        }
        return http.Response('down', 503);
      }),
    );

    final active = await manager.ensureEndpoint(refresh: true);
    expect(active?.route, ConnectionRoute.public);
    expect(manager.routeLabel, 'Publik');
    expect(probed, ['public.test']);
  });

  test('failover ke Lokal Kantor saat Publik gagal/timeout', () async {
    final probed = <String>[];
    final manager = ConnectionManager(
      config: config(),
      probeClient: MockClient((request) async {
        probed.add(request.url.host);
        if (request.url.host == 'public.test') {
          await Future<void>.delayed(const Duration(seconds: 1));
        }
        return http.Response('{"status":"ok"}', 200);
      }),
    );

    final active = await manager.ensureEndpoint(refresh: true);
    expect(active?.route, ConnectionRoute.local);
    expect(manager.routeLabel, 'Lokal Kantor');
    expect(manager.endpointDisplay, contains('192.168.1.10:3000'));
    expect(probed, ['public.test', '192.168.1.10']);
  });

  test('Offline saat kedua endpoint tidak dapat dijangkau', () async {
    final manager = ConnectionManager(
      config: config(),
      probeClient: MockClient((_) async => throw const SocketException('down')),
    );

    final active = await manager.ensureEndpoint(refresh: true);
    expect(active, isNull);
    expect(manager.isOffline, true);
    expect(manager.routeLabel, 'Offline');
  });

  test('request gagal di Publik otomatis diulang ke Lokal Kantor', () async {
    final manager = ConnectionManager(
      config: config(),
      probeClient: MockClient((request) async {
        if (request.url.host == 'public.test' && request.url.path == '/api/health') {
          return http.Response('{"status":"ok"}', 200);
        }
        if (request.url.host == 'public.test') {
          throw const SocketException('public mati');
        }
        return http.Response('{"ok":true}', 200);
      }),
    );
    final client = RoutingHttpClient(
      inner: MockClient((request) async {
        if (request.url.host == 'public.test' && request.url.path == '/api/health') {
          return http.Response('{"status":"ok"}', 200);
        }
        if (request.url.host == 'public.test') {
          throw const SocketException('public mati');
        }
        expect(request.method, 'POST');
        expect(request.body, contains('payload'));
        return http.Response('{"ok":true}', 200);
      }),
      connection: manager,
    );

    final response = await client.post(
      Uri.parse('https://public.test/api/attendance/check-in'),
      body: {'field': 'payload'},
    );
    expect(response.statusCode, 200);
    expect(manager.route, ConnectionRoute.local);
    expect(manager.routeLabel, 'Lokal Kantor');
  });

  test('health Publik dengan status selain 200/201 dialihkan ke Lokal Kantor', () async {
    final probed = <String>[];
    final manager = ConnectionManager(
      config: config(),
      probeClient: MockClient((request) async {
        probed.add(request.url.host);
        if (request.url.host == 'public.test') {
          return http.Response('redirect', 302);
        }
        return http.Response('{"status":"ok"}', 200);
      }),
    );

    final active = await manager.ensureEndpoint(refresh: true);
    expect(active?.route, ConnectionRoute.local);
    expect(manager.routeLabel, 'Lokal Kantor');
    expect(probed, ['public.test', '192.168.1.10']);
  });

  test('respons Publik selain 200/201 diulang ke Lokal Kantor dan status aktif berubah', () async {
    final calls = <String>[];
    final manager = ConnectionManager(
      config: config(),
      probeClient: MockClient(
        (_) async => http.Response('{"status":"ok"}', 200),
      ),
    );
    final client = RoutingHttpClient(
      inner: MockClient((request) async {
        calls.add('${request.url.host}${request.url.path}');
        if (request.url.host == 'public.test') {
          return http.Response('server error', 500);
        }
        return http.Response('{"ok":true}', 201);
      }),
      connection: manager,
    );

    final response = await client.post(
      Uri.parse('https://public.test/api/attendance/check-in'),
      body: {'field': 'payload'},
    );
    expect(response.statusCode, 201);
    expect(response.body, contains('"ok":true'));
    expect(calls, [
      'public.test/api/attendance/check-in',
      '192.168.1.10/api/attendance/check-in',
    ]);
    expect(manager.route, ConnectionRoute.local);
    expect(manager.routeLabel, 'Lokal Kantor');
  });

  test('respons 201 Publik diterima tanpa failover', () async {
    final calls = <String>[];
    final manager = ConnectionManager(
      config: config(),
      probeClient: MockClient(
        (_) async => http.Response('{"status":"ok"}', 200),
      ),
    );
    final client = RoutingHttpClient(
      inner: MockClient((request) async {
        calls.add(request.url.host);
        return http.Response('{"ok":true}', 201);
      }),
      connection: manager,
    );

    final response = await client.post(
      Uri.parse('https://public.test/api/attendance/check-in'),
      body: {'field': 'payload'},
    );
    expect(response.statusCode, 201);
    expect(calls, ['public.test']);
    expect(manager.route, ConnectionRoute.public);
  });

  test('kedua endpoint non-200/201 tidak loop dan mengembalikan respons Lokal', () async {
    final calls = <String>[];
    final manager = ConnectionManager(
      config: config(),
      probeClient: MockClient(
        (_) async => http.Response('{"status":"ok"}', 200),
      ),
    );
    final client = RoutingHttpClient(
      inner: MockClient((request) async {
        calls.add(request.url.host);
        if (request.url.host == 'public.test') {
          return http.Response('gateway', 503);
        }
        return http.Response(
          '{"error":{"code":"BAD","message":"ditolak"}}',
          400,
        );
      }),
      connection: manager,
    );

    final response = await client.post(
      Uri.parse('https://public.test/api/attendance/check-in'),
      body: {'field': 'payload'},
    );
    expect(response.statusCode, 400);
    expect(response.body, contains('ditolak'));
    expect(calls, ['public.test', '192.168.1.10']);
    expect(manager.route, ConnectionRoute.local);
  });

  test('timeout di Publik otomatis diulang ke Lokal Kantor', () async {
    final manager = ConnectionManager(
      config: config(),
      probeClient: MockClient(
        (_) async => http.Response('{"status":"ok"}', 200),
      ),
    );
    final client = RoutingHttpClient(
      inner: MockClient((request) async {
        if (request.url.host == 'public.test') {
          await Future<void>.delayed(const Duration(seconds: 1));
          return http.Response('{"ok":true}', 200);
        }
        return http.Response('{"ok":true}', 200);
      }),
      connection: manager,
    );

    final response = await client.get(
      Uri.parse('https://public.test/api/attendance/me'),
    );
    expect(response.statusCode, 200);
    expect(manager.route, ConnectionRoute.local);
    expect(manager.routeLabel, 'Lokal Kantor');
  });

  test('multipart dan header utuh saat diulang ke Lokal Kantor', () async {
    final manager = ConnectionManager(
      config: config(),
      probeClient: MockClient(
        (_) async => http.Response('{"status":"ok"}', 200),
      ),
    );
    http.Request? publicRequest;
    http.Request? localRequest;
    final client = RoutingHttpClient(
      inner: MockClient((request) async {
        if (request.url.host == 'public.test') {
          publicRequest = request;
          return http.Response('bad gateway', 502);
        }
        localRequest = request;
        return http.Response('{"ok":true}', 201);
      }),
      connection: manager,
    );
    final request = http.MultipartRequest(
      'POST',
      Uri.parse('https://public.test/api/attendance/check-in'),
    )
      ..headers['authorization'] = 'Bearer token-abc'
      ..headers['idempotency-key'] = 'idem-123'
      ..fields['latitude'] = '-6.2'
      ..files.add(
        http.MultipartFile.fromBytes(
          'photo',
          [1, 2, 3, 4],
          filename: 'attendance.jpg',
        ),
      );

    final response = await client.send(request);
    expect(response.statusCode, 201);
    await response.stream.drain<void>();
    expect(publicRequest, isNotNull);
    expect(localRequest, isNotNull);
    expect(localRequest!.method, 'POST');
    expect(localRequest!.url.host, '192.168.1.10');
    expect(localRequest!.url.path, '/api/attendance/check-in');
    expect(localRequest!.headers['authorization'], 'Bearer token-abc');
    expect(localRequest!.headers['idempotency-key'], 'idem-123');
    expect(
      localRequest!.headers['content-type'],
      publicRequest!.headers['content-type'],
    );
    expect(localRequest!.bodyBytes, publicRequest!.bodyBytes);
    expect(manager.route, ConnectionRoute.local);
  });

  test('request saat semua endpoint offline gagal cepat tanpa menggantung', () async {
    final manager = ConnectionManager(
      config: config(),
      probeClient: MockClient((_) async => throw const SocketException('down')),
    );
    final client = RoutingHttpClient(
      inner: MockClient((_) async => throw const SocketException('down')),
      connection: manager,
    );

    await expectLater(
      client.get(Uri.parse('https://public.test/api/attendance/me')),
      throwsA(isA<ConnectionUnavailableException>()),
    );
    expect(manager.isOffline, true);
  });
}
