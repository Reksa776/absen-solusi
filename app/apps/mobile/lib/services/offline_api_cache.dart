import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;

/// Per-account encrypted snapshots for GET responses, used only when the API
/// cannot be reached. Never falls back for authentication or validation errors.
class OfflineApiCache {
  OfflineApiCache({FlutterSecureStorage? storage})
    : _storage = storage ?? const FlutterSecureStorage();

  final FlutterSecureStorage _storage;
  static const _prefix = 'absensi.api.snapshot.';
  static const _maxBodyBytes = 512 * 1024;

  String _key(Uri uri, String token) {
    final identity = sha256.convert(utf8.encode('$token\n$uri'));
    return '$_prefix$identity';
  }

  Future<http.Response?> read(Uri uri, String token) async {
    final raw = await _storage.read(key: _key(uri, token));
    if (raw == null) return null;
    try {
      final value = jsonDecode(raw) as Map<String, dynamic>;
      final headers = Map<String, String>.from(value['headers'] as Map);
      headers['x-absensi-offline-cache'] = '1';
      return http.Response(
        value['body'] as String,
        value['status'] as int,
        headers: headers,
        request: http.Request('GET', uri),
      );
    } catch (_) {
      await _storage.delete(key: _key(uri, token));
      return null;
    }
  }

  Future<void> write(Uri uri, String token, http.Response response) async {
    if (response.statusCode < 200 ||
        response.statusCode >= 300 ||
        response.bodyBytes.length > _maxBodyBytes ||
        !(response.headers['content-type']?.contains('application/json') ??
            false)) {
      return;
    }
    final safeHeaders = <String, String>{
      if (response.headers['content-type'] != null)
        'content-type': response.headers['content-type']!,
    };
    await _storage.write(
      key: _key(uri, token),
      value: jsonEncode({
        'status': response.statusCode,
        'headers': safeHeaders,
        'body': response.body,
      }),
    );
  }

  Future<void> clear() async {
    final values = await _storage.readAll();
    for (final key in values.keys.where((key) => key.startsWith(_prefix))) {
      await _storage.delete(key: key);
    }
  }
}
