class AttendanceLog {
  const AttendanceLog({
    required this.id,
    required this.type,
    required this.timestampServer,
    this.clientCapturedAt,
    required this.distanceMeters,
    required this.accuracyMeters,
    required this.isSuspicious,
    required this.photoUrl,
    this.workDate,
    this.latitude,
    this.longitude,
    this.isMockLocation = false,
    this.deviceInfo,
    this.deviceName,
    this.deviceId,
    this.deviceModel,
    this.deviceManufacturer,
    this.workMode = 'OFFICE',
    this.outOfRadius = false,
    this.outOfTownReason,
    this.approvalStatus = 'APPROVED',
    this.currentApprovalLevel = 0,
    this.rejectionReason,
    this.attendanceStatus,
    this.lateMinutes = 0,
    this.earlyLeaveMinutes = 0,
    this.workPatternId,
  });

  factory AttendanceLog.fromJson(Map<String, dynamic> json) {
    return AttendanceLog(
      id: json['id'] as String? ?? '',
      type: json['type'] as String? ?? 'CHECK_IN',
      timestampServer:
          DateTime.tryParse(json['timestampServer'] as String? ?? '') ??
          DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
      clientCapturedAt: DateTime.tryParse(json['clientCapturedAt'] as String? ?? ''),
      workDate: DateTime.tryParse(json['workDate'] as String? ?? ''),
      distanceMeters: (json['distanceMeters'] as num?)?.toDouble() ?? 0,
      accuracyMeters: (json['accuracyMeters'] as num?)?.toDouble() ?? 0,
      isSuspicious: json['isSuspicious'] as bool? ?? false,
      photoUrl: json['photoUrl'] as String? ?? '',
      latitude: (json['latitude'] as num?)?.toDouble(),
      longitude: (json['longitude'] as num?)?.toDouble(),
      isMockLocation: json['isMockLocation'] as bool? ?? false,
      deviceInfo: json['deviceInfo'] as String?,
      deviceName: json['deviceName'] as String?,
      deviceId: json['deviceId'] as String?,
      deviceModel: json['deviceModel'] as String?,
      deviceManufacturer: json['deviceManufacturer'] as String?,
      workMode: json['workMode'] as String? ?? 'OFFICE',
      outOfRadius: json['outOfRadius'] as bool? ?? false,
      outOfTownReason: json['outOfTownReason'] as String?,
      approvalStatus: json['approvalStatus'] as String? ?? 'APPROVED',
      currentApprovalLevel:
          (json['currentApprovalLevel'] as num?)?.toInt() ?? 0,
      rejectionReason: json['rejectionReason'] as String?,
      attendanceStatus: json['attendanceStatus'] as String?,
      lateMinutes: (json['lateMinutes'] as num?)?.toInt() ?? 0,
      earlyLeaveMinutes: (json['earlyLeaveMinutes'] as num?)?.toInt() ?? 0,
      workPatternId: json['workPatternId'] as String?,
    );
  }

  final String id;
  final String type;
  final DateTime timestampServer;
  final DateTime? clientCapturedAt;
  final DateTime? workDate;
  final double distanceMeters;
  final double accuracyMeters;
  final bool isSuspicious;
  final String photoUrl;
  final double? latitude;
  final double? longitude;
  final bool isMockLocation;
  final String? deviceInfo;
  final String? deviceName;
  final String? deviceId;
  final String? deviceModel;
  final String? deviceManufacturer;
  final String workMode;
  final bool outOfRadius;
  final String? outOfTownReason;
  final String approvalStatus;
  final int currentApprovalLevel;
  final String? rejectionReason;
  final String? attendanceStatus;
  final int lateMinutes;
  final int earlyLeaveMinutes;
  final String? workPatternId;

  /// Waktu kejadian asli (perangkat) bila ada; fallback ke waktu server.
  DateTime get eventTime => (clientCapturedAt ?? timestampServer).toUtc();

  bool get isLate => attendanceStatus == 'LATE' || lateMinutes > 0;
  bool get isEarlyLeave =>
      attendanceStatus == 'EARLY_LEAVE' || earlyLeaveMinutes > 0;
  bool get isCheckIn => type == 'CHECK_IN';
  bool get isCheckOut => type == 'CHECK_OUT';
  bool get isOutOfTown => workMode == 'OUT_OF_TOWN';
  bool get isApprovalPending => approvalStatus == 'PENDING';
  bool get isApprovalRejected => approvalStatus == 'REJECTED';
  String get label => isCheckIn ? 'Check-in' : 'Check-out';
}

/// Status presensi dari `GET /api/attendance/me`.
/// Field sesi terbuka bisa hadir dengan beberapa nama agar tidak fallback
/// diam-diam ke CHECK_IN bila server memakai penamaan berbeda.
class AttendanceOverview {
  const AttendanceOverview({
    required this.attendance,
    this.openSession,
    this.lastAttendance,
    this.requiresCheckout,
    this.timezone,
    this.fromCache = false,
  });

  factory AttendanceOverview.fromJson(
    Map<String, dynamic> json, {
    bool fromCache = false,
  }) {
    final rawAttendance = json['attendance'];
    final attendance = rawAttendance is List
        ? rawAttendance
              .whereType<Map<String, dynamic>>()
              .map(AttendanceLog.fromJson)
              .toList(growable: false)
        : const <AttendanceLog>[];
    Map<String, dynamic>? asMap(dynamic value) =>
        value is Map<String, dynamic> ? value : null;
    final openRaw = asMap(json['openSession'] ?? json['open_session']);
    final lastRaw = asMap(json['lastAttendance'] ?? json['last_attendance']);
    final requiresRaw = json.containsKey('requiresCheckout')
        ? json['requiresCheckout']
        : json['requires_checkout'];
    final hasOpenField =
        json.containsKey('openSession') || json.containsKey('open_session');
    final hasRequiresField =
        json.containsKey('requiresCheckout') ||
        json.containsKey('requires_checkout');
    var openSession = openRaw == null
        ? null
        : AttendanceLog.fromJson(openRaw);
    var lastAttendance = lastRaw == null
        ? null
        : AttendanceLog.fromJson(lastRaw);
    if (lastAttendance == null && attendance.isNotEmpty) {
      var latest = attendance.first;
      for (final row in attendance.skip(1)) {
        if (row.eventTime.isAfter(latest.eventTime)) latest = row;
      }
      lastAttendance = latest;
    }
    var requiresCheckout = requiresRaw is bool ? requiresRaw : null;
    final now = DateTime.now().toUtc();
    if (!hasOpenField && !hasRequiresField) {
      // Server lama hanya mengirim daftar riwayat: turunkan dari kejadian
      // terakhir dalam window 48 jam, bukan langsung CHECK_IN.
      var latest = attendance.isEmpty ? null : attendance.first;
      for (final row in attendance.skip(1)) {
        if (latest == null || row.eventTime.isAfter(latest.eventTime)) {
          latest = row;
        }
      }
      final age = latest == null ? null : now.difference(latest.eventTime);
      if (latest != null &&
          latest.isCheckIn &&
          age != null &&
          age >= const Duration(minutes: -5) &&
          age <= const Duration(hours: 48)) {
        openSession = latest;
        requiresCheckout = true;
      } else {
        requiresCheckout = false;
      }
    }
    if (openSession == null && requiresCheckout == true) {
      if (lastAttendance?.isCheckIn == true) openSession = lastAttendance;
    }
    return AttendanceOverview(
      attendance: attendance,
      openSession: openSession,
      lastAttendance: lastAttendance,
      requiresCheckout: requiresCheckout,
      timezone: json['timezone'] as String?,
      fromCache: fromCache,
    );
  }

  final List<AttendanceLog> attendance;
  final AttendanceLog? openSession;
  final AttendanceLog? lastAttendance;
  final bool? requiresCheckout;
  final String? timezone;
  final bool fromCache;
}
