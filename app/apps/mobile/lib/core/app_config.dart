import 'package:flutter/services.dart';

/// Error konfigurasi yang harus ditampilkan jelas kepada pengguna/QA.
class AppConfigException implements Exception {
  const AppConfigException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Konfigurasi endpoint dibaca dari file `.env` yang di-bundle sebagai asset.
class ApiEndpointConfig {
  const ApiEndpointConfig({
    required this.publicUrl,
    required this.localUrl,
    this.probeTimeout = const Duration(seconds: 4),
    this.requestTimeout = const Duration(seconds: 8),
    this.uploadTimeout = const Duration(seconds: 25),
  });

  final String? publicUrl;
  final String? localUrl;
  final Duration probeTimeout;
  final Duration requestTimeout;
  final Duration uploadTimeout;

  String get defaultBaseUrl => publicUrl ?? localUrl!;

  bool get hasPublic => publicUrl != null;
  bool get hasLocal => localUrl != null;
}

Map<String, String> parseDotEnv(String input) {
  final values = <String, String>{};
  for (final rawLine in input.split(RegExp(r'\r?\n'))) {
    var line = rawLine.trim();
    if (line.isEmpty || line.startsWith('#')) continue;
    if (line.startsWith('export ')) line = line.substring(7).trim();
    final index = line.indexOf('=');
    if (index <= 0) continue;
    final key = line.substring(0, index).trim();
    var value = line.substring(index + 1).trim();
    if (value.length >= 2 &&
        ((value.startsWith('"') && value.endsWith('"')) ||
            (value.startsWith("'") && value.endsWith("'")))) {
      value = value.substring(1, value.length - 1);
    }
    // Komentar inline hanya untuk nilai tanpa kutip (mis. `http://x # note`).
    final comment = value.indexOf(' #');
    if (comment >= 0) value = value.substring(0, comment).trim();
    values[key] = value;
  }
  return values;
}

bool _isLoopback(String host) {
  final lower = host.toLowerCase();
  return lower == 'localhost' ||
      lower == '127.0.0.1' ||
      lower == '::1' ||
      lower == '10.0.2.2';
}

bool _isPrivateLanHost(String host) {
  if (_isLoopback(host)) return true;
  final lower = host.toLowerCase();
  if (lower.endsWith('.local') || lower.endsWith('.lan')) return true;
  final parts = lower.split('.');
  if (parts.length != 4) return false;
  final octets = parts.map(int.tryParse).toList(growable: false);
  if (octets.any((value) => value == null || value < 0 || value > 255)) {
    return false;
  }
  final a = octets[0]!;
  final b = octets[1]!;
  if (a == 10) return true;
  if (a == 192 && b == 168) return true;
  if (a == 172 && b >= 16 && b <= 31) return true;
  if (a == 169 && b == 254) return true;
  return false;
}

String? _parseEndpoint(
  String envName,
  String raw, {
  required bool requireHttpsOrPrivateLan,
}) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return null;
  var candidate = trimmed;
  while (candidate.endsWith('/')) {
    candidate = candidate.substring(0, candidate.length - 1);
  }
  final uri = Uri.tryParse(candidate);
  if (uri == null || !uri.hasScheme || uri.host.isEmpty) {
    throw AppConfigException(
      '$envName tidak valid: "$raw". Gunakan URL lengkap, misalnya https://host:port.',
    );
  }
  final scheme = uri.scheme.toLowerCase();
  if (scheme != 'http' && scheme != 'https') {
    throw AppConfigException('$envName harus memakai http:// atau https://.');
  }
  if (uri.hasQuery || uri.hasFragment) {
    throw AppConfigException('$envName tidak boleh berisi query atau fragment.');
  }
  if (requireHttpsOrPrivateLan) {
    if (scheme == 'http' && !_isPrivateLanHost(uri.host)) {
      throw AppConfigException(
        '$envName wajib HTTPS untuk host publik. HTTP hanya diizinkan untuk '
        'host jaringan lokal kantor (10.x, 172.16-31.x, 192.168.x, localhost).',
      );
    }
  } else if (scheme != 'https') {
    throw AppConfigException(
      'API_PUBLIC_URL wajib memakai HTTPS. Gunakan API_LOCAL_URL untuk HTTP LAN.',
    );
  }
  return candidate;
}

ApiEndpointConfig validateApiEnv(Map<String, String> env) {
  final publicRaw = env['API_PUBLIC_URL'] ?? '';
  final localRaw = env['API_LOCAL_URL'] ?? '';
  final publicUrl = _parseEndpoint(
    'API_PUBLIC_URL',
    publicRaw,
    requireHttpsOrPrivateLan: false,
  );
  final localUrl = _parseEndpoint(
    'API_LOCAL_URL',
    localRaw,
    requireHttpsOrPrivateLan: true,
  );
  if (publicUrl == null && localUrl == null) {
    throw const AppConfigException(
      'API_PUBLIC_URL dan API_LOCAL_URL kosong atau tidak valid. '
      'Isi minimal salah satu di file apps/mobile/.env '
      '(salin dari apps/mobile/.env.example).',
    );
  }
  return ApiEndpointConfig(publicUrl: publicUrl, localUrl: localUrl);
}

class AppConfig {
  const AppConfig._();

  static const String envAssetPath = '.env';
  static ApiEndpointConfig? endpointConfig;
  static String? configurationError;

  static const double accuracyThresholdMeters = 100;

  /// URL dasar aktif untuk komponen non-ApiClient (mis. pemeriksa update).
  static String get apiBaseUrl => endpointConfig?.defaultBaseUrl ?? '';

  static Future<ApiEndpointConfig> load({String? envContent}) async {
    try {
      final content = envContent ?? await rootBundle.loadString(envAssetPath);
      final config = validateApiEnv(parseDotEnv(content));
      endpointConfig = config;
      configurationError = null;
      return config;
    } on AppConfigException catch (error) {
      endpointConfig = null;
      configurationError = error.message;
      rethrow;
    } catch (_) {
      const message =
          'File .env gagal dibaca. Pastikan apps/mobile/.env ada dan '
          'sudah ditambahkan ke asset build (salin dari .env.example).';
      endpointConfig = null;
      configurationError = message;
      throw const AppConfigException(message);
    }
  }

  /// Validasi isi `.env` tanpa membaca asset (dipakai unit test).
  static ApiEndpointConfig fromEnvContent(String content) {
    return validateApiEnv(parseDotEnv(content));
  }
}
