import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import 'app_config.dart';

enum ConnectionRoute { public, local, offline }

bool _isSuccessStatus(int statusCode) => statusCode == 200 || statusCode == 201;

class EndpointTarget {
  const EndpointTarget({required this.route, required this.baseUrl});

  final ConnectionRoute route;
  final String baseUrl;

  String get label => switch (route) {
    ConnectionRoute.public => 'Publik',
    ConnectionRoute.local => 'Lokal Kantor',
    ConnectionRoute.offline => 'Offline',
  };
}

/// Menentukan endpoint aktif: API_PUBLIC_URL lebih dulu, lalu API_LOCAL_URL,
/// dan Offline bila keduanya tidak dapat dijangkau.
class ConnectionManager extends ChangeNotifier {
  ConnectionManager({
    required ApiEndpointConfig config,
    http.Client? probeClient,
    DateTime Function()? now,
  }) : probeTimeout = config.probeTimeout,
       requestTimeout = config.requestTimeout,
       uploadTimeout = config.uploadTimeout,
       _probeClient = probeClient ?? http.Client(),
       _now = now ?? DateTime.now {
    if (config.publicUrl != null) {
      targets.add(
        EndpointTarget(
          route: ConnectionRoute.public,
          baseUrl: config.publicUrl!,
        ),
      );
    }
    if (config.localUrl != null) {
      targets.add(
        EndpointTarget(
          route: ConnectionRoute.local,
          baseUrl: config.localUrl!,
        ),
      );
    }
    _active = targets.first;
    _route = _active!.route;
  }

  final List<EndpointTarget> targets = [];
  final Duration probeTimeout;
  final Duration requestTimeout;
  final Duration uploadTimeout;
  final http.Client _probeClient;
  final DateTime Function() _now;

  EndpointTarget? _active;
  ConnectionRoute _route = ConnectionRoute.public;
  DateTime? _lastProbeAt;
  Future<EndpointTarget?>? _probing;
  String? _lastError;

  ConnectionRoute get route => _route;
  EndpointTarget get active => _active ?? targets.first;
  String get activeBaseUrl => active.baseUrl;
  bool get isOffline => _route == ConnectionRoute.offline;
  String? get lastError => _lastError;

  String get routeLabel => isOffline ? 'Offline' : active.label;

  String get endpointDisplay {
    if (isOffline) return 'Offline';
    final uri = Uri.parse(active.baseUrl);
    final host = uri.hasPort ? '${uri.host}:${uri.port}' : uri.host;
    return '${active.label} · $host';
  }

  Future<EndpointTarget?> ensureEndpoint({bool refresh = false}) {
    if (!refresh &&
        !isOffline &&
        _active != null &&
        _lastProbeAt != null &&
        _now().difference(_lastProbeAt!) < const Duration(seconds: 20)) {
      return Future.value(_active);
    }
    final inFlight = _probing;
    if (inFlight != null) return inFlight;
    final future = _probeAll();
    _probing = future;
    return future.whenComplete(() {
      if (identical(_probing, future)) _probing = null;
    });
  }

  Future<EndpointTarget?> refresh() => ensureEndpoint(refresh: true);

  Future<EndpointTarget?> _probeAll() async {
    for (final target in targets) {
      if (await _probe(target)) {
        _lastProbeAt = _now();
        _lastError = null;
        _setActive(target);
        return target;
      }
    }
    _lastProbeAt = _now();
    _lastError = 'Semua endpoint tidak dapat dijangkau';
    _setOffline();
    return null;
  }

  Future<bool> _probe(EndpointTarget target) async {
    try {
      final response = await _probeClient
          .get(
            Uri.parse('${target.baseUrl}/api/health'),
            headers: const {'accept': 'application/json', 'connection': 'close'},
          )
          .timeout(probeTimeout);
      final reachable = target.route == ConnectionRoute.public
          ? _isSuccessStatus(response.statusCode)
          : response.statusCode >= 200 && response.statusCode < 400;
      if (reachable) return true;
      _lastError = '${target.label}: HTTP ${response.statusCode}';
      return false;
    } catch (error) {
      _lastError = '${target.label}: $error';
      return false;
    }
  }

  void activate(EndpointTarget target) {
    _lastProbeAt = _now();
    _lastError = null;
    _setActive(target);
  }

  void markOffline([String? reason]) {
    _lastProbeAt = _now();
    if (reason != null) _lastError = reason;
    _setOffline();
  }

  void _setActive(EndpointTarget target) {
    final changed = _route != target.route || _active?.baseUrl != target.baseUrl;
    _active = target;
    _route = target.route;
    if (changed) notifyListeners();
  }

  void _setOffline() {
    final changed = _route != ConnectionRoute.offline;
    _route = ConnectionRoute.offline;
    if (changed) notifyListeners();
  }
}

class ConnectionUnavailableException implements Exception {
  const ConnectionUnavailableException([this.message = 'Tidak ada koneksi ke server']);

  final String message;

  @override
  String toString() => message;
}

/// Klien HTTP yang mencoba endpoint aktif lalu failover ke endpoint lain
/// (Publik -> Lokal Kantor) saat gagal jaringan/timeout/TLS atau respons
/// Publik berstatus selain 200/201.
class RoutingHttpClient extends http.BaseClient {
  RoutingHttpClient({required http.Client inner, required this.connection}) {
    _inner = inner;
  }

  late final http.Client _inner;
  final ConnectionManager connection;

  static bool _isNetworkError(Object error) {
    return error is SocketException ||
        error is HandshakeException ||
        error is TlsException ||
        error is TimeoutException ||
        error is HttpException ||
        error is http.ClientException;
  }

  String _relativePath(Uri original) {
    for (final target in connection.targets) {
      final prefix = Uri.parse(
        target.baseUrl,
      ).path.replaceAll(RegExp(r'/+$'), '');
      if (prefix.isNotEmpty && original.path.startsWith('$prefix/')) {
        return original.path.substring(prefix.length);
      }
    }
    return original.path.startsWith('/') ? original.path : '/${original.path}';
  }

  Uri _relocate(Uri original, EndpointTarget target, String relativePath) {
    final to = Uri.parse(target.baseUrl);
    final toPrefix = to.path.replaceAll(RegExp(r'/+$'), '');
    return Uri(
      scheme: to.scheme,
      userInfo: to.userInfo,
      host: to.host,
      port: to.hasPort ? to.port : null,
      path: '$toPrefix$relativePath',
      query: original.hasQuery ? original.query : null,
    );
  }

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final bodyBytes = await request.finalize().toBytes();
    final active = await connection.ensureEndpoint();
    if (active == null) {
      throw const ConnectionUnavailableException();
    }
    final relativePath = _relativePath(request.url);
    final candidates = <EndpointTarget>[active];
    for (final target in connection.targets) {
      if (!candidates.any((item) => item.route == target.route)) {
        candidates.add(target);
      }
    }
    final isUpload =
        bodyBytes.length > 64 * 1024 ||
        (request.headers['content-type']?.contains('multipart') ?? false);
    final timeout = isUpload ? connection.uploadTimeout : connection.requestTimeout;

    Object? lastError;
    for (var index = 0; index < candidates.length; index += 1) {
      final target = candidates[index];
      final uri = _relocate(request.url, target, relativePath);
      final cloned = http.Request(request.method, uri)
        ..headers.addAll(request.headers)
        ..followRedirects = request.followRedirects
        ..maxRedirects = request.maxRedirects
        ..persistentConnection = request.persistentConnection;
      cloned.bodyBytes = bodyBytes;
      try {
        final response = await _inner.send(cloned).timeout(timeout);
        final retryOnStatus =
            target.route == ConnectionRoute.public &&
            !_isSuccessStatus(response.statusCode) &&
            index < candidates.length - 1;
        if (retryOnStatus) {
          try {
            await response.stream.drain<void>();
          } catch (_) {
            // Abaikan kegagalan membaca body; endpoint berikutnya tetap dicoba.
          }
          lastError = ConnectionUnavailableException(
            '${target.label}: HTTP ${response.statusCode}',
          );
          continue;
        }
        connection.activate(target);
        return http.StreamedResponse(
          response.stream.timeout(timeout),
          response.statusCode,
          contentLength: response.contentLength,
          request: response.request,
          headers: response.headers,
          isRedirect: response.isRedirect,
          persistentConnection: response.persistentConnection,
          reasonPhrase: response.reasonPhrase,
        );
      } catch (error) {
        if (!_isNetworkError(error)) rethrow;
        lastError = error;
        // Lanjut ke kandidat berikutnya (Publik gagal -> Lokal Kantor).
      }
    }
    final message = lastError?.toString() ?? 'Semua endpoint gagal dijangkau';
    connection.markOffline(message);
    if (lastError is SocketException ||
        lastError is HandshakeException ||
        lastError is TlsException ||
        lastError is TimeoutException ||
        lastError is HttpException ||
        lastError is http.ClientException) {
      throw lastError!;
    }
    throw ConnectionUnavailableException(message);
  }
}
