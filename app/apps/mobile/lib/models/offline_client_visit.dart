class OfflineClientVisitEntry {
  const OfflineClientVisitEntry({
    required this.idempotencyKey,
    required this.kind,
    required this.clientName,
    required this.clientAddress,
    required this.notes,
    required this.latitude,
    required this.longitude,
    required this.accuracyMeters,
    required this.photoPath,
    required this.photoName,
    required this.clientCapturedAt,
    this.scheduleId,
    this.visitType,
    this.status = 'PENDING',
    this.lastError,
    this.lastAttemptAt,
  });

  /// `AD_HOC` untuk kunjungan langsung, `SCHEDULED` untuk check-in/out jadwal.
  final String kind;
  final String? scheduleId;
  final String? visitType;
  final String clientName;
  final String clientAddress;
  final String notes;
  final double? latitude;
  final double? longitude;
  final double accuracyMeters;
  final String photoPath;
  final String photoName;
  final DateTime clientCapturedAt;
  final String idempotencyKey;
  final String status;
  final String? lastError;
  final DateTime? lastAttemptAt;

  bool get isAdHoc => kind == 'AD_HOC';
  bool get isFailed => status == 'FAILED';
  bool get isPending => !isFailed;

  OfflineClientVisitEntry copyWith({
    String? status,
    String? lastError,
    bool clearLastError = false,
    DateTime? lastAttemptAt,
  }) {
    return OfflineClientVisitEntry(
      idempotencyKey: idempotencyKey,
      kind: kind,
      scheduleId: scheduleId,
      visitType: visitType,
      clientName: clientName,
      clientAddress: clientAddress,
      notes: notes,
      latitude: latitude,
      longitude: longitude,
      accuracyMeters: accuracyMeters,
      photoPath: photoPath,
      photoName: photoName,
      clientCapturedAt: clientCapturedAt,
      status: status ?? this.status,
      lastError: clearLastError ? null : (lastError ?? this.lastError),
      lastAttemptAt: lastAttemptAt ?? this.lastAttemptAt,
    );
  }

  Map<String, dynamic> toJson() => {
    'idempotencyKey': idempotencyKey,
    'kind': kind,
    'scheduleId': scheduleId,
    'visitType': visitType,
    'clientName': clientName,
    'clientAddress': clientAddress,
    'notes': notes,
    'latitude': latitude,
    'longitude': longitude,
    'accuracyMeters': accuracyMeters,
    'photoPath': photoPath,
    'photoName': photoName,
    'clientCapturedAt': clientCapturedAt.toUtc().toIso8601String(),
    'status': status,
    'lastError': lastError,
    'lastAttemptAt': lastAttemptAt?.toUtc().toIso8601String(),
  };

  factory OfflineClientVisitEntry.fromJson(Map<String, dynamic> json) {
    return OfflineClientVisitEntry(
      idempotencyKey: json['idempotencyKey'] as String? ?? '',
      kind: json['kind'] as String? ?? 'AD_HOC',
      scheduleId: json['scheduleId'] as String?,
      visitType: json['visitType'] as String?,
      clientName: json['clientName'] as String? ?? '',
      clientAddress: json['clientAddress'] as String? ?? '',
      notes: json['notes'] as String? ?? '',
      latitude: (json['latitude'] as num?)?.toDouble(),
      longitude: (json['longitude'] as num?)?.toDouble(),
      accuracyMeters: (json['accuracyMeters'] as num?)?.toDouble() ?? 0,
      photoPath: json['photoPath'] as String? ?? '',
      photoName: json['photoName'] as String? ?? 'kunjungan.jpg',
      clientCapturedAt:
          DateTime.tryParse(json['clientCapturedAt'] as String? ?? '') ??
          DateTime.now().toUtc(),
      status: json['status'] == 'FAILED' ? 'FAILED' : 'PENDING',
      lastError: json['lastError'] as String?,
      lastAttemptAt: DateTime.tryParse(json['lastAttemptAt'] as String? ?? ''),
    );
  }
}
