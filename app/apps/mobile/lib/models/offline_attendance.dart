class OfflineAttendanceEntry {
  const OfflineAttendanceEntry({
    required this.type,
    required this.latitude,
    required this.longitude,
    required this.accuracyMeters,
    required this.isMockLocation,
    required this.clientCapturedAt,
    required this.photoPath,
    required this.idempotencyKey,
    this.workMode = 'OFFICE',
    this.outOfTownReason,
    this.locationNote,
    this.workPlanItems = const [],
    this.deviceId,
    this.deviceName,
    this.devicePlatform,
    this.deviceModel,
    this.deviceManufacturer,
    this.status = 'PENDING',
    this.lastError,
    this.lastAttemptAt,
  });

  final String type;
  final double latitude;
  final double longitude;
  final double accuracyMeters;
  final bool isMockLocation;
  final DateTime clientCapturedAt;
  final String photoPath;
  final String idempotencyKey;
  final String workMode;
  final String? outOfTownReason;
  final String? locationNote;
  final List<String> workPlanItems;
  final String? deviceId;
  final String? deviceName;
  final String? devicePlatform;
  final String? deviceModel;
  final String? deviceManufacturer;
  final String status;
  final String? lastError;
  final DateTime? lastAttemptAt;

  bool get isFailed => status == 'FAILED';
  bool get isPending => !isFailed;

  Map<String, String> get deviceHeaders => {
    if (deviceId != null && deviceId!.isNotEmpty) 'x-device-id': deviceId!,
    if (deviceName != null && deviceName!.isNotEmpty)
      'x-device-name': deviceName!,
    if (devicePlatform != null && devicePlatform!.isNotEmpty)
      'x-device-platform': devicePlatform!,
    if (deviceModel != null && deviceModel!.isNotEmpty)
      'x-device-model': deviceModel!,
    if (deviceManufacturer != null && deviceManufacturer!.isNotEmpty)
      'x-device-manufacturer': deviceManufacturer!,
  };

  DateTime get localCapturedDay {
    final local = clientCapturedAt.toLocal();
    return DateTime(local.year, local.month, local.day);
  }

  OfflineAttendanceEntry copyWith({
    String? status,
    String? lastError,
    bool clearLastError = false,
    DateTime? lastAttemptAt,
  }) {
    return OfflineAttendanceEntry(
      type: type,
      latitude: latitude,
      longitude: longitude,
      accuracyMeters: accuracyMeters,
      isMockLocation: isMockLocation,
      clientCapturedAt: clientCapturedAt,
      photoPath: photoPath,
      idempotencyKey: idempotencyKey,
      workMode: workMode,
      outOfTownReason: outOfTownReason,
      locationNote: locationNote,
      workPlanItems: workPlanItems,
      deviceId: deviceId,
      deviceName: deviceName,
      devicePlatform: devicePlatform,
      deviceModel: deviceModel,
      deviceManufacturer: deviceManufacturer,
      status: status ?? this.status,
      lastError: clearLastError ? null : (lastError ?? this.lastError),
      lastAttemptAt: lastAttemptAt ?? this.lastAttemptAt,
    );
  }

  Map<String, dynamic> toJson() => {
    'type': type,
    'latitude': latitude,
    'longitude': longitude,
    'accuracyMeters': accuracyMeters,
    'isMockLocation': isMockLocation,
    'clientCapturedAt': clientCapturedAt.toUtc().toIso8601String(),
    'photoPath': photoPath,
    'idempotencyKey': idempotencyKey,
    'workMode': workMode,
    'outOfTownReason': outOfTownReason,
    'locationNote': locationNote,
    'workPlanItems': workPlanItems,
    'deviceId': deviceId,
    'deviceName': deviceName,
    'devicePlatform': devicePlatform,
    'deviceModel': deviceModel,
    'deviceManufacturer': deviceManufacturer,
    'status': status,
    'lastError': lastError,
    'lastAttemptAt': lastAttemptAt?.toUtc().toIso8601String(),
  };

  factory OfflineAttendanceEntry.fromJson(Map<String, dynamic> json) {
    final rawItems = json['workPlanItems'];
    return OfflineAttendanceEntry(
      type: json['type'] as String? ?? 'CHECK_IN',
      latitude: (json['latitude'] as num?)?.toDouble() ?? 0,
      longitude: (json['longitude'] as num?)?.toDouble() ?? 0,
      accuracyMeters: (json['accuracyMeters'] as num?)?.toDouble() ?? 0,
      isMockLocation: json['isMockLocation'] as bool? ?? false,
      clientCapturedAt:
          DateTime.tryParse(json['clientCapturedAt'] as String? ?? '') ??
          DateTime.now().toUtc(),
      photoPath: json['photoPath'] as String? ?? '',
      idempotencyKey: json['idempotencyKey'] as String? ?? '',
      workMode: json['workMode'] as String? ?? 'OFFICE',
      outOfTownReason: json['outOfTownReason'] as String?,
      locationNote: json['locationNote'] as String?,
      workPlanItems: rawItems is List
          ? rawItems.whereType<String>().toList(growable: false)
          : const [],
      deviceId: json['deviceId'] as String?,
      deviceName: json['deviceName'] as String?,
      devicePlatform: json['devicePlatform'] as String?,
      deviceModel: json['deviceModel'] as String?,
      deviceManufacturer: json['deviceManufacturer'] as String?,
      status: json['status'] == 'FAILED' ? 'FAILED' : 'PENDING',
      lastError: json['lastError'] as String?,
      lastAttemptAt: DateTime.tryParse(json['lastAttemptAt'] as String? ?? ''),
    );
  }
}
