import 'dart:async';

import 'package:geolocator/geolocator.dart';

import '../core/app_config.dart';

class GpsReading {
  const GpsReading({
    required this.latitude,
    required this.longitude,
    required this.accuracyMeters,
    required this.isMocked,
  });

  final double latitude;
  final double longitude;
  final double accuracyMeters;
  final bool isMocked;
}

enum LocationProblem {
  serviceDisabled,
  permissionDenied,
  permissionDeniedForever,
}

class LocationUnavailableException implements Exception {
  const LocationUnavailableException(
    this.message, {
    this.problem = LocationProblem.permissionDenied,
  });

  final String message;
  final LocationProblem problem;

  bool get canOpenSettings =>
      problem == LocationProblem.serviceDisabled ||
      problem == LocationProblem.permissionDeniedForever;

  @override
  String toString() => message;
}

class LocationService {
  static const _fixTimeout = Duration(seconds: 20);
  static const _sampleTimeout = Duration(seconds: 20);

  Future<GpsReading> current() async {
    if (!await Geolocator.isLocationServiceEnabled()) {
      throw const LocationUnavailableException(
        'Layanan lokasi tidak aktif. Aktifkan GPS perangkat.',
        problem: LocationProblem.serviceDisabled,
      );
    }
    var permission = await Geolocator.checkPermission();
    if (permission == LocationPermission.denied) {
      permission = await Geolocator.requestPermission();
    }
    if (permission == LocationPermission.denied) {
      throw const LocationUnavailableException(
        'Izin lokasi ditolak.',
        problem: LocationProblem.permissionDenied,
      );
    }
    if (permission == LocationPermission.deniedForever) {
      throw const LocationUnavailableException(
        'Izin lokasi ditolak permanen. Buka pengaturan aplikasi.',
        problem: LocationProblem.permissionDeniedForever,
      );
    }

    final position = await Geolocator.getCurrentPosition(
      locationSettings: const LocationSettings(
        accuracy: LocationAccuracy.high,
        timeLimit: _fixTimeout,
      ),
    );
    var best = _reading(position);
    if (best.accuracyMeters <= AppConfig.accuracyThresholdMeters) return best;

    // A single Android location fix can be a stale/coarse network result. Keep
    // listening briefly and use the most precise fix available before blocking
    // attendance; the server still enforces the same 100 m accuracy limit.
    final result = Completer<GpsReading>();
    StreamSubscription<Position>? subscription;
    final timeout = Timer(_sampleTimeout, () {
      if (!result.isCompleted) result.complete(best);
    });
    try {
      subscription =
          Geolocator.getPositionStream(
            locationSettings: const LocationSettings(
              accuracy: LocationAccuracy.high,
              distanceFilter: 0,
            ),
          ).listen(
            (sample) {
              final reading = _reading(sample);
              if (reading.accuracyMeters < best.accuracyMeters) best = reading;
              if (best.accuracyMeters <= AppConfig.accuracyThresholdMeters &&
                  !result.isCompleted) {
                result.complete(best);
              }
            },
            onError: (_) {
              if (!result.isCompleted) result.complete(best);
            },
            onDone: () {
              if (!result.isCompleted) result.complete(best);
            },
          );
      return await result.future;
    } finally {
      timeout.cancel();
      await subscription?.cancel();
    }
  }

  GpsReading _reading(Position position) => GpsReading(
    latitude: position.latitude,
    longitude: position.longitude,
    accuracyMeters: position.accuracy,
    // Server still checks and rejects mock location reports.
    isMocked: position.isMocked,
  );

  /// Membuka pengaturan lokasi (GPS mati) atau pengaturan aplikasi (izin
  /// ditolak permanen) agar karyawan dapat memperbaiki sendiri.
  Future<void> openSettings(LocationProblem problem) async {
    if (problem == LocationProblem.serviceDisabled) {
      await Geolocator.openLocationSettings();
      return;
    }
    await Geolocator.openAppSettings();
  }
}
