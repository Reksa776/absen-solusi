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
