class OfflineSubmissionEntry {
  const OfflineSubmissionEntry({
    required this.idempotencyKey,
    required this.kind,
    required this.payload,
    this.attachmentPath,
    this.attachmentFilename,
    this.attachmentContentType,
    this.status = 'PENDING',
    this.lastError,
    this.lastAttemptAt,
  });

  final String idempotencyKey;
  final String kind;
  final Map<String, dynamic> payload;
  final String? attachmentPath;
  final String? attachmentFilename;
  final String? attachmentContentType;
  final String status;
  final String? lastError;
  final DateTime? lastAttemptAt;

  bool get isFailed => status == 'FAILED';

  OfflineSubmissionEntry copyWith({
    String? status,
    String? lastError,
    bool clearLastError = false,
    DateTime? lastAttemptAt,
  }) => OfflineSubmissionEntry(
    idempotencyKey: idempotencyKey,
    kind: kind,
    payload: payload,
    attachmentPath: attachmentPath,
    attachmentFilename: attachmentFilename,
    attachmentContentType: attachmentContentType,
    status: status ?? this.status,
    lastError: clearLastError ? null : (lastError ?? this.lastError),
    lastAttemptAt: lastAttemptAt ?? this.lastAttemptAt,
  );

  Map<String, dynamic> toJson() => {
    'idempotencyKey': idempotencyKey,
    'kind': kind,
    'payload': payload,
    'attachmentPath': attachmentPath,
    'attachmentFilename': attachmentFilename,
    'attachmentContentType': attachmentContentType,
    'status': status,
    'lastError': lastError,
    'lastAttemptAt': lastAttemptAt?.toUtc().toIso8601String(),
  };

  factory OfflineSubmissionEntry.fromJson(Map<String, dynamic> json) {
    final payload = json['payload'];
    if (payload is! Map<String, dynamic>) {
      throw const FormatException('payload pengajuan offline tidak valid');
    }
    final key = json['idempotencyKey'];
    final kind = json['kind'];
    if (key is! String || key.isEmpty || kind is! String || kind.isEmpty) {
      throw const FormatException('identitas pengajuan offline tidak valid');
    }
    return OfflineSubmissionEntry(
      idempotencyKey: key,
      kind: kind,
      payload: payload,
      attachmentPath: json['attachmentPath'] as String?,
      attachmentFilename: json['attachmentFilename'] as String?,
      attachmentContentType: json['attachmentContentType'] as String?,
      status: json['status'] == 'FAILED' ? 'FAILED' : 'PENDING',
      lastError: json['lastError'] as String?,
      lastAttemptAt: DateTime.tryParse(json['lastAttemptAt'] as String? ?? ''),
    );
  }
}
