import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../api/api_client.dart';
import '../core/connection_manager.dart';
import '../core/root_navigator.dart';
import '../models/session.dart';
import '../models/user.dart';
import '../models/workspace.dart';
import 'background_sync_service.dart';
import 'offline_visit_queue.dart';
import 'push_notification_service.dart';
import 'session_store.dart';

class AuthService extends ChangeNotifier {
  AuthService({
    required this.api,
    SessionStore? sessionStore,
    OfflineClientVisitQueue? visitQueue,
    BackgroundSessionSync? backgroundSync,
    PushSessionSync? pushSync,
    VoidCallback? onSessionCleared,
  }) : sessionStore = sessionStore ?? SessionStore(),
       visitQueue = visitQueue ?? OfflineClientVisitQueue(),
       backgroundSync = backgroundSync ?? const NoopBackgroundSessionSync(),
       pushNotifications = pushSync ?? const NoopPushSessionSync(),
       _onSessionCleared = onSessionCleared ?? resetRootNavigator;

  final ApiClient api;

  /// Penyimpanan aman profil sesi + verifier kredensial untuk mode offline.
  final SessionStore sessionStore;

  /// Antrean kunjungan client offline (termasuk dari halaman Login).
  final OfflineClientVisitQueue visitQueue;

  /// Menyalin kredensial ke SharedPreferences polos dan menyalakan
  /// foreground service sinkronisasi selama sesi aktif.
  final BackgroundSessionSync backgroundSync;

  /// Registrasi token FCM saat login/sesi dipulihkan dan penghapusannya saat
  /// logout. Implementasi nyata ada di [PushNotificationService].
  final PushSessionSync pushNotifications;

  /// Dipanggil setelah sesi lokal dihapus agar seluruh rute bertumpuk dibuang
  /// dan layar Login tampil di rute akar.
  final VoidCallback _onSessionCleared;
  SessionProfile? _profile;
  bool _loading = false;
  bool _busy = false;
  bool _offline = false;
  bool _syncingVisits = false;
  bool _syncingSubmissions = false;
  String? _error;

  SessionProfile? get profile => _profile;
  User? get user => _profile?.user;
  bool get isLoading => _loading;
  bool get isBusy => _busy;
  String? get error => _error;
  bool get isAuthenticated => _profile != null;

  /// True saat sesi dipulihkan/dimasuk dalam mode offline dan belum
  /// terverifikasi ulang ke server.
  bool get isOfflineSession => _offline;

  Workspace? get activeWorkspace {
    final current = _profile;
    if (current == null || current.activeTenantId == null) return null;
    for (final workspace in current.workspaces) {
      if (workspace.id == current.activeTenantId) return workspace;
    }
    return null;
  }

  Future<bool> restore() async {
    _loading = true;
    _error = null;
    notifyListeners();
    try {
      final token = await api.readToken();
      if (token == null || token.isEmpty) {
        _profile = null;
        _offline = false;
        return false;
      }
      try {
        final profile = await api.me();
        _profile = profile;
        _offline = false;
        await sessionStore.saveActive(profile);
        await _startPushSync();
        await _startBackgroundSync();
        unawaited(syncOfflineClientVisits());
        unawaited(syncOfflineSubmissions());
        return true;
      } on ApiException catch (error) {
        if (error.statusCode == 401 || error.statusCode == 403) {
          await api.clearToken();
          await sessionStore.clearActive();
          _profile = null;
          _offline = false;
          _error = messageForApiError(error);
          return false;
        }
        // Gangguan server selain penolakan sesi: pertahankan sesi lokal.
        return await _restoreStoredSession(error.message);
      } catch (error) {
        if (_isNetworkFailure(error)) {
          // Timeout / error jaringan / unreachable: jangan paksa logout.
          return await _restoreStoredSession(null);
        }
        _error = 'Tidak dapat memulihkan sesi. Periksa koneksi Anda.';
        _profile = null;
        _offline = false;
        return false;
      }
    } finally {
      _loading = false;
      notifyListeners();
    }
  }

  Future<bool> _restoreStoredSession(String? errorMessage) async {
    final stored = await sessionStore.readActive();
    if (stored == null) {
      _profile = null;
      _offline = false;
      _error = errorMessage;
      return false;
    }
    _profile = stored;
    _offline = true;
    _error = null;
    return true;
  }

  Future<bool> login(String email, String password) async {
    _busy = true;
    _error = null;
    notifyListeners();
    final trimmed = email.trim();
    try {
      final result = await api.login(trimmed, password);
      _profile = result;
      _offline = false;
      await sessionStore.saveAccount(profile: result, password: password);
      await _startPushSync();
      await _startBackgroundSync();
      unawaited(syncOfflineClientVisits());
      unawaited(syncOfflineSubmissions());
      return true;
    } on ApiException catch (error) {
      // Server sedang bermasalah (5xx/timeout gateway): coba login offline.
      if (error.statusCode >= 500 || error.statusCode == 408) {
        await _loginOffline(trimmed, password);
        return isAuthenticated;
      }
      _error = messageForApiError(error);
      return false;
    } catch (error) {
      if (_isNetworkFailure(error)) {
        await _loginOffline(trimmed, password);
        return isAuthenticated;
      }
      _error = 'Tidak dapat terhubung ke server. Periksa koneksi Anda.';
      return false;
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  /// Login offline hanya untuk akun yang pernah login di perangkat ini dan
  /// password-nya cocok dengan verifier lokal. Password asli tidak disimpan.
  Future<void> _loginOffline(String email, String password) async {
    final hasAccount = await sessionStore.hasAccount(email);
    if (!hasAccount) {
      _error = 'Login pertama kali membutuhkan koneksi ke server.';
      return;
    }
    final verified = await sessionStore.verifyCredential(
      email: email,
      password: password,
    );
    if (!verified) {
      _error = 'Email atau password salah.';
      return;
    }
    final stored = await sessionStore.readAccount(email);
    if (stored == null) {
      _error = 'Sesi offline untuk akun ini tidak tersedia.';
      return;
    }
    _profile = stored;
    _offline = true;
    _error = null;
  }

  /// Verifikasi ulang sesi ke server. Kegagalan jaringan tidak menghapus sesi.
  /// Bila server menjawab 401, ApiClient otomatis mencoba refresh token sekali
  /// sebelum menyerah; sesi lokal hanya dihapus bila sesi benar-benar dicabut.
  Future<void> refreshSession() async {
    if (!isAuthenticated || _busy) return;
    try {
      final profile = await api.me();
      final wasOffline = _offline;
      _profile = profile;
      _offline = false;
      _error = null;
      await sessionStore.saveActive(profile);
      if (wasOffline) {
        await _startPushSync();
        await _startBackgroundSync();
      }
      notifyListeners();
      unawaited(syncOfflineClientVisits());
      unawaited(syncOfflineSubmissions());
    } on ApiException catch (error) {
      if (error.statusCode == 401 || error.statusCode == 403) {
        await api.clearToken();
        await sessionStore.clearActive();
        _profile = null;
        _offline = false;
        _error = messageForApiError(error);
        notifyListeners();
      }
    } catch (error) {
      if (_isNetworkFailure(error) && !_offline) {
        _offline = true;
        notifyListeners();
      }
    }
  }

  /// Sinkronkan antrean kunjungan offline secara FIFO. Tanpa sesi aktif,
  /// item dibiarkan PENDING (menunggu login) dan tidak dianggap gagal.
  Future<int> syncOfflineClientVisits({bool retryFailed = false}) async {
    if (!isAuthenticated || _offline || _syncingVisits) return 0;
    _syncingVisits = true;
    try {
      final pending = await visitQueue.pending();
      final failed = retryFailed ? await visitQueue.failed() : const [];
      if (pending.isEmpty && failed.isEmpty) return 0;
      final synced = await visitQueue.sync(
        (entry) => api.syncOfflineClientVisit(entry),
        retryFailed: retryFailed,
        isPermanentFailure: isPermanentSyncError,
      );
      if (synced > 0) notifyListeners();
      return synced;
    } catch (_) {
      return 0;
    } finally {
      _syncingVisits = false;
    }
  }

  /// Sinkronkan semua pengajuan karyawan yang diantrikan saat API tidak ada.
  /// Hanya sesi yang sudah diverifikasi server boleh mengirim antrean.
  Future<int> syncOfflineSubmissions({bool retryFailed = false}) async {
    if (!isAuthenticated || _offline || _syncingSubmissions) return 0;
    final queue = api.submissionQueue;
    _syncingSubmissions = true;
    try {
      final pending = await queue.pending();
      final failed = retryFailed ? await queue.failed() : const [];
      if (pending.isEmpty && failed.isEmpty) return 0;
      final synced = await queue.sync(
        api.syncOfflineSubmission,
        retryFailed: retryFailed,
        isPermanentFailure: isPermanentSyncError,
      );
      if (synced > 0) notifyListeners();
      return synced;
    } catch (_) {
      return 0;
    } finally {
      _syncingSubmissions = false;
    }
  }

  Future<bool> switchWorkspace(String workspaceId) async {
    _busy = true;
    _error = null;
    notifyListeners();
    try {
      await api.switchWorkspace(workspaceId);
      _profile = await api.me();
      return true;
    } on ApiException catch (error) {
      _error = messageForApiError(error);
      return false;
    } catch (_) {
      _error = 'Gagal berpindah workspace.';
      return false;
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  /// Batas waktu pembersihan server saat logout. UI tidak pernah menunggu
  /// jaringan lebih lama dari ini.
  static const Duration remoteLogoutTimeout = Duration(seconds: 3);

  /// Logout dua fase: sesi lokal diputus seketika (tanpa menunggu jaringan),
  /// lalu token push & sesi server dibersihkan di latar belakang.
  Future<void> logout() async {
    if (_busy) return;
    _busy = true;
    notifyListeners();

    // Kredensial disalin lebih dulu karena penyimpanan lokal langsung dihapus;
    // pembersihan server memakai nilai ini, bukan membaca storage lagi.
    String? accessToken;
    try {
      accessToken = await api.readToken();
    } catch (error) {
      debugPrint('Token sesi tidak terbaca saat logout: $error');
    }
    final pushToken = pushNotifications.token;

    // 1) Putus sesi lokal secara atomik: state memori, storage, dan sinkron
    //    latar. Semua langkah ini lokal sehingga tidak menunggu jaringan.
    _profile = null;
    _offline = false;
    _error = null;
    _busy = false;
    try {
      await api.clearToken();
    } catch (error) {
      debugPrint('Penyimpanan token tidak dapat dibersihkan: $error');
    }
    try {
      await sessionStore.clearActive();
    } catch (error) {
      debugPrint('Sesi lokal tidak dapat dibersihkan: $error');
    }
    try {
      await backgroundSync.stop();
    } catch (error) {
      debugPrint('Sinkronisasi latar tidak dapat dihentikan: $error');
    }
    notifyListeners();

    // 2) Reset tumpukan rute: layar Login tampil tanpa jeda dan tombol Back
    //    keluar dari aplikasi, bukan kembali ke Beranda/Profil.
    _onSessionCleared();

    // 3) Hapus token FCM & sesi server di latar belakang dengan batas waktu.
    if (accessToken == null || accessToken.isEmpty) return;
    unawaited(
      _purgeRemoteSession(accessToken: accessToken, pushToken: pushToken),
    );
  }

  Future<void> _purgeRemoteSession({
    required String accessToken,
    required String? pushToken,
  }) async {
    debugPrint(
      'Logout: pembersihan server dimulai '
      '(token push: ${pushToken == null ? 'tidak ada' : 'ada'}).',
    );
    try {
      await pushNotifications
          .unregister(api, accessToken: accessToken, pushToken: pushToken)
          .timeout(remoteLogoutTimeout);
    } catch (error) {
      debugPrint('Penghapusan token push saat logout gagal: $error');
    }
    try {
      await api.logout(accessToken: accessToken).timeout(remoteLogoutTimeout);
    } catch (error) {
      debugPrint('Sesi server tidak dapat diakhiri: $error');
    }
  }

  void clearError() {
    _error = null;
    notifyListeners();
  }

  Future<void> _startPushSync() async {
    try {
      await pushNotifications.register(api);
    } catch (error) {
      debugPrint('Registrasi push notification gagal: $error');
    }
  }

  Future<void> _startBackgroundSync() async {
    try {
      await backgroundSync.start(api);
    } catch (error) {
      debugPrint('Sinkronisasi latar gagal dimulai: $error');
    }
  }
}

bool _isNetworkFailure(Object error) {
  return error is ConnectionUnavailableException ||
      error is SocketException ||
      error is HandshakeException ||
      error is TlsException ||
      error is TimeoutException ||
      error is HttpException ||
      error is http.ClientException;
}

String messageForApiError(ApiException error) {
  switch (error.code) {
    case 'SAVED_OFFLINE':
      return 'Disimpan di perangkat. Akan dikirim otomatis saat koneksi pulih.';
    case 'INVALID_CREDENTIALS':
      return 'Email atau password salah.';
    case 'RATE_LIMITED':
      return 'Terlalu banyak percobaan. Coba lagi nanti.';
    case 'UNAUTHENTICATED':
      return 'Sesi berakhir. Silakan login kembali.';
    case 'WORKSPACE_FORBIDDEN':
      return 'Workspace tidak tersedia untuk akun ini.';
    case 'GEOFENCE_VIOLATION':
      return 'Anda berada di luar radius kantor.';
    case 'ACCURACY_TOO_LOW':
      return 'Akurasi GPS belum cukup. Tunggu GPS lebih baik.';
    case 'MOCK_LOCATION_DETECTED':
      return 'Mock location terdeteksi. Matikan aplikasi lokasi palsu.';
    case 'ALREADY_CHECKED_IN':
      return 'Masih ada sesi check-in yang belum check-out.';
    case 'OPEN_SESSION_CHECKOUT_REQUIRED':
      return 'Sesi check-in kemarin belum check-out. Selesaikan Presensi Keluar terlebih dahulu.';
    case 'DEVICE_REQUIRED':
      return 'Identitas perangkat tidak terbaca. Login ulang dari aplikasi.';
    case 'IDEMPOTENCY_KEY_REQUIRED':
    case 'INVALID_IDEMPOTENCY_KEY':
      return 'Permintaan absensi tidak valid. Coba lagi.';
    case 'IDEMPOTENCY_CONFLICT':
      return 'Permintaan absensi bentrok. Muat ulang status absensi.';
    case 'INVALID_PHOTO':
      return 'Foto tidak valid. Ambil ulang foto selfie.';
    case 'ALREADY_CHECKED_OUT':
      return 'Anda sudah check-out hari ini.';
    case 'NOT_CHECKED_IN':
      return 'Anda belum check-in hari ini.';
    case 'OFFICE_NOT_CONFIGURED':
      return 'Lokasi kantor belum dikonfigurasi admin.';
    case 'WINDOW_EXCEEDED':
      return 'Revisi hanya bisa diajukan maksimal 7 hari ke belakang.';
    case 'FUTURE_TIMESTAMP':
      return 'Tanggal revisi tidak boleh di masa depan.';
    case 'REVISION_LIMIT_EXCEEDED':
      return 'Batas pengajuan revisi bulan ini sudah tercapai.';
    case 'REVISION_ALREADY_EXISTS':
      return 'Sudah ada pengajuan revisi untuk absensi ini.';
    case 'PAYROLL_PERIOD_LOCKED':
      return 'Periode absensi ini sudah dikunci karena payroll sudah difinalkan.';
    case 'ALASAN_TOO_SHORT':
      return 'Alasan revisi minimal 10 karakter.';
    case 'ALASAN_TOO_LONG':
      return 'Alasan revisi terlalu panjang.';
    case 'ATTENDANCE_LOG_FORBIDDEN':
      return 'Absensi yang dipilih tidak dapat direvisi.';
    case 'REQUEST_TYPE_MISMATCH':
      return 'Tipe revisi tidak sesuai dengan absensi yang dipilih.';
    case 'INVALID_PROOF':
      return 'Bukti harus berupa JPEG, PNG, WebP, atau PDF maksimal 5 MB.';
    default:
      return error.message;
  }
}
