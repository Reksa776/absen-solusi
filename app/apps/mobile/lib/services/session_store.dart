import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../models/session.dart';

/// Penyimpanan kunci-nilai untuk sesi; implementasi nyata memakai
/// `flutter_secure_storage`, implementasi memori dipakai pengujian.
abstract class SessionKeyValueStore {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
}

class SecureSessionKeyValueStore implements SessionKeyValueStore {
  SecureSessionKeyValueStore({FlutterSecureStorage? storage})
    : _storage = storage ?? const FlutterSecureStorage();

  final FlutterSecureStorage _storage;

  @override
  Future<String?> read(String key) => _storage.read(key: key);

  @override
  Future<void> write(String key, String value) =>
      _storage.write(key: key, value: value);

  @override
  Future<void> delete(String key) => _storage.delete(key: key);
}

class MemorySessionKeyValueStore implements SessionKeyValueStore {
  final Map<String, String> _values = {};

  @override
  Future<String?> read(String key) async => _values[key];

  @override
  Future<void> write(String key, String value) async {
    _values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    _values.remove(key);
  }
}

/// Menyimpan profil sesi aktif (user, workspace, role, tenant aktif) dan hash
/// kredensial offline per email. Password tidak pernah disimpan apa adanya;
/// hanya hash HMAC-SHA256 berulang dengan salt acak per akun.
class SessionStore {
  SessionStore({SessionKeyValueStore? storage})
    : _storage = storage ?? _defaultStorage();

  /// Platform channel secure storage tidak pernah menjawab di lingkungan test,
  /// jadi test memakai penyimpanan memori kecuali injeksi eksplisit diberikan.
  static SessionKeyValueStore _defaultStorage() {
    final isTest =
        const bool.fromEnvironment('FLUTTER_TEST') ||
        Platform.environment.containsKey('FLUTTER_TEST');
    return isTest ? MemorySessionKeyValueStore() : SecureSessionKeyValueStore();
  }

  static const _accountsKey = 'absensi.session.accounts.v1';
  static const _activeKey = 'absensi.session.active.v1';
  static const _hashIterations = 4096;

  final SessionKeyValueStore _storage;

  String _normalize(String email) => email.trim().toLowerCase();

  Future<Map<String, Map<String, dynamic>>> _readAccounts() async {
    try {
      final raw = await _storage.read(_accountsKey);
      if (raw == null || raw.isEmpty) return {};
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return {};
      final result = <String, Map<String, dynamic>>{};
      decoded.forEach((key, value) {
        if (value is Map<String, dynamic>) result[key] = value;
      });
      return result;
    } catch (_) {
      return {};
    }
  }

  Future<void> _writeAccounts(Map<String, Map<String, dynamic>> accounts) async {
    await _storage.write(_accountsKey, jsonEncode(accounts));
  }

  /// Profil sesi terakhir yang aktif. Tidak membaca jaringan.
  Future<SessionProfile?> readActive() async {
    try {
      final email = await _storage.read(_activeKey);
      if (email == null || email.isEmpty) return null;
      return await readAccount(email);
    } catch (_) {
      return null;
    }
  }

  Future<SessionProfile?> readAccount(String email) async {
    final accounts = await _readAccounts();
    final record = accounts[_normalize(email)];
    final profile = record?['profile'];
    if (profile is! Map<String, dynamic>) return null;
    try {
      return SessionProfile.fromJson(profile);
    } catch (_) {
      return null;
    }
  }

  Future<bool> hasAccount(String email) async {
    final accounts = await _readAccounts();
    return accounts.containsKey(_normalize(email));
  }

  /// Simpan akun baru setelah login online: profil + verifier password offline.
  Future<void> saveAccount({
    required SessionProfile profile,
    required String password,
  }) async {
    try {
      final email = _normalize(profile.user.email);
      if (email.isEmpty) return;
      final accounts = await _readAccounts();
      final salt = _randomSalt();
      accounts[email] = {
        'profile': profile.toJson(),
        'salt': salt,
        'hash': _hashPassword(password, salt),
      };
      await _writeAccounts(accounts);
      await _storage.write(_activeKey, email);
    } catch (_) {
      // Penyimpanan tidak tersedia: sesi online tetap berjalan.
    }
  }

  /// Simpan/mutakhirkan profil aktif tanpa mengubah verifier password.
  Future<void> saveActive(SessionProfile profile) async {
    try {
      final email = _normalize(profile.user.email);
      if (email.isEmpty) return;
      final accounts = await _readAccounts();
      final existing = accounts[email];
      accounts[email] = {
        'profile': profile.toJson(),
        'salt': existing?['salt'] ?? '',
        'hash': existing?['hash'] ?? '',
      };
      await _writeAccounts(accounts);
      await _storage.write(_activeKey, email);
    } catch (_) {
      // Penyimpanan tidak tersedia: sesi online tetap berjalan.
    }
  }

  /// Dipanggil saat logout atau server menolak token (401/403). Kredensial
  /// akun tetap disimpan agar login offline masih bisa dipakai bila perlu.
  Future<void> clearActive() async {
    try {
      await _storage.delete(_activeKey);
    } catch (_) {
      // Abaikan kegagalan penyimpanan saat pembersihan sesi.
    }
  }

  Future<bool> verifyCredential({
    required String email,
    required String password,
  }) async {
    final accounts = await _readAccounts();
    final record = accounts[_normalize(email)];
    if (record == null) return false;
    final salt = record['salt'];
    final hash = record['hash'];
    if (salt is! String || hash is! String || salt.isEmpty || hash.isEmpty) {
      return false;
    }
    return _constantTimeEquals(hash, _hashPassword(password, salt));
  }

  String _randomSalt() {
    final random = Random.secure();
    final bytes = List<int>.generate(16, (_) => random.nextInt(256));
    return base64UrlEncode(bytes);
  }

  String _hashPassword(String password, String salt) {
    final hmac = Hmac(sha256, utf8.encode(salt));
    var digest = hmac.convert(utf8.encode(password)).bytes;
    for (var index = 1; index < _hashIterations; index += 1) {
      digest = hmac.convert(digest).bytes;
    }
    return base64UrlEncode(digest);
  }

  bool _constantTimeEquals(String left, String right) {
    if (left.length != right.length) return false;
    var diff = 0;
    for (var index = 0; index < left.length; index += 1) {
      diff |= left.codeUnitAt(index) ^ right.codeUnitAt(index);
    }
    return diff == 0;
  }
}
