import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';

import '../core/app_config.dart';

/// Metadata rilis yang diterbitkan server (`GET /api/mobile/app-release`).
/// Menerima nama field lama (`latestVersion`, `buildNumber`, `downloadUrl`,
/// `changelog`) maupun baru (`versionName`, `versionCode`, `apkUrl`,
/// `releaseNotes`) agar kompatibel dengan server versi sebelumnya.
class AppVersionInfo {
  const AppVersionInfo({
    required this.latestVersion,
    required this.buildNumber,
    required this.forceUpdate,
    required this.changelog,
    required this.downloadUrl,
    this.sha256 = '',
  });

  factory AppVersionInfo.fromJson(Map<String, dynamic> json) {
    final version = json['versionName'] ?? json['latestVersion'];
    final build = json['versionCode'] ?? json['buildNumber'];
    final apk = json['apkUrl'] ?? json['downloadUrl'];
    final notes = json['releaseNotes'] ?? json['changelog'];
    return AppVersionInfo(
      latestVersion: version is String && version.trim().isNotEmpty
          ? version.trim()
          : '1.0.0',
      buildNumber: build is int ? build : int.tryParse('${build ?? ''}') ?? 0,
      forceUpdate: json['forceUpdate'] == true,
      changelog: notes is String ? notes.trim() : '',
      downloadUrl: apk is String ? apk.trim() : '',
      sha256: json['sha256'] is String
          ? (json['sha256'] as String).replaceAll(RegExp(r'\s+'), '').toLowerCase()
          : '',
    );
  }

  final String latestVersion;
  final int buildNumber;
  final bool forceUpdate;
  final String changelog;
  final String downloadUrl;
  final String sha256;

  bool isNewerThan(int installedBuildNumber) =>
      buildNumber > installedBuildNumber;
}

/// Versi yang benar-benar terpasang di perangkat.
class InstalledAppInfo {
  const InstalledAppInfo({required this.version, required this.buildNumber});

  final String version;
  final int buildNumber;

  static const InstalledAppInfo unknown = InstalledAppInfo(
    version: '1.0.0',
    buildNumber: 1,
  );
}

class AppUpdateResult {
  const AppUpdateResult({required this.info, required this.installed});

  final AppVersionInfo info;
  final InstalledAppInfo installed;
}

class AppUpdateException implements Exception {
  const AppUpdateException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Token untuk membatalkan unduhan APK yang sedang berjalan.
class AppUpdateCancelToken {
  bool _cancelled = false;

  bool get isCancelled => _cancelled;

  void cancel() => _cancelled = true;
}

class _DownloadCancelled implements Exception {
  const _DownloadCancelled();
}

class _DigestSink implements Sink<Digest> {
  Digest? value;

  @override
  void add(Digest data) => value = data;

  @override
  void close() {}
}

const String _releasePath = '/api/mobile/app-release';

class AppUpdateService {
  AppUpdateService({
    http.Client? client,
    String? baseUrl,
    String? fallbackBaseUrl,
    List<String>? candidateBaseUrls,
    Future<Directory> Function()? cacheDirectory,
    this.requestTimeout = const Duration(seconds: 12),
  }) : _client = client ?? http.Client(),
       _cacheDirectory = cacheDirectory ?? getTemporaryDirectory {
    final raw = <String>[];
    if (candidateBaseUrls != null) {
      raw.addAll(candidateBaseUrls);
    } else {
      if (baseUrl != null && baseUrl.trim().isNotEmpty) raw.add(baseUrl);
      if (fallbackBaseUrl != null && fallbackBaseUrl.trim().isNotEmpty) {
        raw.add(fallbackBaseUrl);
      }
      if (raw.isEmpty) {
        final config = AppConfig.endpointConfig;
        if (config?.publicUrl != null) raw.add(config!.publicUrl!);
        if (config?.localUrl != null) raw.add(config!.localUrl!);
        if (raw.isEmpty && AppConfig.apiBaseUrl.isNotEmpty) {
          raw.add(AppConfig.apiBaseUrl);
        }
      }
    }
    for (final value in raw) {
      final normalized = value.trim().replaceAll(RegExp(r'/+$'), '');
      if (normalized.isNotEmpty && !_bases.contains(normalized)) {
        _bases.add(normalized);
      }
    }
  }

  final http.Client _client;
  final Future<Directory> Function() _cacheDirectory;
  final Duration requestTimeout;
  final List<String> _bases = [];

  /// Basis URL yang terakhir berhasil dipakai (Publik atau Lokal Kantor).
  String _activeBase = '';

  List<String> get candidateBaseUrls => List.unmodifiable(_bases);

  String get baseUrl => _activeBase.isNotEmpty
      ? _activeBase
      : (_bases.isEmpty ? '' : _bases.first);

  /// Urutan kandidat: endpoint aktif lebih dulu, lalu sisanya.
  List<String> _downloadBases() {
    if (_activeBase.isEmpty || !_bases.contains(_activeBase)) return _bases;
    return [
      _activeBase,
      ..._bases.where((base) => base != _activeBase),
    ];
  }

  Future<InstalledAppInfo> installed() async {
    try {
      final info = await PackageInfo.fromPlatform();
      return InstalledAppInfo(
        version: info.version.isEmpty ? '1.0.0' : info.version,
        buildNumber: int.tryParse(info.buildNumber) ?? 1,
      );
    } catch (_) {
      // Plugin tidak tersedia (mis. unit test): anggap build 1.
      return InstalledAppInfo.unknown;
    }
  }

  /// Mencoba API_PUBLIC_URL lalu API_LOCAL_URL (urutan kandidat) saat
  /// endpoint sebelumnya gagal jaringan/timeout atau berstatus non-200/201.
  Future<AppVersionInfo> latest() async {
    if (_bases.isEmpty) {
      throw const AppUpdateException(
        'URL server pembaruan belum dikonfigurasi.',
      );
    }
    Object? lastError;
    for (final base in _bases) {
      try {
        final response = await _client
            .get(
              Uri.parse('$base$_releasePath'),
              headers: const {'accept': 'application/json'},
            )
            .timeout(requestTimeout);
        if (response.statusCode != 200 && response.statusCode != 201) {
          lastError = AppUpdateException(
            'Server pembaruan tidak tersedia (${response.statusCode}).',
          );
          continue;
        }
        final decoded = jsonDecode(response.body);
        if (decoded is! Map<String, dynamic>) {
          lastError = const AppUpdateException('Metadata pembaruan tidak valid.');
          continue;
        }
        final info = AppVersionInfo.fromJson(decoded);
        _activeBase = base;
        return info;
      } on AppUpdateException catch (error) {
        lastError = error;
      } catch (_) {
        lastError = const AppUpdateException(
          'Server pembaruan tidak dapat dijangkau. Periksa koneksi Anda.',
        );
      }
    }
    if (lastError is AppUpdateException) throw lastError;
    throw const AppUpdateException(
      'Server pembaruan tidak dapat dijangkau. Periksa koneksi Anda.',
    );
  }

  /// Null berarti aplikasi sudah memakai build terbaru.
  Future<AppUpdateResult?> checkForUpdate() async {
    final installedInfo = await installed();
    final latestInfo = await latest();
    if (!latestInfo.isNewerThan(installedInfo.buildNumber)) return null;
    return AppUpdateResult(info: latestInfo, installed: installedInfo);
  }

  Uri downloadUri(AppVersionInfo info) {
    final base = baseUrl;
    return _resolveDownloadUri(base, info);
  }

  Uri _resolveDownloadUri(String base, AppVersionInfo info) {
    final raw = info.downloadUrl.isEmpty
        ? '/api/mobile/apk/latest'
        : info.downloadUrl;
    final parsed = Uri.parse(raw);
    if (parsed.hasScheme) return parsed;
    if (base.isEmpty) return parsed;
    return Uri.parse(base).resolveUri(parsed);
  }

  List<Uri> _downloadCandidates(AppVersionInfo info) {
    final raw = info.downloadUrl.isEmpty
        ? '/api/mobile/apk/latest'
        : info.downloadUrl;
    final parsed = Uri.parse(raw);
    final bases = _downloadBases();
    if (parsed.hasScheme) {
      final uris = <Uri>[parsed];
      // Jika URL absolut (mis. menunjuk endpoint publik) gagal, coba path yang
      // sama pada basis cadangan agar unduhan tetap jalan di jaringan kantor.
      final path = parsed.hasQuery
          ? '${parsed.path}?${parsed.query}'
          : parsed.path;
      for (final base in bases) {
        final uri = _resolveDownloadUri(base, AppVersionInfo(
          latestVersion: info.latestVersion,
          buildNumber: info.buildNumber,
          forceUpdate: info.forceUpdate,
          changelog: info.changelog,
          downloadUrl: path,
          sha256: info.sha256,
        ));
        if (!uris.any((item) => item.toString() == uri.toString())) {
          uris.add(uri);
        }
      }
      return uris;
    }
    return [
      for (final base in bases) _resolveDownloadUri(base, info),
    ];
  }

  Future<File> download(
    AppVersionInfo info, {
    void Function(double progress)? onProgress,
    AppUpdateCancelToken? cancelToken,
  }) async {
    final candidates = _downloadCandidates(info);
    if (candidates.isEmpty) {
      throw const AppUpdateException(
        'URL server pembaruan belum dikonfigurasi.',
      );
    }
    Object? lastError;
    for (final uri in candidates) {
      if (cancelToken?.isCancelled ?? false) {
        throw const AppUpdateException('Unduhan dibatalkan.');
      }
      try {
        final file = await _downloadFrom(
          info,
          uri,
          onProgress: onProgress,
          cancelToken: cancelToken,
        );
        for (final base in _bases) {
          if (uri.toString().startsWith('$base/')) {
            _activeBase = base;
            break;
          }
        }
        return file;
      } on _DownloadCancelled {
        throw const AppUpdateException('Unduhan dibatalkan.');
      } on AppUpdateException catch (error) {
        // Termasuk status HTTP non-200 dan kegagalan integritas; status HTTP
        // boleh failover, tetapi kegagalan integritas langsung dilaporkan.
        if (error.message.startsWith('Verifikasi SHA-256')) rethrow;
        if (error.message.contains('tidak lengkap')) rethrow;
        lastError = error;
      } catch (_) {
        lastError = const AppUpdateException(
          'Unduhan gagal. Periksa koneksi lalu coba lagi.',
        );
      }
    }
    if (lastError is AppUpdateException) throw lastError;
    throw const AppUpdateException(
      'Unduhan gagal. Periksa koneksi lalu coba lagi.',
    );
  }

  Future<File> _downloadFrom(
    AppVersionInfo info,
    Uri uri, {
    void Function(double progress)? onProgress,
    AppUpdateCancelToken? cancelToken,
  }) async {
    final request = http.Request('GET', uri);
    final response = await _client.send(request).timeout(requestTimeout);
    if (response.statusCode != 200 && response.statusCode != 201) {
      try {
        await response.stream.drain<void>();
      } catch (_) {
        // Abaikan kegagalan membaca body; coba endpoint berikutnya.
      }
      throw AppUpdateException('Unduhan APK gagal (${response.statusCode}).');
    }
    final directory = Directory(
      '${(await _cacheDirectory()).path}/apk_release',
    );
    await directory.create(recursive: true);
    final file = File('${directory.path}/${_fileName(info)}');
    final temporary = File('${file.path}.part');
    final sink = temporary.openWrite();
    final total = response.contentLength ?? 0;
    var received = 0;
    final digestSink = _DigestSink();
    final hashSink = sha256.startChunkedConversion(digestSink);
    try {
      await for (final chunk in response.stream.timeout(requestTimeout)) {
        if (cancelToken?.isCancelled ?? false) {
          throw const _DownloadCancelled();
        }
        sink.add(chunk);
        hashSink.add(chunk);
        received += chunk.length;
        if (total > 0) {
          onProgress?.call((received / total).clamp(0.0, 1.0));
        }
      }
      await sink.flush();
    } on _DownloadCancelled {
      await sink.close();
      if (await temporary.exists()) await temporary.delete();
      rethrow;
    } catch (error) {
      await sink.close();
      if (await temporary.exists()) await temporary.delete();
      if (error is AppUpdateException) rethrow;
      throw const AppUpdateException('Unduhan terputus. Coba lagi.');
    }
    await sink.close();
    if (total > 0 && received != total) {
      if (await temporary.exists()) await temporary.delete();
      throw const AppUpdateException('Unduhan tidak lengkap. Coba lagi.');
    }
    hashSink.close();
    final digest = digestSink.value?.toString().toLowerCase() ?? '';
    final expected = info.sha256
        .replaceAll(RegExp(r'\s+'), '')
        .toLowerCase();
    if (expected.isNotEmpty && expected != digest) {
      if (await temporary.exists()) await temporary.delete();
      throw const AppUpdateException(
        'Verifikasi SHA-256 APK gagal. Unduhan dibatalkan.',
      );
    }
    if (await file.exists()) await file.delete();
    await temporary.rename(file.path);
    onProgress?.call(1);
    return file;
  }

  String _fileName(AppVersionInfo info) {
    final safe = info.latestVersion.replaceAll(RegExp(r'[^0-9A-Za-z._-]'), '-');
    return 'absensi-mobile-$safe.apk';
  }
}
