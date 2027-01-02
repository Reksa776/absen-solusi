import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:http_parser/http_parser.dart';

import '../core/app_config.dart';
import '../core/connection_manager.dart';
import '../models/attendance_log.dart';
import '../models/broadcast.dart';
import '../models/client_visit.dart';
import '../models/correction.dart';
import '../models/leave.dart';
import '../models/employee_request.dart';
import '../models/in_app_notification.dart';
import '../models/member_device.dart';
import '../models/office_location.dart';
import '../models/offline_attendance.dart';
import '../models/offline_client_visit.dart';
import '../models/offline_submission.dart';
import '../models/overtime_schedule.dart';
import '../models/organization.dart';
import '../models/profile_photo.dart';
import '../models/schedule.dart';
import '../models/session.dart';
import '../models/warning_letter.dart';
import '../models/work_permit.dart';
import '../models/work_plan.dart';
import '../services/device_identity_service.dart';
import '../services/offline_attendance_queue.dart';
import '../services/offline_api_cache.dart';
import '../services/offline_submission_queue.dart';
import '../services/token_store.dart';

class ApiException implements Exception {
  const ApiException(this.statusCode, this.code, this.message);

  final int statusCode;
  final String code;
  final String message;

  @override
  String toString() => '$code ($statusCode): $message';
}

class ApiClient {
  ApiClient({
    http.Client? client,
    TokenStore? tokenStore,
    String? baseUrl,
    DeviceIdentityService? deviceIdentityService,
    ConnectionManager? connection,
    ApiEndpointConfig? endpointConfig,
    OfflineSubmissionQueue? submissionQueue,
    OfflineApiCache? offlineCache,
  }) : _tokenStore = tokenStore ?? SecureTokenStore(),
       _deviceIdentityService =
           deviceIdentityService ?? DeviceIdentityService(),
       submissionQueue = submissionQueue ?? OfflineSubmissionQueue(),
       _offlineCache = offlineCache ?? OfflineApiCache() {
    final inner = client ?? http.Client();
    if (connection != null) {
      _connection = connection;
      _client = RoutingHttpClient(inner: inner, connection: connection);
      _fixedBaseUrl = null;
    } else if (endpointConfig != null) {
      final manager = ConnectionManager(
        config: endpointConfig,
        probeClient: inner,
      );
      _connection = manager;
      _client = RoutingHttpClient(inner: inner, connection: manager);
      _fixedBaseUrl = null;
    } else if (baseUrl != null && baseUrl.trim().isNotEmpty) {
      _connection = null;
      _client = inner;
      _fixedBaseUrl = baseUrl.trim().replaceAll(RegExp(r'/+$'), '');
    } else if (AppConfig.endpointConfig != null) {
      final manager = ConnectionManager(
        config: AppConfig.endpointConfig!,
        probeClient: inner,
      );
      _connection = manager;
      _client = RoutingHttpClient(inner: inner, connection: manager);
      _fixedBaseUrl = null;
    } else {
      _connection = null;
      _client = inner;
      _fixedBaseUrl = '';
    }
  }

  late final http.Client _client;
  late final TokenStore _tokenStore;
  late final DeviceIdentityService _deviceIdentityService;
  final OfflineSubmissionQueue submissionQueue;
  final OfflineApiCache _offlineCache;
  late final ConnectionManager? _connection;
  late final String? _fixedBaseUrl;

  ConnectionManager? get connection => _connection;

  String get baseUrl {
    final connection = _connection;
    if (connection != null) return connection.activeBaseUrl;
    return _fixedBaseUrl ?? '';
  }

  Future<DeviceIdentity> resolveDeviceIdentity() =>
      _deviceIdentityService.resolve();

  Future<String?> readToken() => _tokenStore.read();

  Future<String?>? _refreshInFlight;

  /// Perpanjang sesi di server (sliding renewal). Mengembalikan token aktif,
  /// atau null bila sesi sudah dicabut/tidak valid. Permintaan paralel berbagi
  /// satu panggilan refresh agar tidak saling menimpa.
  Future<String?> tryRefreshSession() {
    final inFlight = _refreshInFlight;
    if (inFlight != null) return inFlight;
    final future = _performRefreshSession();
    _refreshInFlight = future.whenComplete(() {
      _refreshInFlight = null;
    });
    return _refreshInFlight!;
  }

  Future<String?> _performRefreshSession() async {
    final token = await _tokenStore.read();
    if (token == null || token.isEmpty) return null;
    final identity = await _deviceIdentityService.resolve();
    final response = await _client.post(
      Uri.parse('$baseUrl/api/auth/refresh'),
      headers: {'authorization': 'Bearer $token', ...identity.headers},
    );
    if (response.statusCode == 401 || response.statusCode == 403) return null;
    final json = _decodeObject(response);
    final next = json['token'];
    if (next is String && next.isNotEmpty && next != token) {
      await _tokenStore.write(next);
    }
    return next is String && next.isNotEmpty ? next : token;
  }

  String _bearerToken(Map<String, String> headers) {
    final authorization = headers['authorization'] ?? '';
    return authorization.startsWith('Bearer ') ? authorization.substring(7) : '';
  }

  /// Coba refresh sekali; kegagalan jaringan tidak melempar error ke pemanggil
  /// agar respons 401 asli tetap dilaporkan.
  Future<String?> _tryRefreshForRetry() async {
    try {
      return await tryRefreshSession();
    } catch (_) {
      return null;
    }
  }

  Future<void> clearToken() async {
    await _tokenStore.clear();
    try {
      await _offlineCache.clear();
    } catch (_) {
      // Best effort: a storage plugin failure must not block local logout.
    }
  }

  Future<AuthResult> login(String email, String password) async {
    final identity = await _deviceIdentityService.resolve();
    final response = await _client.post(
      Uri.parse('$baseUrl/api/auth/login'),
      headers: {
        'content-type': 'application/json',
        'x-auth-mode': 'bearer',
        ...identity.headers,
      },
      body: jsonEncode({'email': email, 'password': password}),
    );
    final json = _decodeObject(response);
    final result = AuthResult.fromJson(json);
    if (result.token.isEmpty) {
      throw const ApiException(
        500,
        'INVALID_RESPONSE',
        'Token login tidak diterima',
      );
    }
    await _tokenStore.write(result.token);
    return result;
  }

  Future<SessionProfile> me() async {
    final response = await _get(
      Uri.parse('$baseUrl/api/auth/me'),
      headers: await _authHeaders(),
    );
    return SessionProfile.fromJson(_decodeObject(response));
  }

  Future<SwitchWorkspaceResult> switchWorkspace(String workspaceId) async {
    final response = await _client.post(
      Uri.parse('$baseUrl/api/auth/active-workspace'),
      headers: await _authHeaders(json: true),
      body: jsonEncode({'workspaceId': workspaceId}),
    );
    final result = SwitchWorkspaceResult.fromJson(_decodeObject(response));
    try {
      await _offlineCache.clear();
    } catch (_) {
      // The workspace switch succeeds independently of cache cleanup.
    }
    return result;
  }

  /// [accessToken] dipakai saat logout: penyimpanan lokal sudah dihapus lebih
  /// dulu agar UI tidak menunggu jaringan, jadi token dikirim eksplisit.
  Future<void> logout({String? accessToken}) async {
    final response = await _client.post(
      Uri.parse('$baseUrl/api/auth/logout'),
      headers: await _authHeaders(accessToken: accessToken),
    );
    if (response.statusCode >= 400) {
      _decodeObject(response);
    }
    await _tokenStore.clear();
  }

  Future<http.Response> _get(Uri uri, {Map<String, String>? headers}) async {
    final requestHeaders = headers ?? await _authHeaders();
    // Cache offline tidak dipakai untuk verifikasi sesi; respons server tetap
    // otoritatif. Bila 401, coba refresh token sekali lalu ulangi request.
    final skipCache = uri.path.endsWith('/api/auth/me');
    var token = _bearerToken(requestHeaders);
    try {
      var response = await _client.get(uri, headers: requestHeaders);
      if (response.statusCode == 401 && token.isNotEmpty) {
        final refreshed = await _tryRefreshForRetry();
        if (refreshed != null) {
          final retryHeaders = await _authHeaders();
          token = _bearerToken(retryHeaders);
          response = await _client.get(uri, headers: retryHeaders);
        }
      }
      if (skipCache) return response;
      if (response.statusCode >= 200 &&
          response.statusCode < 300 &&
          token.isNotEmpty) {
        try {
          await _offlineCache.write(uri, token, response);
        } catch (_) {
          // Cache failure must not turn a successful live response into error.
        }
      }
      if (response.statusCode >= 500 && token.isNotEmpty) {
        return await _readCached(uri, token) ?? response;
      }
      return response;
    } catch (error) {
      final networkFailure =
          error is SocketException ||
          error is ConnectionUnavailableException ||
          error is TlsException ||
          error is TimeoutException ||
          error is HttpException ||
          error is http.ClientException;
      if (!networkFailure || token.isEmpty || skipCache) rethrow;
      final cached = await _readCached(uri, token);
      if (cached != null) return cached;
      rethrow;
    }
  }

  Future<http.Response?> _readCached(Uri uri, String token) async {
    try {
      return await _offlineCache.read(uri, token);
    } catch (_) {
      return null;
    }
  }

  Future<OfficeLocation?> activeOffice() async {
    final offices = await activeOffices();
    return offices.isEmpty ? null : offices.first;
  }

  Future<List<OfficeLocation>> activeOffices() async {
    final response = await _get(
      Uri.parse('$baseUrl/api/attendance/office'),
      headers: await _authHeaders(),
    );
    final json = _decodeObject(response);
    final offices = json['offices'];
    if (offices is List) {
      return offices
          .whereType<Map<String, dynamic>>()
          .map(OfficeLocation.fromJson)
          .toList(growable: false);
    }
    final office = json['office'];
    return office is Map<String, dynamic>
        ? [OfficeLocation.fromJson(office)]
        : const [];
  }

  Future<AttendanceLog> checkIn({
    required double latitude,
    required double longitude,
    required double accuracyMeters,
    required bool isMockLocation,
    required Uint8List photoBytes,
    required String deviceInfo,
    String workMode = 'OFFICE',
    String? outOfTownReason,
    String? locationNote,
    List<String> workPlanItems = const [],
    DateTime? clientCapturedAt,
    String? idempotencyKey,
  }) {
    return _record(
      'check-in',
      latitude: latitude,
      longitude: longitude,
      accuracyMeters: accuracyMeters,
      isMockLocation: isMockLocation,
      photoBytes: photoBytes,
      deviceInfo: deviceInfo,
      workMode: workMode,
      outOfTownReason: outOfTownReason,
      locationNote: locationNote,
      workPlanItems: workPlanItems,
      clientCapturedAt: clientCapturedAt,
      idempotencyKey: idempotencyKey,
    );
  }

  Future<AttendanceLog> checkOut({
    required double latitude,
    required double longitude,
    required double accuracyMeters,
    required bool isMockLocation,
    required Uint8List photoBytes,
    required String deviceInfo,
    String workMode = 'OFFICE',
    String? outOfTownReason,
    String? locationNote,
    DateTime? clientCapturedAt,
    String? idempotencyKey,
  }) {
    return _record(
      'check-out',
      latitude: latitude,
      longitude: longitude,
      accuracyMeters: accuracyMeters,
      isMockLocation: isMockLocation,
      photoBytes: photoBytes,
      deviceInfo: deviceInfo,
      workMode: workMode,
      outOfTownReason: outOfTownReason,
      locationNote: locationNote,
      clientCapturedAt: clientCapturedAt,
      idempotencyKey: idempotencyKey,
    );
  }

  Future<AttendanceLog> _record(
    String action, {
    required double latitude,
    required double longitude,
    required double accuracyMeters,
    required bool isMockLocation,
    required Uint8List photoBytes,
    required String deviceInfo,
    String workMode = 'OFFICE',
    String? outOfTownReason,
    String? locationNote,
    List<String> workPlanItems = const [],
    DateTime? clientCapturedAt,
    String? idempotencyKey,
  }) async {
    final request = http.MultipartRequest(
      'POST',
      Uri.parse('$baseUrl/api/attendance/$action'),
    );
    request.headers.addAll(await _authHeaders());
    // Check-in/out mobile online selalu membawa Idempotency-Key unik.
    request.headers['idempotency-key'] =
        idempotencyKey ?? createIdempotencyKey();
    final capturedAt = (clientCapturedAt ?? DateTime.now()).toUtc();
    request.fields.addAll({
      'latitude': '$latitude',
      'longitude': '$longitude',
      'accuracy_meters': '$accuracyMeters',
      'is_mock_location': '$isMockLocation',
      'client_captured_at': capturedAt.toIso8601String(),
      'device_info': deviceInfo,
      'work_mode': workMode,
      if (workMode == 'OUT_OF_TOWN' && outOfTownReason != null)
        'out_of_town_reason': outOfTownReason,
      if (locationNote != null && locationNote.trim().isNotEmpty)
        'location_note': locationNote.trim(),
      if (workPlanItems.isNotEmpty)
        'work_plan_items': jsonEncode(workPlanItems),
    });
    request.files.add(
      http.MultipartFile.fromBytes(
        'photo',
        photoBytes,
        filename: 'attendance.jpg',
        contentType: MediaType('image', 'jpeg'),
      ),
    );
    final streamed = await _client.send(request);
    final response = await http.Response.fromStream(streamed);
    return AttendanceLog.fromJson(_decodeObject(response));
  }

  Future<AttendanceLog> syncOfflineAttendance(
    OfflineAttendanceEntry entry,
  ) async {
    final action = entry.type == 'CHECK_IN' ? 'check-in' : 'check-out';
    final request = http.MultipartRequest(
      'POST',
      Uri.parse('$baseUrl/api/attendance/$action'),
    );
    request.headers.addAll(await _authHeaders());
    // Identitas perangkat yang tersimpan saat offline dikirim ulang apa adanya.
    request.headers.addAll(entry.deviceHeaders);
    request.headers['idempotency-key'] = entry.idempotencyKey;
    request.fields.addAll({
      'latitude': '${entry.latitude}',
      'longitude': '${entry.longitude}',
      'accuracy_meters': '${entry.accuracyMeters}',
      'is_mock_location': '${entry.isMockLocation}',
      'client_captured_at': entry.clientCapturedAt.toUtc().toIso8601String(),
      'device_info': 'offline-queue',
      'work_mode': entry.workMode,
      if (entry.workMode == 'OUT_OF_TOWN' && entry.outOfTownReason != null)
        'out_of_town_reason': entry.outOfTownReason!,
      if (entry.locationNote != null && entry.locationNote!.trim().isNotEmpty)
        'location_note': entry.locationNote!.trim(),
      if (entry.workPlanItems.isNotEmpty)
        'work_plan_items': jsonEncode(entry.workPlanItems),
    });
    request.files.add(
      await http.MultipartFile.fromPath(
        'photo',
        entry.photoPath,
        filename: 'attendance.jpg',
        contentType: MediaType('image', 'jpeg'),
      ),
    );
    final streamed = await _client.send(request);
    final response = await http.Response.fromStream(streamed);
    return AttendanceLog.fromJson(_decodeObject(response));
  }

  Future<List<AttendanceLog>> attendanceHistory({
    DateTime? from,
    DateTime? to,
  }) async {
    final overview = await attendanceOverview(from: from, to: to);
    return overview.attendance;
  }

  Future<AttendanceOverview> attendanceOverview({
    DateTime? from,
    DateTime? to,
  }) async {
    final query = <String, String>{
      if (from != null) 'from': _dateOnly(from),
      if (to != null) 'to': _dateOnly(to),
    };
    final uri = Uri.parse('$baseUrl/api/attendance/me')
        .replace(queryParameters: query.isEmpty ? null : query);
    final response = await _get(uri, headers: await _authHeaders());
    final json = _decodeObject(response);
    return AttendanceOverview.fromJson(
      json,
      fromCache:
          response.headers['x-absensi-offline-cache'] == '1',
    );
  }

  Future<CorrectionRequest> submitCorrection({
    required String requestType,
    required DateTime requestedTimestamp,
    required String reason,
    String? attendanceLogId,
    Uint8List? proofBytes,
    String proofFilename = 'bukti.jpg',
    String proofContentType = 'image/jpeg',
    String? idempotencyKey,
  }) async {
    final key = idempotencyKey ?? createIdempotencyKey();
    final fields = <String, String>{
      'requestType': requestType,
      'requestedTimestamp': requestedTimestamp.toUtc().toIso8601String(),
      'reason': reason,
    };
    if (attendanceLogId != null) fields['attendanceLogId'] = attendanceLogId;
    return _sendOrQueue<CorrectionRequest>(
      kind: 'correction',
      idempotencyKey: key,
      payload: fields,
      attachmentBytes: proofBytes,
      attachmentFilename: proofFilename,
      attachmentContentType: proofContentType,
      send: () async {
        Future<http.Response> sendJson() async {
          return _client.post(
            Uri.parse('$baseUrl/api/corrections'),
            headers: {
              ...await _authHeaders(json: true),
              'idempotency-key': key,
            },
            body: jsonEncode(fields),
          );
        }
        Future<http.Response> sendMultipart() async {
          final request = http.MultipartRequest(
            'POST',
            Uri.parse('$baseUrl/api/corrections'),
          );
          request.headers.addAll(await _authHeaders());
          request.headers['idempotency-key'] = key;
          request.fields.addAll(fields);
          request.files.add(
            http.MultipartFile.fromBytes(
              'proof',
              proofBytes!,
              filename: proofFilename,
              contentType: MediaType.parse(proofContentType),
            ),
          );
          final streamed = await _client.send(request);
          return http.Response.fromStream(streamed);
        }
        var response = await (proofBytes == null
            ? sendJson()
            : sendMultipart());
        if (response.statusCode == 401) {
          // Idempotency key sama: aman mengulang setelah refresh token.
          final refreshed = await _tryRefreshForRetry();
          if (refreshed != null) {
            response = await (proofBytes == null
                ? sendJson()
                : sendMultipart());
          }
        }
        return CorrectionRequest.fromJson(_decodeObject(response));
      },
    );
  }

  Future<CorrectionQuota> correctionQuota() async {
    final response = await _get(
      Uri.parse('$baseUrl/api/corrections/quota'),
      headers: await _authHeaders(),
    );
    return CorrectionQuota.fromJson(_decodeObject(response));
  }

  Future<List<CorrectionRequest>> myCorrections({String? status}) async {
    final uri = Uri.parse('$baseUrl/api/corrections/me')
        .replace(queryParameters: status == null ? null : {'status': status});
    final response = await _get(uri, headers: await _authHeaders());
    final json = _decodeObject(response);
    return (json['corrections'] as List<dynamic>? ?? const [])
        .whereType<Map<String, dynamic>>()
        .map(CorrectionRequest.fromJson)
        .toList(growable: false);
  }

  Future<void> registerDeviceToken({
    required String token,
    required String platform,
  }) async {
    final response = await _client.post(
      Uri.parse('$baseUrl/api/notifications/register-device'),
      headers: await _authHeaders(json: true),
      body: jsonEncode({'token': token, 'platform': platform}),
    );
    _decodeObject(response);
  }

  /// Token FCM disimpan server per user; dipanggil saat login, sesi
  /// dipulihkan, dan setiap token refresh.
  Future<void> registerPushToken({
    required String token,
    required String platform,
  }) async {
    final response = await _client.post(
      Uri.parse('$baseUrl/api/mobile/push-token'),
      headers: await _authHeaders(json: true),
      body: jsonEncode({'token': token, 'platform': platform}),
    );
    _decodeObject(response);
  }

  /// Logout: hapus token perangkat di server agar tidak ada notifikasi nyasar.
  Future<void> deletePushToken({String? token, String? accessToken}) async {
    final response = await _client.delete(
      Uri.parse('$baseUrl/api/mobile/push-token'),
      headers: await _authHeaders(json: true, accessToken: accessToken),
      body: jsonEncode({'token': ?token}),
    );
    _decodeObject(response);
  }

  Future<OvertimeRequest> submitOvertime({
    required DateTime date,
    required String startTime,
    required String endTime,
    required String reason,
    String? idempotencyKey,
  }) async {
    final key = idempotencyKey ?? createIdempotencyKey();
    final fields = {
      'date': _dateOnly(date),
      'startTime': startTime,
      'endTime': endTime,
      'reason': reason,
    };
    return _sendOrQueue<OvertimeRequest>(
      kind: 'overtime',
      idempotencyKey: key,
      payload: fields,
      send: () async {
        final response = await _client.post(
          Uri.parse('$baseUrl/api/overtime'),
          headers: {...await _authHeaders(json: true), 'idempotency-key': key},
          body: jsonEncode(fields),
        );
        return OvertimeRequest.fromJson(_decodeObject(response));
      },
    );
  }

  Future<List<OvertimeRequest>> myOvertime({String? status}) async {
    final uri = Uri.parse('$baseUrl/api/overtime/me')
        .replace(queryParameters: status == null ? null : {'status': status});
    final response = await _get(uri, headers: await _authHeaders());
    final json = _decodeObject(response);
    return (json['overtime'] as List<dynamic>? ?? const [])
        .whereType<Map<String, dynamic>>()
        .map(OvertimeRequest.fromJson)
        .toList(growable: false);
  }

  Future<List<OvertimeSchedule>> myOvertimeSchedules() async {
    final response = await _get(
      Uri.parse('$baseUrl/api/mobile/overtime/schedules'),
      headers: await _authHeaders(),
    );
    final json = _decodeObject(response);
    return (json['schedules'] as List<dynamic>? ?? const [])
        .whereType<Map<String, dynamic>>()
        .map(OvertimeSchedule.fromJson)
        .toList(growable: false);
  }

  Future<WfhRequest> submitWfh({
    required DateTime date,
    required String reason,
    String workMode = 'WFH',
    String? locationNote,
    List<String> workPlanItems = const [],
    Uint8List? planBytes,
    String planFilename = 'rencana.jpg',
    String? idempotencyKey,
  }) async {
    final key = idempotencyKey ?? createIdempotencyKey();
    final fields = <String, String>{
      'date': _dateOnly(date),
      'reason': reason,
      'workMode': workMode,
      if (locationNote != null && locationNote.trim().isNotEmpty)
        'locationNote': locationNote.trim(),
      if (workPlanItems.isNotEmpty) 'workPlanItems': jsonEncode(workPlanItems),
    };
    return _sendOrQueue<WfhRequest>(
      kind: 'wfh',
      idempotencyKey: key,
      payload: fields,
      attachmentBytes: planBytes,
      attachmentFilename: planFilename,
      attachmentContentType: _imageContentType(planFilename).toString(),
      send: () async {
        if (planBytes == null) {
          final response = await _client.post(
            Uri.parse('$baseUrl/api/wfh'),
            headers: {
              ...await _authHeaders(json: true),
              'idempotency-key': key,
            },
            body: jsonEncode(fields),
          );
          return WfhRequest.fromJson(_decodeObject(response));
        }
        final request = http.MultipartRequest(
          'POST',
          Uri.parse('$baseUrl/api/wfh'),
        );
        request.headers.addAll(await _authHeaders());
        request.headers['idempotency-key'] = key;
        request.fields.addAll(fields);
        request.files.add(
          http.MultipartFile.fromBytes(
            'plan',
            planBytes,
            filename: planFilename,
            contentType: _imageContentType(planFilename),
          ),
        );
        final streamed = await _client.send(request);
        final response = await http.Response.fromStream(streamed);
        return WfhRequest.fromJson(_decodeObject(response));
      },
    );
  }

  /// Rencana kerja hari ini untuk sesi WFH/WFC.
  Future<WorkPlan?> todayWorkPlan({DateTime? date}) async {
    final uri = Uri.parse(
      '$baseUrl/api/mobile/work-plans/today',
    ).replace(queryParameters: date == null ? null : {'date': _dateOnly(date)});
    final response = await _get(uri, headers: await _authHeaders());
    final workPlan = _decodeObject(response)['workPlan'];
    return workPlan is Map<String, dynamic>
        ? WorkPlan.fromJson(workPlan)
        : null;
  }

  /// Target hari ini dari bawahan langsung yang ditetapkan admin.
  Future<LeaderWorkPlans> leaderWorkPlans({DateTime? date}) async {
    final uri = Uri.parse('$baseUrl/api/mobile/work-plans/team')
        .replace(queryParameters: date == null ? null : {'date': _dateOnly(date)});
    final body = _decodeObject(
      await _get(uri, headers: await _authHeaders()),
    );
    final rawPlans = body['workPlans'];
    return LeaderWorkPlans(
      teamSize: body['teamSize'] as int? ?? 0,
      workPlans: rawPlans is List
          ? rawPlans.whereType<Map<String, dynamic>>().map(WorkPlan.fromJson).toList(growable: false)
          : const [],
    );
  }

  Future<WorkPlan> saveWorkPlan({
    required String workMode,
    required List<String> items,
    String? locationNote,
    String? summaryNote,
    Uint8List? planBytes,
    String planFilename = 'rencana.jpg',
    DateTime? date,
    String? idempotencyKey,
  }) async {
    final key = idempotencyKey ?? createIdempotencyKey();
    final fields = <String, String>{
      'workMode': workMode,
      if (date != null) 'date': _dateOnly(date),
      if (locationNote != null && locationNote.trim().isNotEmpty)
        'locationNote': locationNote.trim(),
      if (summaryNote != null && summaryNote.trim().isNotEmpty)
        'summaryNote': summaryNote.trim(),
      'items': jsonEncode(items),
    };
    return _sendOrQueue<WorkPlan>(
      kind: 'work_plan',
      idempotencyKey: key,
      payload: fields,
      attachmentBytes: planBytes,
      attachmentFilename: planFilename,
      attachmentContentType: _imageContentType(planFilename).toString(),
      send: () async {
        http.Response response;
        if (planBytes == null) {
          response = await _client.post(
            Uri.parse('$baseUrl/api/mobile/work-plans'),
            headers: await _authHeaders(json: true),
            body: jsonEncode(fields),
          );
        } else {
          final request = http.MultipartRequest(
            'POST',
            Uri.parse('$baseUrl/api/mobile/work-plans'),
          );
          request.headers.addAll(await _authHeaders());
          request.fields.addAll(fields);
          request.files.add(
            http.MultipartFile.fromBytes(
              'plan',
              planBytes,
              filename: planFilename,
              contentType: _imageContentType(planFilename),
            ),
          );
          final streamed = await _client.send(request);
          response = await http.Response.fromStream(streamed);
        }
        final workPlan = _decodeObject(response)['workPlan'];
        if (workPlan is! Map<String, dynamic>) {
          throw const ApiException(
            500,
            'INVALID_RESPONSE',
            'Rencana kerja tidak diterima',
          );
        }
        return WorkPlan.fromJson(workPlan);
      },
    );
  }

  Future<WorkPlan> updateWorkPlanItem({
    required String itemId,
    bool? isCompleted,
    String? title,
    String? idempotencyKey,
  }) async {
    final payload = <String, Object>{
      'isCompleted': ?isCompleted,
      'title': ?title,
    };
    final key = idempotencyKey ?? createIdempotencyKey();
    return _sendOrQueue<WorkPlan>(
      kind: 'work_plan_item',
      idempotencyKey: key,
      payload: {'itemId': itemId, ...payload},
      send: () async {
        final response = await _client.patch(
          Uri.parse('$baseUrl/api/mobile/work-plans/items/$itemId'),
          headers: await _authHeaders(json: true),
          body: jsonEncode(payload),
        );
        return WorkPlan.fromJson(
          _decodeObject(response)['workPlan'] as Map<String, dynamic>,
        );
      },
    );
  }

  Future<WorkPlan> deleteWorkPlanItem(String itemId) async {
    final response = await _client.delete(
      Uri.parse('$baseUrl/api/mobile/work-plans/items/$itemId'),
      headers: await _authHeaders(json: true),
    );
    return WorkPlan.fromJson(
      _decodeObject(response)['workPlan'] as Map<String, dynamic>,
    );
  }

  /// Baca daftar tugas dari foto/whiteboard/screenshot rencana kerja.
  /// Server memakai vision LLM bila API key tersedia, lalu OCR lokal.
  Future<List<String>> extractWorkPlanFromImage(File imageFile) async {
    final bytes = await imageFile.readAsBytes();
    final name = imageFile.uri.pathSegments.isEmpty
        ? 'rencana.jpg'
        : imageFile.uri.pathSegments.last;
    return extractWorkPlanItemsFromImageBytes(
      bytes,
      filename: name.isEmpty ? 'rencana.jpg' : name,
    );
  }

  Future<List<String>> extractWorkPlanItemsFromImageBytes(
    Uint8List bytes, {
    String filename = 'rencana.jpg',
  }) async {
    final request = http.MultipartRequest(
      'POST',
      Uri.parse('$baseUrl/api/mobile/work-plans/extract-from-image'),
    );
    request.headers.addAll(await _authHeaders());
    request.files.add(
      http.MultipartFile.fromBytes(
        'image',
        bytes,
        filename: filename,
        contentType: _imageMediaType(filename),
      ),
    );
    final streamed = await _client
        .send(request)
        .timeout(const Duration(seconds: 20));
    final response = await http.Response.fromStream(streamed);
    final json = _decodeObject(response);
    final items = json['items'];
    if (items is! List) return const [];
    return items
        .whereType<String>()
        .map((item) => item.trim())
        .where((item) => item.isNotEmpty)
        .toList(growable: false);
  }

  MediaType _imageMediaType(String filename) {
    final lower = filename.toLowerCase();
    if (lower.endsWith('.png')) return MediaType('image', 'png');
    if (lower.endsWith('.webp')) return MediaType('image', 'webp');
    return MediaType('image', 'jpeg');
  }

  Future<List<WfhRequest>> myWfh({String? status}) async {
    final uri = Uri.parse('$baseUrl/api/wfh/me')
        .replace(queryParameters: status == null ? null : {'status': status});
    final response = await _get(uri, headers: await _authHeaders());
    final json = _decodeObject(response);
    return (json['wfh'] as List<dynamic>? ?? const [])
        .whereType<Map<String, dynamic>>()
        .map(WfhRequest.fromJson)
        .toList(growable: false);
  }

  Future<WorkPermitRequest> submitWorkPermit({
    required String permitType,
    required DateTime startDate,
    required DateTime endDate,
    required String reason,
    Uint8List? proofBytes,
    String proofFilename = 'bukti-izin.jpg',
    String proofContentType = 'image/jpeg',
    String? idempotencyKey,
  }) async {
    final key = idempotencyKey ?? createIdempotencyKey();
    final fields = <String, String>{
      'permitType': permitType,
      'startDate': _dateOnly(startDate),
      'endDate': _dateOnly(endDate),
      'reason': reason,
    };
    return _sendOrQueue<WorkPermitRequest>(
      kind: 'permit',
      idempotencyKey: key,
      payload: fields,
      attachmentBytes: proofBytes,
      attachmentFilename: proofFilename,
      attachmentContentType: proofContentType,
      send: () async {
        if (proofBytes == null) {
          final response = await _client.post(
            Uri.parse('$baseUrl/api/permits'),
            headers: {
              ...await _authHeaders(json: true),
              'idempotency-key': key,
            },
            body: jsonEncode(fields),
          );
          return WorkPermitRequest.fromJson(_decodeObject(response));
        }
        final request = http.MultipartRequest(
          'POST',
          Uri.parse('$baseUrl/api/permits'),
        );
        request.headers.addAll(await _authHeaders());
        request.headers['idempotency-key'] = key;
        request.fields.addAll(fields);
        request.files.add(
          http.MultipartFile.fromBytes(
            'proof',
            proofBytes,
            filename: proofFilename,
            contentType: MediaType.parse(proofContentType),
          ),
        );
        final streamed = await _client.send(request);
        final response = await http.Response.fromStream(streamed);
        return WorkPermitRequest.fromJson(_decodeObject(response));
      },
    );
  }

  Future<List<WorkPermitRequest>> myWorkPermits({String? status}) async {
    final uri = Uri.parse('$baseUrl/api/permits/me')
        .replace(queryParameters: status == null ? null : {'status': status});
    final response = await _get(uri, headers: await _authHeaders());
    final json = _decodeObject(response);
    return (json['permits'] as List<dynamic>? ?? const [])
        .whereType<Map<String, dynamic>>()
        .map(WorkPermitRequest.fromJson)
        .toList(growable: false);
  }

  Future<LeaveRequest> submitLeave({
    required String leaveType,
    required DateTime startDate,
    required DateTime endDate,
    required String reason,
    String? idempotencyKey,
  }) async {
    final key = idempotencyKey ?? createIdempotencyKey();
    final fields = {
      'leaveType': leaveType,
      'startDate': _dateOnly(startDate),
      'endDate': _dateOnly(endDate),
      'reason': reason,
    };
    return _sendOrQueue<LeaveRequest>(
      kind: 'leave',
      idempotencyKey: key,
      payload: fields,
      send: () async {
        final response = await _client.post(
          Uri.parse('$baseUrl/api/leave'),
          headers: {...await _authHeaders(json: true), 'idempotency-key': key},
          body: jsonEncode(fields),
        );
        return LeaveRequest.fromJson(_decodeObject(response));
      },
    );
  }

  /// Kirim ulang pengajuan yang tersimpan lokal dengan request ID yang sama.
  /// Server memakai ID tersebut untuk mengembalikan hasil yang sama bila
  /// percobaan sebelumnya sebenarnya sudah commit.
  Future<void> syncOfflineSubmission(OfflineSubmissionEntry entry) async {
    final payload = entry.payload;
    final bytes = entry.attachmentPath == null
        ? null
        : await File(entry.attachmentPath!).readAsBytes();
    switch (entry.kind) {
      case 'correction':
        await submitCorrection(
          requestType: payload['requestType'] as String,
          requestedTimestamp: DateTime.parse(
            payload['requestedTimestamp'] as String,
          ),
          reason: payload['reason'] as String,
          attendanceLogId: payload['attendanceLogId'] as String?,
          proofBytes: bytes,
          proofFilename: entry.attachmentFilename ?? 'bukti.jpg',
          proofContentType: entry.attachmentContentType ?? 'image/jpeg',
          idempotencyKey: entry.idempotencyKey,
        );
        return;
      case 'overtime':
        await submitOvertime(
          date: DateTime.parse(payload['date'] as String),
          startTime: payload['startTime'] as String,
          endTime: payload['endTime'] as String,
          reason: payload['reason'] as String,
          idempotencyKey: entry.idempotencyKey,
        );
        return;
      case 'wfh':
        final rawItems = payload['workPlanItems'];
        await submitWfh(
          date: DateTime.parse(payload['date'] as String),
          reason: payload['reason'] as String,
          workMode: payload['workMode'] as String? ?? 'WFH',
          locationNote: payload['locationNote'] as String?,
          workPlanItems: rawItems is String
              ? (jsonDecode(rawItems) as List<dynamic>)
                    .whereType<String>()
                    .toList()
              : const [],
          planBytes: bytes,
          planFilename: entry.attachmentFilename ?? 'rencana.jpg',
          idempotencyKey: entry.idempotencyKey,
        );
        return;
      case 'permit':
        await submitWorkPermit(
          permitType: payload['permitType'] as String,
          startDate: DateTime.parse(payload['startDate'] as String),
          endDate: DateTime.parse(payload['endDate'] as String),
          reason: payload['reason'] as String,
          proofBytes: bytes,
          proofFilename: entry.attachmentFilename ?? 'bukti-izin.jpg',
          proofContentType: entry.attachmentContentType ?? 'image/jpeg',
          idempotencyKey: entry.idempotencyKey,
        );
        return;
      case 'leave':
        await submitLeave(
          leaveType: payload['leaveType'] as String,
          startDate: DateTime.parse(payload['startDate'] as String),
          endDate: DateTime.parse(payload['endDate'] as String),
          reason: payload['reason'] as String,
          idempotencyKey: entry.idempotencyKey,
        );
        return;
      case 'work_plan':
        final rawItems = payload['items'];
        await saveWorkPlan(
          workMode: payload['workMode'] as String,
          locationNote: payload['locationNote'] as String?,
          summaryNote: payload['summaryNote'] as String?,
          items: rawItems is String
              ? (jsonDecode(rawItems) as List<dynamic>)
                    .whereType<String>()
                    .toList()
              : const [],
          date: payload['date'] is String
              ? DateTime.parse(payload['date'] as String)
              : null,
          planBytes: bytes,
          planFilename: entry.attachmentFilename ?? 'rencana.jpg',
          idempotencyKey: entry.idempotencyKey,
        );
        return;
      case 'work_plan_item':
        await updateWorkPlanItem(
          itemId: payload['itemId'] as String,
          isCompleted: payload['isCompleted'] as bool?,
          title: payload['title'] as String?,
          idempotencyKey: entry.idempotencyKey,
        );
        return;
      case 'projection_create':
        await createWorkProjection(
          title: payload['title'] as String,
          periodType: payload['periodType'] as String,
          startDate: DateTime.parse(payload['startDate'] as String),
          endDate: DateTime.parse(payload['endDate'] as String),
          description: payload['description'] as String?,
          idempotencyKey: entry.idempotencyKey,
        );
        return;
      case 'projection_update':
        await updateWorkProjection(
          projectionId: payload['projectionId'] as String,
          progress: payload['progress'] as int,
          status: payload['status'] as String?,
          blockerNote: payload['blockerNote'] as String?,
        );
        return;
      case 'notification_read':
        await markNotificationRead(
          payload['id'] as String,
          idempotencyKey: entry.idempotencyKey,
        );
        return;
      case 'notifications_read_all':
        await markAllNotificationsRead(idempotencyKey: entry.idempotencyKey);
        return;
      case 'warning_acknowledge':
        await acknowledgeWarningLetter(
          payload['id'] as String,
          idempotencyKey: entry.idempotencyKey,
        );
        return;
      default:
        throw const ApiException(
          400,
          'OFFLINE_ACTION_UNSUPPORTED',
          'Jenis pengajuan offline tidak didukung.',
        );
    }
  }

  Future<List<LeaveRequest>> myLeave({String? status}) async {
    final uri = Uri.parse('$baseUrl/api/leave/me')
        .replace(queryParameters: status == null ? null : {'status': status});
    final response = await _get(uri, headers: await _authHeaders());
    final json = _decodeObject(response);
    return (json['leave'] as List<dynamic>? ?? const [])
        .whereType<Map<String, dynamic>>()
        .map(LeaveRequest.fromJson)
        .toList(growable: false);
  }

  Future<LeaveBalance> myLeaveBalance({int? year}) async {
    final uri = Uri.parse('$baseUrl/api/leave/balance')
        .replace(queryParameters: year == null ? null : {'year': '$year'});
    final response = await _get(uri, headers: await _authHeaders());
    return LeaveBalance.fromJson(_decodeObject(response));
  }

  Future<List<WarningLetter>> myWarningLetters() async {
    final response = await _get(
      Uri.parse('$baseUrl/api/warning-letters/me'),
      headers: await _authHeaders(),
    );
    final json = _decodeObject(response);
    return (json['letters'] as List<dynamic>? ?? const [])
        .whereType<Map<String, dynamic>>()
        .map(WarningLetter.fromJson)
        .toList(growable: false);
  }

  Future<WarningLetter> acknowledgeWarningLetter(
    String id, {
    String? idempotencyKey,
  }) async {
    final key = idempotencyKey ?? createIdempotencyKey();
    return _sendOrQueue<WarningLetter>(
      kind: 'warning_acknowledge',
      idempotencyKey: key,
      payload: {'id': id},
      send: () async {
        final response = await _client.patch(
          Uri.parse('$baseUrl/api/warning-letters/$id/acknowledge'),
          headers: await _authHeaders(json: true),
        );
        return WarningLetter.fromJson(_decodeObject(response));
      },
    );
  }

  Future<List<BroadcastMessage>> myBroadcasts() async {
    final response = await _get(
      Uri.parse('$baseUrl/api/broadcasts/me'),
      headers: await _authHeaders(),
    );
    final json = _decodeObject(response);
    return (json['broadcasts'] as List<dynamic>? ?? const [])
        .whereType<Map<String, dynamic>>()
        .map(BroadcastMessage.fromJson)
        .toList(growable: false);
  }

  Future<MemberDevice?> myDevice() async {
    final response = await _get(
      Uri.parse('$baseUrl/api/mobile/device'),
      headers: await _authHeaders(),
    );
    final device = _decodeObject(response)['device'];
    return device is Map<String, dynamic>
        ? MemberDevice.fromJson(device)
        : null;
  }

  Future<ProfilePhotoStatus> myProfilePhoto() async {
    final response = await _get(
      Uri.parse('$baseUrl/api/mobile/profile/photo'),
      headers: await _authHeaders(),
    );
    return ProfilePhotoStatus.fromJson(_decodeObject(response));
  }

  Future<Uint8List?> profilePhotoBytes(String path) async {
    final response = await _get(
      Uri.parse(photoUrl(path)),
      headers: await _authHeaders(),
    );
    if (response.statusCode == 404) return null;
    if (response.statusCode < 200 || response.statusCode >= 300) {
      _decodeObject(response);
    }
    return response.bodyBytes;
  }

  Future<Uint8List?> companyLogoBytes() async {
    final response = await _get(
      Uri.parse('$baseUrl/api/mobile/company/logo'),
      headers: await _authHeaders(),
    );
    if (response.statusCode == 404) return null;
    if (response.statusCode < 200 || response.statusCode >= 300) {
      _decodeObject(response);
    }
    final contentType = response.headers['content-type'] ?? '';
    if (!contentType.startsWith('image/') || response.bodyBytes.isEmpty) {
      return null;
    }
    return response.bodyBytes;
  }

  Future<ProfilePhotoStatus> uploadProfilePhoto(Uint8List bytes) async {
    final request = http.MultipartRequest(
      'POST',
      Uri.parse('$baseUrl/api/mobile/profile/photo'),
    );
    request.headers.addAll(await _authHeaders());
    request.files.add(
      http.MultipartFile.fromBytes(
        'photo',
        bytes,
        filename: 'profile.jpg',
        contentType: MediaType('image', 'jpeg'),
      ),
    );
    final streamed = await _client.send(request);
    final response = await http.Response.fromStream(streamed);
    return ProfilePhotoStatus.fromJson(_decodeObject(response));
  }

  Future<OrganizationProfile> organizationProfile() async {
    final response = await _get(
      Uri.parse('$baseUrl/api/mobile/profile'),
      headers: await _authHeaders(),
    );
    return OrganizationProfile.fromJson(_decodeObject(response));
  }

  Future<WorkSchedule> workSchedule() async {
    final response = await _get(
      Uri.parse('$baseUrl/api/mobile/schedule'),
      headers: await _authHeaders(),
    );
    return WorkSchedule.fromJson(_decodeObject(response));
  }

  Future<InboxPage> myNotifications({
    int limit = 30,
    bool unreadOnly = false,
  }) async {
    final uri = Uri.parse('$baseUrl/api/notifications/me').replace(
      queryParameters: {'limit': '$limit', if (unreadOnly) 'unread': 'true'},
    );
    final response = await _get(uri, headers: await _authHeaders());
    return InboxPage.fromJson(_decodeObject(response));
  }

  Future<InAppNotification> markNotificationRead(
    String id, {
    String? idempotencyKey,
  }) async {
    final key = idempotencyKey ?? createIdempotencyKey();
    return _sendOrQueue<InAppNotification>(
      kind: 'notification_read',
      idempotencyKey: key,
      payload: {'id': id},
      send: () async {
        final response = await _client.patch(
          Uri.parse('$baseUrl/api/notifications/$id/read'),
          headers: await _authHeaders(json: true),
        );
        return InAppNotification.fromJson(_decodeObject(response));
      },
    );
  }

  Future<void> markAllNotificationsRead({String? idempotencyKey}) async {
    final key = idempotencyKey ?? createIdempotencyKey();
    await _sendOrQueue<void>(
      kind: 'notifications_read_all',
      idempotencyKey: key,
      payload: const {},
      send: () async {
        final response = await _client.post(
          Uri.parse('$baseUrl/api/notifications/read-all'),
          headers: await _authHeaders(json: true),
        );
        _decodeObject(response);
      },
    );
  }

  Future<ClientVisitDay> myClientVisits({DateTime? date}) async {
    final uri = Uri.parse(
      '$baseUrl/api/mobile/client-visits',
    ).replace(queryParameters: date == null ? null : {'date': _dateOnly(date)});
    final response = await _get(uri, headers: await _authHeaders());
    return ClientVisitDay.fromJson(_decodeObject(response));
  }

  Future<ClientVisitLog> recordClientVisit({
    required String scheduleId,
    required String type,
    required double latitude,
    required double longitude,
    required double accuracyMeters,
    required Uint8List photoBytes,
    String? notes,
    String? address,
    DateTime? clientCapturedAt,
    String? idempotencyKey,
  }) async {
    final request = http.MultipartRequest(
      'POST',
      Uri.parse('$baseUrl/api/mobile/client-visits/$scheduleId'),
    );
    request.headers.addAll(await _authHeaders());
    request.headers['idempotency-key'] =
        idempotencyKey ?? createIdempotencyKey();
    request.fields.addAll({
      'type': type,
      'latitude': '$latitude',
      'longitude': '$longitude',
      'accuracy_meters': '$accuracyMeters',
      if (notes != null && notes.trim().isNotEmpty) 'notes': notes.trim(),
      if (address != null && address.trim().isNotEmpty)
        'address': address.trim(),
      if (clientCapturedAt != null)
        'client_captured_at': clientCapturedAt.toUtc().toIso8601String(),
    });
    request.files.add(
      http.MultipartFile.fromBytes(
        'photo',
        photoBytes,
        filename: 'kunjungan.jpg',
        contentType: MediaType('image', 'jpeg'),
      ),
    );
    final streamed = await _client.send(request);
    final response = await http.Response.fromStream(streamed);
    return ClientVisitLog.fromJson(_decodeObject(response));
  }

  Future<ClientVisitLog> recordAdHocClientVisit({
    required String clientName,
    required String notes,
    required double latitude,
    required double longitude,
    required double accuracyMeters,
    required Uint8List photoBytes,
    required String photoName,
    String? clientAddress,
    DateTime? clientCapturedAt,
    String? idempotencyKey,
  }) async {
    final request = http.MultipartRequest(
      'POST',
      Uri.parse('$baseUrl/api/mobile/client-visits'),
    );
    request.headers.addAll(await _authHeaders());
    request.headers['idempotency-key'] =
        idempotencyKey ?? createIdempotencyKey();
    request.fields.addAll({
      'clientName': clientName.trim(),
      'notes': notes.trim(),
      'latitude': '$latitude',
      'longitude': '$longitude',
      'accuracy_meters': '$accuracyMeters',
      if (clientAddress != null && clientAddress.trim().isNotEmpty)
        'address': clientAddress.trim(),
      if (clientCapturedAt != null)
        'client_captured_at': clientCapturedAt.toUtc().toIso8601String(),
    });
    request.files.add(
      http.MultipartFile.fromBytes(
        'photo',
        photoBytes,
        filename: photoName,
        contentType: _visitPhotoContentType(photoName),
      ),
    );
    final streamed = await _client.send(request);
    final response = await http.Response.fromStream(streamed);
    return ClientVisitLog.fromJson(_decodeObject(response));
  }

  /// Kirim satu item antrean kunjungan offline (ad-hoc atau jadwal) memakai
  /// `Idempotency-Key` yang sama seperti saat dibuat agar retry tidak ganda.
  Future<ClientVisitLog> syncOfflineClientVisit(
    OfflineClientVisitEntry entry,
  ) async {
    final latitude = entry.latitude;
    final longitude = entry.longitude;
    if (latitude == null || longitude == null) {
      throw const ApiException(
        400,
        'VISIT_LOCATION_REQUIRED',
        'Koordinat kunjungan tidak tersedia.',
      );
    }
    final headers = await _authHeaders();
    headers['idempotency-key'] = entry.idempotencyKey;
    final uri = entry.isAdHoc
        ? Uri.parse('$baseUrl/api/mobile/client-visits')
        : Uri.parse(
            '$baseUrl/api/mobile/client-visits/${entry.scheduleId ?? ''}',
          );
    final request = http.MultipartRequest('POST', uri);
    request.headers.addAll(headers);
    request.fields.addAll({
      'latitude': '$latitude',
      'longitude': '$longitude',
      'accuracy_meters': '${entry.accuracyMeters}',
      'client_captured_at': entry.clientCapturedAt.toUtc().toIso8601String(),
      if (entry.isAdHoc) ...{
        'clientName': entry.clientName,
        'notes': entry.notes,
      } else ...{
        'type': entry.visitType ?? 'CHECK_IN',
        if (entry.notes.trim().isNotEmpty) 'notes': entry.notes.trim(),
      },
      if (entry.clientAddress.trim().isNotEmpty)
        'address': entry.clientAddress.trim(),
    });
    if (entry.photoPath.trim().isNotEmpty) {
      final file = File(entry.photoPath);
      if (await file.exists()) {
        final name = entry.photoName.trim().isEmpty
            ? 'kunjungan.jpg'
            : entry.photoName;
        request.files.add(
          await http.MultipartFile.fromPath(
            'photo',
            entry.photoPath,
            filename: name,
            contentType: _visitPhotoContentType(name),
          ),
        );
      }
    }
    final streamed = await _client.send(request);
    final response = await http.Response.fromStream(streamed);
    return ClientVisitLog.fromJson(_decodeObject(response));
  }

  MediaType _visitPhotoContentType(String filename) {
    final lowerName = filename.toLowerCase();
    if (lowerName.endsWith('.png')) return MediaType('image', 'png');
    if (lowerName.endsWith('.webp')) return MediaType('image', 'webp');
    return MediaType('image', 'jpeg');
  }

  Future<List<WorkProjection>> myWorkProjections() async {
    final response = await _get(
      Uri.parse('$baseUrl/api/mobile/work-projections'),
      headers: await _authHeaders(),
    );
    final json = _decodeObject(response);
    return (json['projections'] as List<dynamic>? ?? const [])
        .whereType<Map<String, dynamic>>()
        .map(WorkProjection.fromJson)
        .toList(growable: false);
  }

  Future<WorkProjection> createWorkProjection({
    required String title,
    required String periodType,
    required DateTime startDate,
    required DateTime endDate,
    String? description,
    String? idempotencyKey,
  }) async {
    final key = idempotencyKey ?? createIdempotencyKey();
    final payload = <String, dynamic>{
      'title': title,
      'periodType': periodType,
      'startDate': _dateOnly(startDate),
      'endDate': _dateOnly(endDate),
      if (description != null && description.trim().isNotEmpty)
        'description': description.trim(),
    };
    return _sendOrQueue<WorkProjection>(
      kind: 'projection_create',
      idempotencyKey: key,
      payload: payload,
      send: () async {
        final response = await _client.post(
          Uri.parse('$baseUrl/api/mobile/work-projections'),
          headers: {...await _authHeaders(json: true), 'idempotency-key': key},
          body: jsonEncode(payload),
        );
        return WorkProjection.fromJson(_decodeObject(response));
      },
    );
  }

  Future<WorkProjection> updateWorkProjection({
    required String projectionId,
    required int progress,
    String? status,
    String? blockerNote,
  }) async {
    final payload = <String, Object>{'progress': progress};
    if (status != null) payload['status'] = status;
    if (blockerNote != null) payload['blockerNote'] = blockerNote;
    final key = createIdempotencyKey();
    return _sendOrQueue<WorkProjection>(
      kind: 'projection_update',
      idempotencyKey: key,
      payload: {'projectionId': projectionId, ...payload},
      send: () async {
        final response = await _client.patch(
          Uri.parse('$baseUrl/api/mobile/work-projections/$projectionId'),
          headers: await _authHeaders(json: true),
          body: jsonEncode(payload),
        );
        return WorkProjection.fromJson(_decodeObject(response));
      },
    );
  }

  Future<List<Payslip>> myPayslips() async {
    final response = await _get(
      Uri.parse('$baseUrl/api/mobile/payslips'),
      headers: await _authHeaders(),
    );
    final json = _decodeObject(response);
    return (json['payslips'] as List<dynamic>? ?? const [])
        .whereType<Map<String, dynamic>>()
        .map(Payslip.fromJson)
        .toList(growable: false);
  }

  Future<Payslip> payslip(String runId) async {
    final response = await _get(
      Uri.parse('$baseUrl/api/mobile/payslips/$runId'),
      headers: await _authHeaders(),
    );
    return Payslip.fromJson(_decodeObject(response));
  }

  Future<Uint8List?> attendancePhotoBytes(String path) async {
    if (path.isEmpty) return null;
    final response = await _get(
      Uri.parse(photoUrl(path)),
      headers: await _authHeaders(),
    );
    if (response.statusCode == 404) return null;
    if (response.statusCode < 200 || response.statusCode >= 300) {
      _decodeObject(response);
    }
    return response.bodyBytes;
  }

  String photoUrl(String path) {
    if (path.startsWith('http://') || path.startsWith('https://')) {
      return path;
    }
    return Uri.parse(baseUrl).resolve(path).toString();
  }

  Future<T> _sendOrQueue<T>({
    required String kind,
    required String idempotencyKey,
    required Map<String, dynamic> payload,
    required Future<T> Function() send,
    Uint8List? attachmentBytes,
    String? attachmentFilename,
    String? attachmentContentType,
  }) async {
    try {
      return await send();
    } catch (error) {
      final temporary = error is ApiException
          ? error.statusCode >= 500 || error.statusCode == 408
          : error is ConnectionUnavailableException ||
                error is SocketException ||
                error is HandshakeException ||
                error is TlsException ||
                error is TimeoutException ||
                error is HttpException ||
                error is http.ClientException;
      if (!temporary) rethrow;
      await submissionQueue.add(
        idempotencyKey: idempotencyKey,
        kind: kind,
        payload: payload,
        attachmentBytes: attachmentBytes,
        attachmentFilename: attachmentFilename,
        attachmentContentType: attachmentContentType,
      );
      throw const ApiException(
        202,
        'SAVED_OFFLINE',
        'Pengajuan disimpan di perangkat dan menunggu koneksi untuk dikirim.',
      );
    }
  }

  MediaType _imageContentType(String filename) {
    final lowerName = filename.toLowerCase();
    if (lowerName.endsWith('.png')) return MediaType('image', 'png');
    if (lowerName.endsWith('.webp')) return MediaType('image', 'webp');
    return MediaType('image', 'jpeg');
  }

  Future<Map<String, String>> _authHeaders({
    bool json = false,
    String? accessToken,
  }) async {
    final token = accessToken ?? await _tokenStore.read();
    if (token == null || token.isEmpty) {
      throw const ApiException(401, 'UNAUTHENTICATED', 'Sesi tidak tersedia');
    }
    final identity = await _deviceIdentityService.resolve();
    return {
      'authorization': 'Bearer $token',
      if (json) 'content-type': 'application/json',
      ...identity.headers,
    };
  }

  Map<String, dynamic> _decodeObject(http.Response response) {
    Map<String, dynamic>? json;
    try {
      final decoded = jsonDecode(response.body);
      if (decoded is Map<String, dynamic>) json = decoded;
    } catch (_) {
      json = null;
    }
    if (response.statusCode >= 200 && response.statusCode < 300) {
      if (json == null) {
        throw const ApiException(
          500,
          'INVALID_RESPONSE',
          'Respons server tidak valid',
        );
      }
      return json;
    }
    final error = json?['error'];
    final errorMap = error is Map<String, dynamic>
        ? error
        : const <String, dynamic>{};
    throw ApiException(
      response.statusCode,
      errorMap['code'] as String? ?? 'REQUEST_FAILED',
      errorMap['message'] as String? ?? 'Request gagal',
    );
  }

  static String _dateOnly(DateTime value) {
    final year = value.year.toString().padLeft(4, '0');
    final month = value.month.toString().padLeft(2, '0');
    final day = value.day.toString().padLeft(2, '0');
    return '$year-$month-$day';
  }
}

/// Penolakan bisnis/validasi permanen: jangan di-loop otomatis.
/// Kegagalan jaringan/timeout/5xx/429 dianggap sementara untuk retry.
bool isPermanentSyncError(Object error) {
  if (error is ApiException) {
    return error.statusCode == 400 ||
        error.statusCode == 403 ||
        error.statusCode == 409 ||
        error.statusCode == 422;
  }
  return false;
}
