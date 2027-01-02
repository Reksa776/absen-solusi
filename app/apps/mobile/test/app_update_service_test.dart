import 'dart:convert';
import 'dart:io';

import 'package:absensi_mobile/services/app_update_service.dart';
import 'package:absensi_mobile/widgets/update_dialog.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';

AppUpdateService buildService(
  MockClient client,
  Directory directory, {
  String? fallbackBaseUrl,
}) {
  return AppUpdateService(
    baseUrl: 'https://absensi.test',
    fallbackBaseUrl: fallbackBaseUrl,
    client: client,
    cacheDirectory: () async => directory,
  );
}

const release = AppVersionInfo(
  latestVersion: '1.2.0',
  buildNumber: 5,
  forceUpdate: false,
  changelog: 'Perbaikan kamera selfie depan.',
  downloadUrl: '',
);

void main() {
  late Directory directory;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('absensi-update-test');
  });

  tearDown(() async {
    if (await directory.exists()) await directory.delete(recursive: true);
  });

  test('membaca metadata rilis dan memakai endpoint APK default', () async {
    final client = MockClient((request) async {
      expect(request.url.path, '/api/mobile/app-release');
      return http.Response(
        jsonEncode({
          'latestVersion': '1.2.0',
          'buildNumber': 5,
          'forceUpdate': true,
          'changelog': 'Perbaikan kamera',
          'downloadUrl': '',
        }),
        200,
      );
    });

    final latest = await buildService(client, directory).latest();
    expect(latest.latestVersion, '1.2.0');
    expect(latest.buildNumber, 5);
    expect(latest.forceUpdate, isTrue);
    expect(
      buildService(client, directory).downloadUri(latest).toString(),
      'https://absensi.test/api/mobile/apk/latest',
    );
  });

  test('membaca alias field baru versionName/versionCode/apkUrl/releaseNotes', () async {
    final client = MockClient(
      (_) async => http.Response(
        jsonEncode({
          'versionName': '1.5.0',
          'versionCode': 24,
          'apkUrl': '/releases/absen-solusi.apk',
          'sha256': 'ABC123',
          'releaseNotes': 'Catatan rilis baru.',
          'forceUpdate': true,
        }),
        200,
      ),
    );

    final latest = await buildService(client, directory).latest();
    expect(latest.latestVersion, '1.5.0');
    expect(latest.buildNumber, 24);
    expect(latest.downloadUrl, '/releases/absen-solusi.apk');
    expect(latest.sha256, 'abc123');
    expect(latest.changelog, 'Catatan rilis baru.');
    expect(latest.forceUpdate, isTrue);
    expect(
      buildService(client, directory).downloadUri(latest).toString(),
      'https://absensi.test/releases/absen-solusi.apk',
    );
  });

  test('perbandingan versi memakai build number remote > terpasang', () {
    expect(release.isNewerThan(4), isTrue);
    expect(release.isNewerThan(5), isFalse);
    expect(release.isNewerThan(6), isFalse);
  });

  test('metadata dengan build sama atau lebih lama bukan pembaruan', () async {
    final client = MockClient(
      (_) async => http.Response(
        jsonEncode({
          'latestVersion': '1.0.0',
          'buildNumber': 1,
          'forceUpdate': false,
          'changelog': '',
          'downloadUrl': '',
        }),
        200,
      ),
    );
    final result = await buildService(client, directory).checkForUpdate();
    expect(result, isNull);
  });

  test('cek rilis failover dari API publik (503) ke API lokal', () async {
    final hosts = <String>[];
    final client = MockClient((request) async {
      hosts.add(request.url.host);
      if (request.url.host == 'public.test') {
        return http.Response('{}', 503);
      }
      return http.Response(
        jsonEncode({
          'versionName': '2.0.0',
          'versionCode': 30,
          'apkUrl': '/api/mobile/apk/latest',
          'releaseNotes': 'Rilis lokal.',
          'forceUpdate': false,
        }),
        200,
      );
    });
    final service = AppUpdateService(
      baseUrl: 'https://public.test',
      fallbackBaseUrl: 'http://local.test',
      client: client,
      cacheDirectory: () async => directory,
    );

    final latest = await service.latest();
    expect(latest.latestVersion, '2.0.0');
    expect(latest.buildNumber, 30);
    expect(hosts, ['public.test', 'local.test']);
    expect(service.baseUrl, 'http://local.test');
  });

  test('cek rilis failover saat endpoint publik gagal jaringan', () async {
    final client = MockClient((request) async {
      if (request.url.host == 'public.test') {
        throw const SocketException('jaringan publik gagal');
      }
      return http.Response(
        jsonEncode({
          'latestVersion': '2.0.0',
          'buildNumber': 30,
          'forceUpdate': false,
          'changelog': '',
          'downloadUrl': '',
        }),
        200,
      );
    });
    final service = AppUpdateService(
      baseUrl: 'https://public.test',
      fallbackBaseUrl: 'http://local.test',
      client: client,
      cacheDirectory: () async => directory,
    );

    final latest = await service.latest();
    expect(latest.latestVersion, '2.0.0');
    expect(service.baseUrl, 'http://local.test');
  });

  test('cek rilis gagal total bila semua endpoint gagal', () async {
    final client = MockClient((_) async => http.Response('{}', 500));
    final service = AppUpdateService(
      baseUrl: 'https://public.test',
      fallbackBaseUrl: 'http://local.test',
      client: client,
      cacheDirectory: () async => directory,
    );
    expect(() => service.latest(), throwsA(isA<AppUpdateException>()));
  });

  test('downloadUrl relatif diselesaikan terhadap base URL', () {
    final uri =
        buildService(
          MockClient((_) async => http.Response('{}', 200)),
          directory,
        ).downloadUri(
          const AppVersionInfo(
            latestVersion: '1.2.0',
            buildNumber: 5,
            forceUpdate: false,
            changelog: '',
            downloadUrl: '/api/mobile/apk/latest',
          ),
        );
    expect(uri.toString(), 'https://absensi.test/api/mobile/apk/latest');
  });

  test('mengunduh APK ke cache dan melaporkan progres penuh', () async {
    final payload = List<int>.generate(64 * 1024, (index) => index % 251);
    final client = MockClient((request) async {
      expect(request.url.path, '/api/mobile/apk/latest');
      return http.Response.bytes(
        payload,
        200,
        headers: {'content-type': 'application/vnd.android.package-archive'},
      );
    });

    final progress = <double>[];
    final file = await buildService(
      client,
      directory,
    ).download(release, onProgress: progress.add);

    expect(await file.readAsBytes(), payload);
    expect(file.path, contains('absensi-mobile-1.2.0.apk'));
    expect(progress, isNotEmpty);
    expect(progress.last, 1.0);
  });

  test('unduhan APK failover dari endpoint publik ke lokal', () async {
    final payload = List<int>.filled(2048, 7);
    final hosts = <String>[];
    final client = MockClient((request) async {
      hosts.add(request.url.host);
      if (request.url.host == 'public.test') {
        return http.Response('{}', 503);
      }
      return http.Response.bytes(payload, 200);
    });
    final service = AppUpdateService(
      baseUrl: 'https://public.test',
      fallbackBaseUrl: 'http://local.test',
      client: client,
      cacheDirectory: () async => directory,
    );

    final file = await service.download(release);
    expect(await file.readAsBytes(), payload);
    expect(hosts, ['public.test', 'local.test']);
  });

  test('server cadangan dengan rilis lama dilewati tanpa diunduh', () async {
    final newPayload = List<int>.filled(2048, 9);
    final oldPayload = List<int>.filled(1024, 3);
    final newDigest = sha256.convert(newPayload).toString();
    final oldDigest = sha256.convert(oldPayload).toString();
    final paths = <String>[];
    final client = MockClient((request) async {
      paths.add('${request.url.host}${request.url.path}');
      if (request.url.host == 'public.test') {
        if (request.url.path == '/api/mobile/app-release') {
          return http.Response(
            jsonEncode({
              'latestVersion': '1.2.0',
              'buildNumber': 5,
              'downloadUrl': '/api/mobile/apk/latest',
              'sha256': newDigest,
            }),
            200,
          );
        }
        return http.Response('{}', 503);
      }
      if (request.url.path == '/api/mobile/app-release') {
        return http.Response(
          jsonEncode({
            'latestVersion': '1.1.0',
            'buildNumber': 4,
            'downloadUrl': '/api/mobile/apk/latest',
            'sha256': oldDigest,
          }),
          200,
        );
      }
      return http.Response.bytes(oldPayload, 200);
    });
    final service = AppUpdateService(
      baseUrl: 'https://public.test',
      fallbackBaseUrl: 'http://local.test',
      client: client,
      cacheDirectory: () async => directory,
    );

    final info = await service.latest();
    await expectLater(
      service.download(info),
      throwsA(
        isA<AppUpdateException>().having(
          (error) => error.message,
          'message',
          contains('belum memuat rilis'),
        ),
      ),
    );
    // APK lama di server cadangan tidak boleh diunduh sama sekali.
    expect(paths, isNot(contains('local.test/api/mobile/apk/latest')));
  });

  test('verifikasi SHA-256 cocok menerima APK', () async {
    final payload = List<int>.generate(4096, (index) => (index * 7) % 256);
    final digest = sha256.convert(payload).toString();
    final client = MockClient((_) async => http.Response.bytes(payload, 200));
    final info = AppVersionInfo(
      latestVersion: '1.2.0',
      buildNumber: 5,
      forceUpdate: false,
      changelog: '',
      downloadUrl: '',
      sha256: digest,
    );

    final file = await buildService(client, directory).download(info);
    expect(await file.readAsBytes(), payload);
  });

  test('SHA-256 tidak cocok menolak APK dan menghapus berkas', () async {
    final payload = List<int>.generate(1024, (index) => index % 251);
    final client = MockClient((_) async => http.Response.bytes(payload, 200));
    const info = AppVersionInfo(
      latestVersion: '1.2.0',
      buildNumber: 5,
      forceUpdate: false,
      changelog: '',
      downloadUrl: '',
      sha256: 'ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff',
    );

    await expectLater(
      buildService(client, directory).download(info),
      throwsA(
        isA<AppUpdateException>().having(
          (error) => error.message,
          'message',
          contains('SHA-256'),
        ),
      ),
    );
    final folder = Directory('${directory.path}/apk_release');
    if (await folder.exists()) {
      expect(await folder.list().toList(), isEmpty);
    }
  });

  test('token pembatalan menghentikan unduhan dengan pesan jelas', () async {
    final client = MockClient(
      (_) async => http.Response.bytes(List<int>.filled(64, 1), 200),
    );
    final token = AppUpdateCancelToken()..cancel();
    await expectLater(
      buildService(client, directory).download(release, cancelToken: token),
      throwsA(
        isA<AppUpdateException>().having(
          (error) => error.message,
          'message',
          contains('dibatalkan'),
        ),
      ),
    );
  });

  test('status gagal menghasilkan AppUpdateException', () async {
    final client = MockClient((_) async => http.Response('{}', 404));
    expect(
      () => buildService(client, directory).download(release),
      throwsA(isA<AppUpdateException>()),
    );
  });

  testWidgets('dialog menampilkan versi, changelog, dan tombol nanti', (
    tester,
  ) async {
    final service = buildService(
      MockClient((_) async => http.Response('{}', 200)),
      directory,
    );
    const result = AppUpdateResult(
      info: release,
      installed: InstalledAppInfo(version: '1.0.0', buildNumber: 1),
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => UpdateAvailableDialog.show(
              context,
              service: service,
              result: result,
            ),
            child: const Text('buka'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('buka'));
    await tester.pumpAndSettle();

    expect(find.text('Pembaruan tersedia'), findsOneWidget);
    expect(find.textContaining('1.2.0'), findsWidgets);
    expect(find.text('Perbaikan kamera selfie depan.'), findsOneWidget);
    expect(find.byKey(const Key('update-later')), findsOneWidget);
    expect(find.byKey(const Key('update-now')), findsOneWidget);
    expect(find.text('Unduh Pembaruan'), findsOneWidget);
  });

  testWidgets('pembaruan wajib menyembunyikan tombol nanti', (tester) async {
    final service = buildService(
      MockClient((_) async => http.Response('{}', 200)),
      directory,
    );
    const result = AppUpdateResult(
      info: AppVersionInfo(
        latestVersion: '1.2.0',
        buildNumber: 5,
        forceUpdate: true,
        changelog: '',
        downloadUrl: '',
      ),
      installed: InstalledAppInfo(version: '1.0.0', buildNumber: 1),
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => UpdateAvailableDialog.show(
              context,
              service: service,
              result: result,
            ),
            child: const Text('buka'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('buka'));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('update-later')), findsNothing);
    expect(find.textContaining('wajib'), findsWidgets);
  });

  test('perbandingan versi memakai versionName saat build tidak tersedia', () {
    const newer = AppVersionInfo(
      latestVersion: '1.5.1',
      buildNumber: 0,
      forceUpdate: false,
      changelog: '',
      downloadUrl: '',
    );
    const same = AppVersionInfo(
      latestVersion: '1.5.0',
      buildNumber: 0,
      forceUpdate: false,
      changelog: '',
      downloadUrl: '',
    );
    const older = AppVersionInfo(
      latestVersion: '1.4.9',
      buildNumber: 0,
      forceUpdate: false,
      changelog: '',
      downloadUrl: '',
    );
    const installed = InstalledAppInfo(version: '1.5.0', buildNumber: 0);
    expect(newer.isNewerThanInstalled(installed), isTrue);
    expect(same.isNewerThanInstalled(installed), isFalse);
    expect(older.isNewerThanInstalled(installed), isFalse);
  });

  test('build remote sama atau lebih kecil tidak dianggap pembaruan', () {
    const remote = AppVersionInfo(
      latestVersion: '2.0.0',
      buildNumber: 25,
      forceUpdate: true,
      changelog: '',
      downloadUrl: '',
    );
    const installed = InstalledAppInfo(version: '1.4.0', buildNumber: 25);
    const olderRemote = AppVersionInfo(
      latestVersion: '2.0.0',
      buildNumber: 24,
      forceUpdate: true,
      changelog: '',
      downloadUrl: '',
    );
    expect(remote.isNewerThanInstalled(installed), isFalse);
    expect(olderRemote.isNewerThanInstalled(installed), isFalse);
  });

  test('guard stale menghentikan loop setelah percobaan instalasi', () async {
    var installedBuild = 23;
    var remoteBuild = 24;
    final markers = MemoryUpdateMarkerStore();
    final client = MockClient(
      (_) async => http.Response(
        jsonEncode({
          'versionName': '1.5.0',
          'versionCode': remoteBuild,
          'apkUrl': '/api/mobile/apk/latest',
          'forceUpdate': false,
        }),
        200,
      ),
    );
    final service = AppUpdateService(
      baseUrl: 'https://absensi.test',
      client: client,
      cacheDirectory: () async => directory,
      installedLoader: () async => InstalledAppInfo(
        version: '1.4.0',
        buildNumber: installedBuild,
      ),
      markerStore: markers,
    );

    final first = await service.checkForUpdate();
    expect(first, isNotNull);
    expect(first!.staleArtifact, isFalse);

    await service.recordInstallAttempt(
      24,
      installedBuild: 23,
      versionName: '1.5.0',
    );
    final second = await service.checkForUpdate();
    expect(second, isNotNull);
    expect(second!.staleArtifact, isTrue);

    // Build baru di server tetap boleh ditawarkan meski build lama stale.
    remoteBuild = 25;
    final next = await service.checkForUpdate();
    expect(next, isNotNull);
    expect(next!.staleArtifact, isFalse);

    // Kembali ke build stale 24 lalu coba lagi secara manual.
    remoteBuild = 24;
    await service.recordInstallAttempt(
      24,
      installedBuild: 23,
      versionName: '1.5.0',
    );
    expect((await service.checkForUpdate())!.staleArtifact, isTrue);
    await service.clearInstallAttempt();
    expect((await service.checkForUpdate())!.staleArtifact, isFalse);

    // Setelah terpasang build 24, tidak ada pembaruan dan penanda dibersihkan.
    installedBuild = 24;
    expect(await service.checkForUpdate(), isNull);
    expect(await markers.read(), isNull);
  });

  testWidgets('dialog stale menampilkan informasi jelas tanpa memicu unduh', (
    tester,
  ) async {
    final service = buildService(
      MockClient((_) async => http.Response('{}', 200)),
      directory,
    );
    const result = AppUpdateResult(
      info: release,
      installed: InstalledAppInfo(version: '1.0.0', buildNumber: 1),
      staleArtifact: true,
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => UpdateAvailableDialog.show(
              context,
              service: service,
              result: result,
            ),
            child: const Text('buka'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('buka'));
    await tester.pumpAndSettle();

    expect(find.text('Pembaruan belum terpasang'), findsOneWidget);
    expect(find.byKey(const Key('update-stale-message')), findsOneWidget);
    expect(find.byKey(const Key('update-stale-close')), findsOneWidget);
    expect(find.byKey(const Key('update-stale-retry')), findsOneWidget);
    expect(find.text('Unduh Pembaruan'), findsNothing);
  });
}
