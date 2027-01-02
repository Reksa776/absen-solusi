import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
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

  /// Perbandingan utama memakai build number/versionCode. Bila salah satu
  /// build number tidak tersedia, bandingkan versionName secara numerik.
  bool isNewerThanInstalled(InstalledAppInfo installed) {
    if (buildNumber > 0 && installed.buildNumber > 0) {
      return buildNumber > installed.buildNumber;
    }
    return compareVersionNames(latestVersion, installed.version) > 0;
  }
}

/// Membandingkan dua versionName numerik (mis. `1.5.1` vs `1.5.0`).
int compareVersionNames(String left, String right) {
  List<int> parts(String value) => value
      .split(RegExp(r'[^0-9]+'))
      .where((part) => part.isNotEmpty)
      .map((part) => int.tryParse(part) ?? 0)
      .toList(growable: false);
  final a = parts(left);
  final b = parts(right);
  final length = a.length > b.length ? a.length : b.length;
  for (var index = 0; index < length; index += 1) {
    final x = index < a.length ? a[index] : 0;
    final y = index < b.length ? b[index] : 0;
    if (x != y) return x > y ? 1 : -1;
  }
  return 0;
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
  const AppUpdateResult({
    required this.info,
    required this.installed,
    this.staleArtifact = false,
  });

  final AppVersionInfo info;
  final InstalledAppInfo installed;

  /// True bila build yang baru dicoba dipasang tidak mengubah build terpasang.
  /// APK di server kemungkinan masih memuat build lama (stale).
  final bool staleArtifact;
}

/// Penanda lokal percobaan instalasi pembaruan.
class UpdateAttemptState {
  const UpdateAttemptState({
    this.lastAttemptedBuild,
    this.lastInstalledBuild,
    this.lastAttemptedVersion,
  });

  final int? lastAttemptedBuild;
  final int? lastInstalledBuild;
  final String? lastAttemptedVersion;
}

/// Penyimpanan penanda percobaan update; implementasi nyata memakai
/// `flutter_secure_storage`, implementasi memori dipakai pengujian.
abstract class UpdateMarkerStore {
  Future<String?> read();
  Future<void> write(String value);
  Future<void> delete();
}

class SecureUpdateMarkerStore implements UpdateMarkerStore {
  SecureUpdateMarkerStore({FlutterSecureStorage? storage})
    : _storage = storage ?? const FlutterSecureStorage();

  static const _key = 'absensi.update.attempt.v1';
  final FlutterSecureStorage _storage;

  @override
  Future<String?> read() => _storage.read(key: _key);

  @override
  Future<void> write(String value) => _storage.write(key: _key, value: value);

  @override
  Future<void> delete() => _storage.delete(key: _key);
}

class MemoryUpdateMarkerStore implements UpdateMarkerStore {
  String? _value;

  @override
  Future<String?> read() async => _value;

  @override
  Future<void> write(String value) async => _value = value;

  @override
  Future<void> delete() async => _value = null;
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
    Future<InstalledAppInfo> Function()? installedLoader,
    UpdateMarkerStore? markerStore,
    this.requestTimeout = const Duration(seconds: 12),
  }) : _client = client ?? http.Client(),
       _cacheDirectory = cacheDirectory ?? getTemporaryDirectory,
       _installedLoader = installedLoader ?? _platformInstalled,
       _markers = markerStore ?? _defaultMarkerStore() {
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
  final Future<InstalledAppInfo> Function() _installedLoader;
  final UpdateMarkerStore _markers;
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

  static Future<InstalledAppInfo> _platformInstalled() async {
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

  /// Platform channel secure storage tidak pernah menjawab di lingkungan test,
  /// jadi test memakai penyimpanan memori kecuali injeksi eksplisit diberikan.
  static UpdateMarkerStore _defaultMarkerStore() {
    final isTest =
        const bool.fromEnvironment('FLUTTER_TEST') ||
        Platform.environment.containsKey('FLUTTER_TEST');
    return isTest ? MemoryUpdateMarkerStore() : SecureUpdateMarkerStore();
  }

  Future<InstalledAppInfo> installed() => _installedLoader();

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
    if (!latestInfo.isNewerThanInstalled(installedInfo)) {
      // Build remote <= build terpasang: pembaruan selesai atau tidak relevan.
      await _safeDeleteAttempt();
      return null;
    }
    final state = await _readAttemptState();
    final lastAttempted = state?.lastAttemptedBuild;
    final stale =
        lastAttempted != null &&
        lastAttempted == latestInfo.buildNumber &&
        installedInfo.buildNumber < latestInfo.buildNumber;
    return AppUpdateResult(
      info: latestInfo,
      installed: installedInfo,
      staleArtifact: stale,
    );
  }

  /// Simpan build yang sedang dicoba dipasang sebelum installer dibuka.
  Future<void> recordInstallAttempt(
    int buildNumber, {
    int? installedBuild,
    String? versionName,
  }) async {
    try {
      var previousInstalled = installedBuild;
      if (previousInstalled == null) {
        try {
          previousInstalled = (await installed()).buildNumber;
        } catch (_) {
          previousInstalled = null;
        }
      }
      await _markers.write(
        jsonEncode({
          'lastAttemptedBuild': buildNumber,
          'lastInstalledBuild': previousInstalled,
          'lastAttemptedVersion': versionName,
        }),
      );
    } catch (_) {
      // Penanda opsional; kegagalan penyimpanan tidak boleh menghalangi unduh.
    }
  }

  /// Pengguna memilih mencoba ulang secara manual dari dialog stale/loop.
  Future<void> clearInstallAttempt() => _safeDeleteAttempt();

  Future<void> _safeDeleteAttempt() async {
    try {
      await _markers.delete();
    } catch (_) {
      // Abaikan kegagalan penyimpanan penanda.
    }
  }

  Future<UpdateAttemptState?> _readAttemptState() async {
    try {
      final raw = await _markers.read();
      if (raw == null || raw.isEmpty) return null;
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return null;
      int? asInt(Object? value) {
        if (value is int) return value;
        if (value is String) return int.tryParse(value);
        return null;
      }

      return UpdateAttemptState(
        lastAttemptedBuild: asInt(decoded['lastAttemptedBuild']),
        lastInstalledBuild: asInt(decoded['lastInstalledBuild']),
        lastAttemptedVersion: decoded['lastAttemptedVersion'] is String
            ? decoded['lastAttemptedVersion'] as String
            : null,
      );
    } catch (_) {
      return null;
    }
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
      final base = _baseForUri(uri);
      final isFallback = _activeBase.isNotEmpty && base != _activeBase;
      if (isFallback && !await _baseHasRelease(base, info)) {
        lastError = AppUpdateException(
          'Server cadangan ($base) belum memuat rilis '
          '${info.latestVersion} build ${info.buildNumber}.',
        );
        continue;
      }
      try {
        final file = await _downloadFrom(
          info,
          uri,
          onProgress: onProgress,
          cancelToken: cancelToken,
        );
        if (base.isNotEmpty) _activeBase = base;
        return file;
      } on _DownloadCancelled {
        throw const AppUpdateException('Unduhan dibatalkan.');
      } on AppUpdateException catch (error) {
        if (error.message.contains('tidak lengkap')) rethrow;
        if (error.message.startsWith('Verifikasi SHA-256')) {
          // Server utama yang memberi manifest wajib cocok hash-nya. Server
          // cadangan bisa masih menyimpan rilis lama; lewati dan lanjut.
          if (!isFallback) rethrow;
          lastError = AppUpdateException(
            'Server cadangan ($base) menyimpan APK yang berbeda dengan rilis '
            '${info.latestVersion} build ${info.buildNumber}.',
          );
          continue;
        }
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

  /// Basis URL asal sebuah kandidat unduhan; string kosong bila URL absolut
  /// yang tidak cocok dengan basis mana pun.
  String _baseForUri(Uri uri) {
    for (final base in _bases) {
      if (uri.toString().startsWith('$base/')) return base;
    }
    return '';
  }

  /// True bila manifest server cadangan cocok dengan rilis yang diminta.
  /// Bila manifest tidak bisa dibaca, unduhan tetap dicoba (pemeriksaan akhir
  /// tetap memakai SHA-256).
  Future<bool> _baseHasRelease(String base, AppVersionInfo info) async {
    if (base.isEmpty || info.sha256.isEmpty) return true;
    try {
      final response = await _client
          .get(
            Uri.parse('$base$_releasePath'),
            headers: const {'accept': 'application/json'},
          )
          .timeout(requestTimeout);
      if (response.statusCode != 200 && response.statusCode != 201) {
        return true;
      }
      final decoded = jsonDecode(response.body);
      if (decoded is! Map<String, dynamic>) return true;
      final candidate = AppVersionInfo.fromJson(decoded);
      if (candidate.sha256.isEmpty) return true;
      return candidate.sha256 == info.sha256;
    } catch (_) {
      return true;
    }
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
