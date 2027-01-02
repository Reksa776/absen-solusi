import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../api/api_client.dart';
import '../core/app_config.dart';
import '../core/connection_manager.dart';
import '../core/time_zone.dart';
import '../models/attendance_log.dart';
import '../models/broadcast.dart';
import '../models/employee_request.dart';
import '../models/leave.dart';
import '../models/member_device.dart';
import '../models/office_location.dart';
import '../models/offline_attendance.dart';
import '../models/offline_client_visit.dart';
import '../models/offline_submission.dart';
import '../models/schedule.dart';
import '../models/warning_letter.dart';
import '../models/work_plan.dart';
import '../services/app_update_service.dart';
import '../services/attendance_reminder_service.dart';
import '../services/auth_service.dart';
import '../services/live_sync.dart';
import '../services/location_service.dart';
import '../services/offline_attendance_queue.dart';
import '../services/offline_photo_storage.dart';
import '../services/push_service.dart';
import '../theme/app_theme.dart';
import '../widgets/geofence_map.dart' show distanceMeters;
import '../widgets/work_plan_card.dart';
import '../widgets/work_plan_editor.dart';
import 'broadcasts_screen.dart';
import 'camera_screen.dart';
import 'client_visits_screen.dart';
import 'correction_form_screen.dart';
import 'employee_requests_screen.dart';
import 'history_screen.dart';
import 'leave_form_screen.dart';
import 'payslips_screen.dart';
import 'profile_screen.dart';
import 'schedule_screen.dart';
import 'warning_letters_screen.dart';
import 'work_permit_form_screen.dart';
import 'work_projections_screen.dart';
import 'workspace_picker_screen.dart';

typedef PhotoTaker = Future<Uint8List?> Function(BuildContext context);

const List<String> _monthShort = [
  'Jan',
  'Feb',
  'Mar',
  'Apr',
  'Mei',
  'Jun',
  'Jul',
  'Agu',
  'Sep',
  'Okt',
  'Nov',
  'Des',
];

String _two(int value) => value.toString().padLeft(2, '0');

String _timeText(DateTime value) => '${_two(value.hour)}:${_two(value.minute)}';

String _shortDate(DateTime value) {
  return '${value.day} ${_monthShort[value.month - 1]} ${value.year}';
}

String _zoneLabel(String timezone) => indonesiaZoneLabel(timezone);

/// Sesi CHECK_IN terbuka dari hari sebelumnya masih bisa ditutup CHECK_OUT
/// sampai 48 jam (selaras dengan OPEN_SESSION_MAX_HOURS di server).
const Duration _openSessionWindow = Duration(hours: 48);

class HomeScreen extends StatefulWidget {
  const HomeScreen({
    super.key,
    required this.auth,
    this.locationService,
    this.photoTaker,
    this.pushService,
    this.offlineQueue,
    this.offlineDirectory,
    this.reminderService,
    this.updateService,
    this.onOpenActivity,
    this.embedded = false,
  });

  final AuthService auth;
  final LocationService? locationService;
  final PhotoTaker? photoTaker;
  final PushService? pushService;
  final OfflineAttendanceQueue? offlineQueue;
  final Future<Directory> Function()? offlineDirectory;
  final AttendanceReminderService? reminderService;
  final AppUpdateService? updateService;
  final VoidCallback? onOpenActivity;
  final bool embedded;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> with WidgetsBindingObserver {
  late final LocationService _location;
  late final OfflineAttendanceQueue _offlineQueue;
  late final AttendanceReminderService _reminders;
  int _pendingOffline = 0;
  int _failedOffline = 0;
  int _pendingSubmissions = 0;
  int _failedSubmissions = 0;
  int _pendingVisits = 0;
  int _failedVisits = 0;
  String? _offlineQueueError;
  List<OfflineAttendanceEntry> _pendingEntries = const [];
  bool _syncingOffline = false;
  Timer? _offlineRetry;
  List<OfficeLocation> _offices = const [];
  List<AttendanceLog> _history = const [];
  List<AttendanceLog> _today = const [];
  AttendanceLog? _serverOpenSession;
  bool _forceCheckout = false;
  int _loadGeneration = 0;
  WorkSchedule? _schedule;
  MemberDevice? _device;
  bool _refreshingDevice = false;
  bool _wfhToday = false;
  List<WfhRequest> _wfhRequests = const [];
  String _wfhReason = '';
  List<BroadcastMessage> _broadcasts = const [];
  List<WarningLetter> _warnings = const [];
  LeaveBalance? _leaveBalance;
  Uint8List? _avatarBytes;
  Uint8List? _companyLogoBytes;
  bool _showMoreServices = false;
  bool _outOfTown = false;
  String _outOfTownReason = '';
  String _workMode = 'OFFICE';
  String _locationNote = '';
  List<String> _workPlanTitles = const [];
  Uint8List? _planAttachmentBytes;
  String _planAttachmentName = 'rencana.jpg';
  WorkPlan? _workPlan;
  List<WorkPlan> _leaderWorkPlans = const [];
  int _leaderTeamSize = 0;
  String? _busyWorkPlanItemId;
  GpsReading? _gps;
  bool _loading = true;
  bool _locating = false;
  bool _submitting = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _location = widget.locationService ?? LocationService();
    _offlineQueue = widget.offlineQueue ?? OfflineAttendanceQueue();
    _reminders = widget.reminderService ?? AttendanceReminderService();
    widget.auth.api.connection?.addListener(_onConnectionChanged);
    unawaited(_refreshOffline().then((_) => _syncOffline(showMessage: false)));
    // Retry berkala + probe ulang endpoint: koneksi yang pulih menyinkronkan
    // antrean tanpa aksi user, dan indikator jalur ikut diperbarui.
    _offlineRetry = Timer.periodic(const Duration(seconds: 15), (_) {
      if (!mounted) return;
      unawaited(_retryOfflineSync());
    });
    unawaited(
      PushRegistrar.register(
        widget.auth.api,
        widget.pushService ?? const NoopPushService(),
      ),
    );
    unawaited(_loadAvatar());
    unawaited(_loadCompanyLogo());
    LiveSync.instance.addListener(_onLiveSync);
    _load();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.auth.api.connection?.removeListener(_onConnectionChanged);
    LiveSync.instance.removeListener(_onLiveSync);
    _offlineRetry?.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) unawaited(_onResume());
  }

  Future<void> _onResume() async {
    if (!mounted) return;
    await widget.auth.api.connection?.refresh();
    if (!mounted) return;
    await _refreshOffline();
    if (_hasOfflineItems && !_syncingOffline) {
      await _syncOffline(showMessage: false);
    }
    if (mounted && !_submitting) await _load(silent: true);
  }

  Future<void> _retryOfflineSync() async {
    // Probe/fail over first so queued writes use the recovered endpoint rather
    // than racing the connection check and retrying against a dead server.
    await widget.auth.api.connection?.refresh();
    if (!mounted) return;
    await _refreshOffline();
    if (_hasOfflineItems && !_syncingOffline) {
      await _syncOffline(showMessage: false);
    }
  }

  void _onConnectionChanged() {
    if (!mounted) return;
    setState(() {});
    final connection = widget.auth.api.connection;
    final hasFailedItems =
        _failedOffline > 0 || _failedSubmissions > 0 || _failedVisits > 0;
    if (connection != null &&
        !connection.isOffline &&
        (_hasOfflineItems || hasFailedItems) &&
        !_syncingOffline) {
      // A queued item may have been marked failed by the previous endpoint
      // (for example, the local replica). Retry it once when routing switches
      // to a recovered endpoint, preserving its idempotency key.
      unawaited(_syncOffline(retryFailed: true, showMessage: false));
    }
  }

  bool get _hasOfflineItems =>
      _pendingOffline > 0 || _pendingSubmissions > 0 || _pendingVisits > 0;

  void _onLiveSync() {
    if (mounted && !_submitting) unawaited(_load(silent: true));
  }

  Future<void> _load({bool silent = false}) async {
    final generation = ++_loadGeneration;
    if (!silent) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final results = await Future.wait([
        widget.auth.api.activeOffices(),
        widget.auth.api.attendanceOverview(),
        widget.auth.api.myWfh(),
        widget.auth.api.myBroadcasts(),
        widget.auth.api.myWarningLetters(),
        widget.auth.api.todayWorkPlan(),
      ]);
      if (!mounted || generation != _loadGeneration) return;
      final overview = results[1] as AttendanceOverview;
      setState(() {
        _offices = results[0] as List<OfficeLocation>;
        if (overview.fromCache) {
          // Snapshot offline bisa lebih lama dari aksi lokal terbaru. Gabungkan
          // agar openSession/pending check-out terbaru tidak tertimpa cache.
          final merged = <String, AttendanceLog>{
            for (final row in overview.attendance) row.id: row,
          };
          for (final row in _history) {
            final existing = merged[row.id];
            if (existing == null || row.eventTime.isAfter(existing.eventTime)) {
              merged[row.id] = row;
            }
          }
          _history = merged.values.toList(growable: false)
            ..sort((left, right) => right.eventTime.compareTo(left.eventTime));
          final cachedOpen = overview.openSession ??
              (overview.requiresCheckout == true &&
                      overview.lastAttendance?.isCheckIn == true
                  ? overview.lastAttendance
                  : null);
          if (cachedOpen != null &&
              (_serverOpenSession == null ||
                  cachedOpen.eventTime.isAfter(_serverOpenSession!.eventTime))) {
            _serverOpenSession = cachedOpen;
          }
        } else {
          _history = overview.attendance;
          _serverOpenSession = overview.openSession ??
              (overview.requiresCheckout == true &&
                      overview.lastAttendance?.isCheckIn == true
                  ? overview.lastAttendance
                  : null);
        }
        _today = _history.where(_isToday).toList(growable: false);
        _wfhRequests = results[2] as List<WfhRequest>;
        _wfhToday = _wfhRequests.any(
          (row) =>
              row.status == 'APPROVED' && _isSameDay(row.date, DateTime.now()),
        );
        _broadcasts = results[3] as List<BroadcastMessage>;
        _warnings = results[4] as List<WarningLetter>;
        _workPlan = results[5] as WorkPlan?;
        _loading = false;
      });
      try {
        final schedule = await widget.auth.api.workSchedule();
        if (mounted) setState(() => _schedule = schedule);
      } catch (_) {
        // Kartu header tetap bisa dipakai; jadwal tampil kosong bila gagal.
      }
      try {
        final teamPlans = await widget.auth.api.leaderWorkPlans(
          date: DateTime.now(),
        );
        if (mounted) {
          setState(() {
            _leaderWorkPlans = teamPlans.workPlans;
            _leaderTeamSize = teamPlans.teamSize;
          });
        }
      } catch (_) {
        // Kegagalan monitoring tidak mengganggu presensi pribadi.
      }
      try {
        final device = await widget.auth.api.myDevice();
        if (mounted) setState(() => _device = device);
      } catch (_) {
        // Status perangkat bersifat informatif; server tetap menolak aksi
        // check-in jika perangkat belum disetujui.
      }
      try {
        final balance = await widget.auth.api.myLeaveBalance();
        if (mounted) setState(() => _leaveBalance = balance);
      } catch (_) {
        // Kuota cuti bersifat informatif; badge menampilkan tanda kosong.
      }
      unawaited(_syncReminders());
    } on ApiException catch (error) {
      if (!mounted) return;
      setState(() {
        _error = messageForApiError(error);
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _error = 'Data absensi tidak dapat dimuat.';
        _loading = false;
      });
    }
  }

  Future<void> _loadAvatar() async {
    try {
      final photo = await widget.auth.api.myProfilePhoto();
      if (!photo.hasPhoto) return;
      final bytes = await widget.auth.api.profilePhotoBytes(photo.photoUrl!);
      if (!mounted || bytes == null) return;
      setState(() => _avatarBytes = bytes);
    } catch (_) {
      // Avatar jatuh ke inisial bila foto belum tersedia.
    }
  }

  Future<void> _loadCompanyLogo() async {
    try {
      final bytes = await widget.auth.api.companyLogoBytes();
      if (!mounted) return;
      setState(() => _companyLogoBytes = bytes);
    } catch (_) {
      // Logo opsional; header memakai ikon perusahaan bila belum diunggah.
    }
  }

  Future<void> _refreshDevice() async {
    if (_refreshingDevice) return;
    setState(() => _refreshingDevice = true);
    try {
      final device = await widget.auth.api.myDevice();
      if (!mounted) return;
      setState(() => _device = device);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            device == null
                ? 'Perangkat ini belum terdaftar. Login ulang dari aplikasi mobile.'
                : device.isApproved
                ? 'Perangkat sudah disetujui dan siap dipakai absensi.'
                : device.isRevoked
                ? 'Perangkat dicabut. Minta Admin HR mengaktifkan perangkat baru.'
                : 'Perangkat masih menunggu persetujuan Admin HR.',
          ),
        ),
      );
    } on ApiException catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(messageForApiError(error))));
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Status perangkat tidak dapat diperiksa.'),
        ),
      );
    } finally {
      if (mounted) setState(() => _refreshingDevice = false);
    }
  }

  Future<void> _syncReminders() async {
    try {
      final settings = await _reminders.loadSettings();
      if (!settings.enabled) return;
      final schedule = await widget.auth.api.workSchedule();
      final todayLogs = [..._today]
        ..sort((left, right) => left.eventTime.compareTo(right.eventTime));
      await _reminders.sync(
        schedule: schedule,
        settings: settings,
        checkedInToday: _today.any((row) => row.isCheckIn),
        checkedOutToday: todayLogs.isNotEmpty && todayLogs.last.isCheckOut,
      );
    } catch (_) {
      // Pengingat bersifat opsional dan tidak boleh mengganggu absensi.
    }
  }

  bool _isSameDay(DateTime value, DateTime reference) {
    final zone = _schedule?.timezone ?? _office?.timezone ?? 'Asia/Jakarta';
    final zonedValue = dateTimeInZone(value, zone);
    final zonedReference = dateTimeInZone(reference, zone);
    return zonedValue.year == zonedReference.year &&
        zonedValue.month == zonedReference.month &&
        zonedValue.day == zonedReference.day;
  }

  OfficeLocation? get _office {
    if (_offices.isEmpty) return null;
    final gps = _gps;
    if (gps == null) return _offices.first;
    var best = _offices.first;
    var bestDistance = distanceMeters(
      gps.latitude,
      gps.longitude,
      best.latitude,
      best.longitude,
    );
    for (final candidate in _offices.skip(1)) {
      final distance = distanceMeters(
        gps.latitude,
        gps.longitude,
        candidate.latitude,
        candidate.longitude,
      );
      if (distance < bestDistance) {
        best = candidate;
        bestDistance = distance;
      }
    }
    return best;
  }

  bool _isToday(AttendanceLog log) {
    // Hari mengikuti waktu kejadian, bukan workDate (sesi overnight bisa
    // memiliki workDate kemarin walau check-out terjadi hari ini).
    return _isSameDay(log.eventTime, DateTime.now());
  }

  bool _withinActiveWindow(DateTime at, DateTime now) {
    final age = now.difference(at);
    return age >= const Duration(minutes: -5) && age <= _openSessionWindow;
  }

  List<({String type, DateTime at, String workMode, String? reason})>
  get _attendanceEvents {
    final now = DateTime.now().toUtc();
    final items =
        <({String type, DateTime at, String workMode, String? reason})>[];
    for (final log in _history) {
      final at = log.eventTime;
      final sameDay = _isSameDay(at, now);
      // Sertakan log hari ini dan sesi overnight yang masih relevan (<= 48 jam)
      // agar check-out yang menutup sesi kemarin tetap dihitung sebagai terakhir.
      if (sameDay || _withinActiveWindow(at, now)) {
        items.add((
          type: log.type,
          at: at,
          workMode: log.workMode,
          reason: log.outOfTownReason,
        ));
      }
    }
    for (final entry in _pendingEntries) {
      final at = entry.clientCapturedAt.toUtc();
      final sameDay = _isSameDay(at, now);
      if (sameDay || _withinActiveWindow(at, now)) {
        items.add((
          type: entry.type,
          at: at,
          workMode: entry.workMode,
          reason: entry.outOfTownReason,
        ));
      }
    }
    items.sort((left, right) => left.at.compareTo(right.at));
    return items;
  }

  String get _nextAction {
    final items = _attendanceEvents;
    final latest = items.isEmpty ? null : items.last;
    // openSession dari server adalah sumber kebenaran untuk sesi lintas hari,
    // kecuali sudah ada check-out lokal yang lebih baru darinya.
    final serverOpen = _serverOpenSession;
    if (serverOpen != null) {
      final closedByLocal = latest != null &&
          latest.type == 'CHECK_OUT' &&
          latest.at.isAfter(serverOpen.eventTime);
      if (!closedByLocal) return 'CHECK_OUT';
    }
    // Penolakan 409 OPEN_SESSION_CHECKOUT_REQUIRED tidak boleh mereset CTA
    // kembali ke Presensi Masuk sebelum sesi ditutup.
    if (_forceCheckout) return 'CHECK_OUT';
    if (latest == null) return 'CHECK_IN';
    // Sesi terakhir yang sudah keluar membuka siklus presensi berikutnya.
    return latest.type == 'CHECK_IN' ? 'CHECK_OUT' : 'CHECK_IN';
  }

  ({String type, DateTime at, String workMode, String? reason})?
  get _openSession {
    if (_nextAction != 'CHECK_OUT') return null;
    final items = _attendanceEvents;
    if (items.isNotEmpty && items.last.type == 'CHECK_IN') return items.last;
    final serverOpen = _serverOpenSession;
    if (serverOpen != null) {
      return (
        type: 'CHECK_IN',
        at: serverOpen.eventTime,
        workMode: serverOpen.workMode,
        reason: serverOpen.outOfTownReason,
      );
    }
    AttendanceLog? latestCheckIn;
    for (final log in _history) {
      if (!log.isCheckIn) continue;
      if (latestCheckIn == null ||
          log.eventTime.isAfter(latestCheckIn.eventTime)) {
        latestCheckIn = log;
      }
    }
    if (latestCheckIn != null) {
      return (
        type: 'CHECK_IN',
        at: latestCheckIn.eventTime,
        workMode: latestCheckIn.workMode,
        reason: latestCheckIn.outOfTownReason,
      );
    }
    if (_forceCheckout) {
      return (
        type: 'CHECK_IN',
        at: DateTime.now().toUtc(),
        workMode: _workMode,
        reason: _outOfTown ? _outOfTownReason : null,
      );
    }
    return null;
  }

  ({String workMode, String? reason})? get _activeSessionMode {
    final latest = _openSession;
    if (latest == null) return null;
    return (workMode: latest.workMode, reason: latest.reason);
  }

  double? get _distance {
    final office = _office;
    final gps = _gps;
    if (office == null || gps == null) return null;
    return distanceMeters(
      gps.latitude,
      gps.longitude,
      office.latitude,
      office.longitude,
    );
  }

  bool get _insideRadius {
    if (_outOfTown) return true;
    final office = _office;
    final distance = _distance;
    if (office == null || distance == null) return false;
    return distance <= office.radiusMeters;
  }

  bool get _deviceBlocked {
    final device = _device;
    return device != null && !device.isApproved;
  }

  bool get _remoteMode => _workMode == 'WFH' || _workMode == 'WFC';

  String get _modeLabel {
    if (_outOfTown) return 'Dinas luar kota';
    if (_workMode == 'WFC') {
      return _locationNote.isEmpty ? 'WFC' : 'WFC · $_locationNote';
    }
    if (_workMode == 'WFH') {
      return _locationNote.isEmpty ? 'WFH' : 'WFH · $_locationNote';
    }
    return 'WFO (Kantor)';
  }

  String get _locationLabel {
    if (_outOfTown) return 'Dinas luar kota';
    if (_remoteMode) return _workMode == 'WFC' ? 'Mode WFC' : 'Mode WFH';
    if (_wfhToday) return 'Di luar radius / WFH';
    if (_gps == null) return 'Lokasi dicek saat absen';
    return _insideRadius ? 'Dalam radius kantor' : 'Di luar radius kantor';
  }

  bool get _locationPositive =>
      _outOfTown || _remoteMode || _wfhToday || (_gps != null && _insideRadius);

  String get _name => widget.auth.user?.name ?? 'Pengguna';

  String get _initials {
    final parts = _name
        .trim()
        .split(RegExp(r'\s+'))
        .where((part) => part.isNotEmpty)
        .take(2);
    final letters = parts
        .map((part) => part.substring(0, 1).toUpperCase())
        .join();
    return letters.isEmpty ? 'A' : letters;
  }

  AttendanceLog? _firstOf(bool Function(AttendanceLog) test) {
    for (final log in _today) {
      if (test(log)) return log;
    }
    return null;
  }

  Future<void> _showLocationHelp(LocationUnavailableException error) async {
    if (!error.canOpenSettings) return;
    final open = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Lokasi tidak tersedia'),
        content: Text(error.message),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Tutup'),
          ),
          FilledButton(
            key: const Key('location-open-settings'),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Buka pengaturan'),
          ),
        ],
      ),
    );
    if (open == true) {
      await _location.openSettings(error.problem);
    }
  }

  Future<Uint8List?> _takePhoto(
    BuildContext context, {
    required OfficeLocation? office,
    required bool inside,
    required double? distance,
  }) {
    final custom = widget.photoTaker;
    if (custom != null) return custom(context);
    return Navigator.of(context).push<Uint8List>(
      MaterialPageRoute<Uint8List>(
        builder: (_) => CameraScreen(
          insideGeofence: inside,
          officeName: office?.name,
          distanceMeters: distance,
          wfh: _wfhToday || _outOfTown || _remoteMode,
        ),
      ),
    );
  }

  /// Izin GPS diminta saat tombol presensi ditekan, bukan saat aplikasi dibuka.
  Future<void> _startAttendance() async {
    if (_locating || _submitting) return;
    final action = _nextAction;
    if (action == 'CHECK_IN') {
      if (!await _openModeSheet() || !mounted) return;
    } else {
      final session = _activeSessionMode;
      if (session != null) {
        setState(() {
          _workMode = session.workMode == 'OUT_OF_TOWN'
              ? 'OFFICE'
              : session.workMode;
          _outOfTown = session.workMode == 'OUT_OF_TOWN';
          _outOfTownReason = session.reason ?? '';
        });
      }
    }
    // Waktu asli saat pengguna tap absen (dipakai untuk client_captured_at).
    final capturedAt = DateTime.now().toUtc();

    if (action == 'CHECK_IN' && _remoteMode) {
      if (_workMode == 'WFC' && _locationNote.length < 3) {
        setState(() => _error = 'Lokasi WFC wajib diisi (min. 3 karakter).');
        return;
      }
      if (_workPlanTitles.isEmpty) {
        setState(() => _error = 'Rencana kerja minimal 1 tugas untuk WFH/WFC.');
        return;
      }
    }

    setState(() {
      _locating = true;
      _error = null;
    });

    GpsReading reading;
    try {
      reading = await _location.current();
    } on LocationUnavailableException catch (error) {
      if (!mounted) return;
      setState(() {
        _locating = false;
        _error = error.message;
      });
      await _showLocationHelp(error);
      return;
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _locating = false;
        _error = 'Lokasi tidak dapat dibaca. Coba lagi.';
      });
      return;
    }

    if (!mounted) return;
    setState(() {
      _gps = reading;
      _locating = false;
    });

    if (reading.isMocked ||
        reading.accuracyMeters > AppConfig.accuracyThresholdMeters) {
      // Peringatan ditampilkan lewat _buildWarnings; kamera tidak dibuka.
      return;
    }

    final office = _office;
    final distance = _distance;
    final inside =
        _wfhToday ||
        (office != null && distance != null && distance <= office.radiusMeters);
    final photo = await _takePhoto(
      context,
      office: office,
      inside: inside,
      distance: distance,
    );
    if (photo == null || !mounted) return;
    await _send(action, reading, photo, capturedAt);
  }

  Future<void> _send(
    String action,
    GpsReading gps,
    Uint8List photo,
    DateTime capturedAt,
  ) async {
    setState(() {
      _submitting = true;
      _error = null;
    });
    final idempotencyKey = createIdempotencyKey();
    final deviceInfo = '${Theme.of(context).platform.name}-mobile';
    try {
      final api = widget.auth.api;
      final workMode = _outOfTown ? 'OUT_OF_TOWN' : _workMode;
      final reason = _outOfTown ? _outOfTownReason.trim() : null;
      final remote = workMode == 'WFH' || workMode == 'WFC';
      final hasRemoteRequestToday = _wfhRequests.any(
        (request) =>
            request.status != 'REJECTED' &&
            _isSameDay(request.date, capturedAt),
      );
      if (action == 'CHECK_IN' && remote && !hasRemoteRequestToday) {
        final requestKey = createIdempotencyKey();
        try {
          final request = await api.submitWfh(
            date: capturedAt.toLocal(),
            reason: _wfhReason.trim(),
            workMode: workMode,
            locationNote: _locationNote,
            workPlanItems: _workPlanTitles,
            planBytes: _planAttachmentBytes,
            planFilename: _planAttachmentName,
            idempotencyKey: requestKey,
          );
          if (mounted) {
            setState(() => _wfhRequests = [..._wfhRequests, request]);
          }
        } on ApiException catch (error) {
          if (error.code == 'SAVED_OFFLINE') {
            if (mounted) {
              setState(() {
                _wfhRequests = [
                  ..._wfhRequests,
                  WfhRequest(
                    id: requestKey,
                    date: capturedAt.toLocal(),
                    reason: _wfhReason.trim(),
                    status: 'PENDING',
                    workMode: workMode,
                    locationNote: _locationNote,
                  ),
                ];
              });
            }
          } else if (error.code != 'WFH_EXISTS') {
            rethrow;
          }
        }
      }
      final AttendanceLog recorded;
      if (action == 'CHECK_IN') {
        recorded = await api.checkIn(
          latitude: gps.latitude,
          longitude: gps.longitude,
          accuracyMeters: gps.accuracyMeters,
          isMockLocation: gps.isMocked,
          photoBytes: photo,
          deviceInfo: deviceInfo,
          workMode: workMode,
          outOfTownReason: reason,
          locationNote: remote ? _locationNote : null,
          workPlanItems: remote ? _workPlanTitles : const [],
          clientCapturedAt: capturedAt,
          idempotencyKey: idempotencyKey,
        );
      } else {
        recorded = await api.checkOut(
          latitude: gps.latitude,
          longitude: gps.longitude,
          accuracyMeters: gps.accuracyMeters,
          isMockLocation: gps.isMocked,
          photoBytes: photo,
          deviceInfo: deviceInfo,
          workMode: workMode,
          outOfTownReason: reason,
          locationNote: remote ? _locationNote : null,
          clientCapturedAt: capturedAt,
          idempotencyKey: idempotencyKey,
        );
      }
      // Perbarui state lokal segera agar tombol langsung kembali ke state
      // sesi berikutnya sebelum refresh riwayat selesai.
      if (mounted) {
        setState(() {
          _history = [
            ..._history.where((row) => row.id != recorded.id),
            recorded,
          ];
          _today = _history.where(_isToday).toList(growable: false);
          if (action == 'CHECK_OUT') {
            _serverOpenSession = null;
            _forceCheckout = false;
          } else {
            _serverOpenSession = recorded;
          }
        });
      }
      unawaited(
        _reminders.cancelToday(
          checkIn: action == 'CHECK_IN',
          checkOut: action == 'CHECK_OUT',
        ),
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            action == 'CHECK_IN' && recorded.isApprovalPending
                ? 'Check-in ${recorded.workMode == 'WFC' ? 'WFC' : 'WFH'} dicatat. Menunggu konfirmasi admin.'
                : action == 'CHECK_IN'
                ? 'Check-in berhasil dicatat.'
                : 'Check-out berhasil dicatat.',
          ),
        ),
      );
      await _load();
    } on ApiException catch (error) {
      if (error.code == 'OPEN_SESSION_CHECKOUT_REQUIRED') {
        if (!mounted) return;
        setState(() {
          _forceCheckout = true;
          _error = messageForApiError(error);
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: const Text(
              'Sesi kemarin belum check-out. Tekan Presensi Keluar untuk menutup sesi tersebut.',
            ),
            action: SnackBarAction(
              label: 'Revisi',
              onPressed: _openCorrection,
            ),
          ),
        );
        return;
      }
      // Gangguan server sementara (5xx/408) atau kedua endpoint gagal tetap
      // disimpan ke antrean offline; penolakan validasi tetap ditampilkan.
      if (error.statusCode >= 500 || error.statusCode == 408) {
        await _saveOffline(
          action,
          gps,
          photo,
          deviceInfo,
          capturedAt,
          idempotencyKey,
        );
      } else if (!mounted) {
        return;
      } else {
        setState(() => _error = messageForApiError(error));
      }
    } catch (_) {
      await _saveOffline(
        action,
        gps,
        photo,
        deviceInfo,
        capturedAt,
        idempotencyKey,
      );
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  Future<void> _toggleWorkPlanItem(WorkPlanItem item, bool value) async {
    if (_busyWorkPlanItemId != null) return;
    setState(() => _busyWorkPlanItemId = item.id);
    try {
      final plan = await widget.auth.api.updateWorkPlanItem(
        itemId: item.id,
        isCompleted: value,
      );
      if (!mounted) return;
      setState(() => _workPlan = plan);
    } on ApiException catch (error) {
      if (!mounted) return;
      if (error.code == 'SAVED_OFFLINE') {
        await _refreshOffline();
        if (!mounted) return;
      }
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(messageForApiError(error))));
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Status tugas tidak dapat diperbarui.')),
      );
    } finally {
      if (mounted) setState(() => _busyWorkPlanItemId = null);
    }
  }

  Future<void> _refreshOffline() async {
    List<OfflineAttendanceEntry>? all;
    List<OfflineSubmissionEntry>? submissions;
    List<OfflineClientVisitEntry>? visits;
    final errors = <String>[];
    try {
      all = await _offlineQueue.all();
    } on OfflineQueueDataException catch (error) {
      errors.add(error.message);
    }
    try {
      submissions = await widget.auth.api.submissionQueue.all();
    } on OfflineQueueDataException catch (error) {
      errors.add(error.message);
    }
    try {
      visits = await widget.auth.visitQueue.all();
    } on OfflineQueueDataException catch (error) {
      errors.add(error.message);
    }
    if (!mounted) return;
    final loadedAttendance = all;
    final loadedSubmissions = submissions;
    final loadedVisits = visits;
    setState(() {
      _offlineQueueError = errors.isEmpty ? null : 'Sebagian antrean offline tidak bisa dibaca. Data lama tetap dipertahankan.';
      if (loadedAttendance != null) {
        final pending = loadedAttendance
            .where((entry) => !entry.isFailed)
            .toList();
        final failed = loadedAttendance
            .where((entry) => entry.isFailed)
            .toList();
        _pendingOffline = pending.length;
        _pendingEntries = pending;
        _failedOffline = failed.length;
      }
      if (loadedSubmissions != null) {
        _pendingSubmissions = loadedSubmissions
            .where((entry) => !entry.isFailed)
            .length;
        _failedSubmissions = loadedSubmissions
            .where((entry) => entry.isFailed)
            .length;
      }
      if (loadedVisits != null) {
        _pendingVisits = loadedVisits.where((entry) => !entry.isFailed).length;
        _failedVisits = loadedVisits.where((entry) => entry.isFailed).length;
      }
    });
  }

  Future<void> _saveOffline(
    String action,
    GpsReading gps,
    Uint8List photo,
    String deviceInfo,
    DateTime capturedAt,
    String idempotencyKey,
  ) async {
    try {
      final existing = await _offlineQueue.all();
      final duplicate = await _offlineQueue.hasDuplicateSession(
        type: action,
        capturedAt: capturedAt,
        entries: existing,
      );
      if (duplicate) {
        if (!mounted) return;
        setState(() => _error = null);
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Absensi yang sama untuk hari ini sudah ada di antrean offline.',
            ),
          ),
        );
        return;
      }
      final key = idempotencyKey;
      final directory =
          await (widget.offlineDirectory ?? offlineAttendancePhotoDirectory)();
      await directory.create(recursive: true);
      final path = '${directory.path}/$key.jpg';
      await File(path).writeAsBytes(photo, flush: true);
      final identity = await widget.auth.api.resolveDeviceIdentity();
      await _offlineQueue.add(
        OfflineAttendanceEntry(
          type: action,
          latitude: gps.latitude,
          longitude: gps.longitude,
          accuracyMeters: gps.accuracyMeters,
          isMockLocation: gps.isMocked,
          clientCapturedAt: capturedAt.toUtc(),
          photoPath: path,
          idempotencyKey: key,
          workMode: _outOfTown ? 'OUT_OF_TOWN' : _workMode,
          outOfTownReason: _outOfTown ? _outOfTownReason.trim() : null,
          locationNote: _remoteMode ? _locationNote : null,
          workPlanItems: _remoteMode && action == 'CHECK_IN'
              ? _workPlanTitles
              : const [],
          deviceId: identity.deviceId,
          deviceName: identity.deviceName,
          devicePlatform: identity.platform,
          deviceModel: identity.deviceModel,
          deviceManufacturer: identity.deviceManufacturer,
        ),
      );
      await _refreshOffline();
      if (!mounted) return;
      setState(() => _error = null);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Tidak ada koneksi. Absensi disimpan di perangkat dan akan disinkronkan.',
          ),
        ),
      );
    } on OfflineQueueDataException catch (_) {
      if (!mounted) return;
      setState(() {
        _offlineQueueError = 'Antrean absensi tidak dapat dibaca. Data lama tetap dipertahankan.';
        _error = 'Absensi baru belum tersimpan di perangkat.';
      });
    } catch (_) {
      if (!mounted) return;
      setState(
        () =>
            _error = 'Absensi gagal dikirim dan tidak dapat disimpan offline.',
      );
    }
  }

  Future<void> _syncOffline({
    bool retryFailed = false,
    bool showMessage = true,
  }) async {
    if (_syncingOffline) return;
    if (_pendingOffline == 0 &&
        _pendingSubmissions == 0 &&
        _pendingVisits == 0 &&
        !(retryFailed &&
            (_failedOffline > 0 ||
                _failedSubmissions > 0 ||
                _failedVisits > 0))) {
      return;
    }
    setState(() => _syncingOffline = true);
    try {
      var synced = 0;
      if (_pendingOffline > 0 || (retryFailed && _failedOffline > 0)) {
        synced += await _offlineQueue.sync(
          (entry) => widget.auth.api.syncOfflineAttendance(entry),
          retryFailed: retryFailed,
          isPermanentFailure: isPermanentSyncError,
        );
      }
      synced += await widget.auth.syncOfflineSubmissions(
        retryFailed: retryFailed,
      );
      synced += await widget.auth.syncOfflineClientVisits(
        retryFailed: retryFailed,
      );
      await _refreshOffline();
      if (!mounted) return;
      if (synced > 0) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('$synced item offline berhasil disinkronkan.'),
          ),
        );
        await _load();
      } else if (showMessage) {
        final failed = _failedOffline + _failedSubmissions + _failedVisits;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              failed > 0
                  ? 'Ada $failed item gagal disinkronkan. Periksa data lalu coba lagi.'
                  : 'Sinkronisasi gagal. Periksa koneksi Anda.',
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _syncingOffline = false);
    }
  }

  Future<void> _openWorkspacePicker() async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => WorkspacePickerScreen(
          auth: widget.auth,
          allowLogout: false,
          onSelected: () => Navigator.of(context).pop(),
        ),
      ),
    );
    if (!mounted) return;
    await _loadCompanyLogo();
    await _load();
  }

  void _openProfile() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ProfileScreen(
          auth: widget.auth,
          updateService: widget.updateService,
          standalone: true,
        ),
      ),
    );
  }

  Future<void> _openPage(Widget page) async {
    await Navigator.of(context)
        .push(MaterialPageRoute<void>(builder: (_) => page));
    if (!mounted) return;
    await _refreshOffline();
    await _load(silent: true);
  }

  Future<void> _openCorrection() async {
    final saved = await Navigator.of(context).push<bool>(
      MaterialPageRoute<bool>(
        builder: (_) => CorrectionFormScreen(
          auth: widget.auth,
          timezone: _schedule?.timezone ?? _office?.timezone ?? 'Asia/Jakarta',
        ),
      ),
    );
    if (saved == true && mounted) {
      await _refreshOffline();
      await _load();
    }
  }

  List<WarningLetter> get _activeWarnings =>
      _warnings.where((row) => row.isActive).toList(growable: false);

  Future<void> _openBroadcasts() async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => BroadcastsScreen(auth: widget.auth),
      ),
    );
    if (mounted) await _load();
  }

  Future<void> _openWarnings() async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => WarningLettersScreen(auth: widget.auth),
      ),
    );
    if (mounted) await _load();
  }

  Future<bool> _openModeSheet() async {
    var selectedMode = _workMode == 'WFH' || _workMode == 'WFC'
        ? _workMode
        : 'OFFICE';
    final remoteReason = TextEditingController(text: _wfhReason);
    final planDraft = WorkPlanDraft(
      location: _locationNote,
      items: _workPlanTitles,
    );
    planDraft.attachmentBytes = _planAttachmentBytes;
    planDraft.attachmentName = _planAttachmentName;
    String? validation;
    final saved = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (sheetContext) => StatefulBuilder(
        builder: (context, setSheetState) {
          final remote = selectedMode == 'WFH' || selectedMode == 'WFC';
          return SafeArea(
            top: false,
            child: Padding(
              padding: EdgeInsets.fromLTRB(
                18,
                12,
                18,
                MediaQuery.viewInsetsOf(sheetContext).bottom + 18,
              ),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Center(
                      child: Container(
                        width: 36,
                        height: 4,
                        margin: const EdgeInsets.only(bottom: 14),
                        decoration: BoxDecoration(
                          color: AppColors.line,
                          borderRadius: BorderRadius.circular(999),
                        ),
                      ),
                    ),
                    const Text(
                      'Mode presensi',
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w800,
                        color: AppColors.ink,
                      ),
                    ),
                    const SizedBox(height: 3),
                    const Text(
                      'WFO di dalam radius kantor langsung disahkan. WFH/WFC '
                      'tetap menunggu konfirmasi admin dan wajib menyertakan rencana kerja.',
                      style: TextStyle(
                        fontSize: 11.5,
                        height: 1.4,
                        color: AppColors.muted,
                      ),
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        _modeButton(
                          key: const Key('home-mode-office'),
                          label: 'WFO',
                          icon: Icons.business_outlined,
                          selected: selectedMode == 'OFFICE',
                          onTap: () =>
                              setSheetState(() => selectedMode = 'OFFICE'),
                        ),
                        const SizedBox(width: 8),
                        _modeButton(
                          key: const Key('home-mode-wfh'),
                          label: 'WFH',
                          icon: Icons.home_work_outlined,
                          selected: selectedMode == 'WFH',
                          onTap: () =>
                              setSheetState(() => selectedMode = 'WFH'),
                        ),
                        const SizedBox(width: 8),
                        _modeButton(
                          key: const Key('home-mode-wfc'),
                          label: 'WFC',
                          icon: Icons.local_cafe_outlined,
                          selected: selectedMode == 'WFC',
                          onTap: () =>
                              setSheetState(() => selectedMode = 'WFC'),
                        ),
                      ],
                    ),
                    if (remote)
                      WorkPlanEditor(
                        draft: planDraft,
                        workMode: selectedMode,
                        api: widget.auth.api,
                        onChanged: () => setSheetState(() {}),
                      ),
                    if (remote) ...[
                      const SizedBox(height: 10),
                      TextField(
                        key: const Key('home-remote-reason'),
                        controller: remoteReason,
                        minLines: 2,
                        maxLines: 3,
                        maxLength: 1000,
                        decoration: const InputDecoration(
                          labelText: 'Alasan pengajuan WFH/WFC',
                          hintText: 'Jelaskan alasan bekerja dari lokasi ini (min. 10 karakter)',
                          counterText: '',
                          isDense: true,
                        ),
                      ),
                    ],
                    if (validation != null) ...[
                      const SizedBox(height: 6),
                      Text(
                        validation!,
                        key: const Key('home-mode-error'),
                        style: const TextStyle(
                          fontSize: 11,
                          color: AppColors.danger,
                        ),
                      ),
                    ],
                    const SizedBox(height: 14),
                    SizedBox(
                      height: 46,
                      child: FilledButton(
                        key: const Key('home-mode-save'),
                        onPressed: () {
                          final remoteSelected =
                              selectedMode == 'WFH' || selectedMode == 'WFC';
                          if (selectedMode == 'WFC' &&
                              planDraft.locationController.text.trim().length <
                                  3) {
                            setSheetState(
                              () => validation =
                                  'Lokasi WFC wajib diisi (min. 3 karakter).',
                            );
                            return;
                          }
                          if (remoteSelected && planDraft.titles.isEmpty) {
                            setSheetState(
                              () => validation = 'Rencana kerja minimal 1 tugas untuk WFH/WFC.',
                            );
                            return;
                          }
                          final hasRequestToday = _wfhRequests.any(
                            (request) =>
                                request.status != 'REJECTED' &&
                                _isSameDay(request.date, DateTime.now()),
                          );
                          if (remoteSelected &&
                              !hasRequestToday &&
                              remoteReason.text.trim().length < 10) {
                            setSheetState(
                              () => validation =
                                  'Alasan pengajuan minimal 10 karakter.',
                            );
                            return;
                          }
                          Navigator.of(sheetContext).pop(true);
                        },
                        child: const Text('Lanjut ke presensi'),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
    if (saved == true && mounted) {
      setState(() {
        _outOfTown = false;
        _workMode = selectedMode == 'WFH' || selectedMode == 'WFC'
            ? selectedMode
            : 'OFFICE';
        _outOfTownReason = '';
        _wfhReason = selectedMode == 'WFH' || selectedMode == 'WFC'
            ? remoteReason.text.trim()
            : '';
        _locationNote = planDraft.locationController.text.trim();
        _workPlanTitles = planDraft.titles;
        _planAttachmentBytes = planDraft.attachmentBytes;
        _planAttachmentName = planDraft.attachmentName;
      });
    }
    remoteReason.dispose();
    planDraft.dispose();
    return saved == true;
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.auth,
      builder: (context, _) {
        final warnings = _buildWarnings();
        return Scaffold(
          backgroundColor: Colors.transparent,
          body: Stack(
            children: [
              SafeArea(
                bottom: false,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _buildTopBar(),
                    Expanded(
                      child: _loading
                          ? const Center(child: CircularProgressIndicator())
                          : RefreshIndicator(
                              color: AppColors.primary,
                              onRefresh: () async {
                                await widget.auth.api.connection?.refresh();
                                await _load();
                                await _syncOffline(
                                  retryFailed: true,
                                  showMessage: false,
                                );
                              },
                              child: SingleChildScrollView(
                                physics: const AlwaysScrollableScrollPhysics(),
                                padding: const EdgeInsets.fromLTRB(
                                  14,
                                  8,
                                  14,
                                  18,
                                ),
                                child: Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    if (_deviceBlocked) ...[
                                      _deviceBanner(_device!),
                                      const SizedBox(height: 10),
                                    ],
                                    if (_hasOfflineItems ||
                                        _failedOffline > 0 ||
                                        _failedSubmissions > 0 ||
                                        _failedVisits > 0) ...[
                                      _offlineBanner(),
                                      const SizedBox(height: 10),
                                    ],
                                    if (_offlineQueueError != null) ...[
                                      _offlineQueueErrorBanner(),
                                      const SizedBox(height: 10),
                                    ],
                                    _companyScheduleCard(),
                                    if (_workPlan != null &&
                                        _workPlan!.items.isNotEmpty) ...[
                                      const SizedBox(height: 10),
                                      WorkPlanCard(
                                        plan: _workPlan!,
                                        busyItemId: _busyWorkPlanItemId,
                                        onToggle: _toggleWorkPlanItem,
                                      ),
                                    ],
                                    if (_leaderTeamSize > 0) ...[
                                      const SizedBox(height: 10),
                                      LeaderWorkPlansCard(
                                        teamSize: _leaderTeamSize,
                                        plans: _leaderWorkPlans,
                                      ),
                                    ],
                                    if (_activeWarnings.isNotEmpty) ...[
                                      const SizedBox(height: 10),
                                      _buildWarningBanner(
                                        _activeWarnings.first,
                                      ),
                                    ],
                                    if (warnings.isNotEmpty)
                                      const SizedBox(height: 10),
                                    ...warnings,
                                    const SizedBox(height: 14),
                                    _serviceGrid(),
                                    const SizedBox(height: 12),
                                    _attendanceSummaryBanner(),
                                    const SizedBox(height: 10),
                                    const Text(
                                      'Selfie diambil lewat kamera depan setelah lokasi dicek.',
                                      textAlign: TextAlign.center,
                                      style: TextStyle(
                                        fontSize: 10.5,
                                        color: AppColors.muted,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          bottomNavigationBar: _loading ? null : _buildStickyCta(),
        );
      },
    );
  }

  Widget _buildTopBar() {
    final workspace = widget.auth.activeWorkspace;
    final email = widget.auth.user?.email ?? workspace?.name ?? 'Absensi';
    final quota = _leaveBalance?.remainingDays;
    return Container(
      key: const Key('home-top-bar'),
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 6),
      child: Column(
        children: [
          Row(
            children: [
              _companyLogo(size: 40, onDark: false),
              const SizedBox(width: 10),
              Expanded(
                child: InkWell(
                  key: const Key('home-switch-workspace'),
                  borderRadius: BorderRadius.circular(10),
                  onTap: _openWorkspacePicker,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        email,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w800,
                          letterSpacing: -0.2,
                          color: AppColors.ink,
                        ),
                      ),
                      const SizedBox(height: 1),
                      const Text(
                        'Portal absensi karyawan',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 10, color: AppColors.muted),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 8),
              InkWell(
                key: const Key('home-profile'),
                borderRadius: BorderRadius.circular(999),
                onTap: _openProfile,
                child: Container(
                  width: 40,
                  height: 40,
                  clipBehavior: Clip.antiAlias,
                  decoration: BoxDecoration(
                    color: AppColors.greenSoft,
                    shape: BoxShape.circle,
                    border: Border.all(color: AppColors.greenLine),
                  ),
                  alignment: Alignment.center,
                  child: _avatarBytes == null
                      ? Text(
                          _initials,
                          style: const TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w800,
                            color: AppColors.primaryDark,
                          ),
                        )
                      : Image.memory(_avatarBytes!, fit: BoxFit.cover),
                ),
              ),
            ],
          ),
          const SizedBox(height: 9),
          Row(
            children: [
              Expanded(
                child: InkWell(
                  key: const Key('home-profile-name'),
                  borderRadius: BorderRadius.circular(8),
                  onTap: _openProfile,
                  child: Row(
                    children: [
                      Flexible(
                        child: Text(
                          _name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.w800,
                            letterSpacing: -0.3,
                            color: AppColors.ink,
                          ),
                        ),
                      ),
                      const SizedBox(width: 2),
                      const Icon(
                        Icons.chevron_right_rounded,
                        size: 18,
                        color: AppColors.muted,
                      ),
                    ],
                  ),
                ),
              ),
              _topBadge(
                key: const Key('home-leave-quota'),
                icon: Icons.beach_access_outlined,
                text: 'Kuota Cuti ${quota ?? '—'}',
              ),
              const SizedBox(width: 6),
              _topBadge(
                key: const Key('home-timezone'),
                icon: Icons.public,
                text: _zoneLabel(
                  _schedule?.timezone ?? _office?.timezone ?? 'Asia/Jakarta',
                ),
              ),
            ],
          ),
          if (widget.auth.api.connection != null) ...[
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerLeft,
              child: _connectionBadge(widget.auth.api.connection!),
            ),
          ],
          if (widget.auth.isOfflineSession) ...[
            const SizedBox(height: 6),
            Align(
              alignment: Alignment.centerLeft,
              child: Container(
                key: const Key('offline-session-badge'),
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                decoration: BoxDecoration(
                  color: AppColors.yellowSoft,
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(color: AppColors.yellowLine),
                ),
                child: const Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.cloud_off, size: 11, color: AppColors.yellowInk),
                    SizedBox(width: 4),
                    Text(
                      'Sesi offline · sinkron otomatis saat terhubung',
                      style: TextStyle(
                        fontSize: 9.5,
                        fontWeight: FontWeight.w700,
                        color: AppColors.yellowInk,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _connectionBadge(ConnectionManager connection) {
    final offline = connection.isOffline;
    final local = connection.route == ConnectionRoute.local;
    final foreground = offline
        ? AppColors.danger
        : local
        ? AppColors.primary
        : AppColors.yellowInk;
    final background = offline
        ? AppColors.dangerSoft
        : local
        ? AppColors.greenSoft
        : AppColors.yellowSoft;
    final border = offline
        ? AppColors.danger.withValues(alpha: 0.24)
        : local
        ? AppColors.greenLine
        : AppColors.yellowLine;
    return Tooltip(
      message: connection.isOffline
          ? 'Tidak ada koneksi ke server'
          : 'API ${connection.route == ConnectionRoute.local ? 'Lokal' : 'Publik'} aktif. Ketuk untuk memeriksa ulang.',
      child: InkWell(
        key: const Key('home-connection-route'),
        borderRadius: BorderRadius.circular(999),
        onTap: () => unawaited(connection.refresh()),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
          decoration: BoxDecoration(
            color: background,
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: border),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 7,
                height: 7,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: offline
                      ? AppColors.danger
                      : local
                      ? AppColors.green
                      : AppColors.gold,
                ),
              ),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  connection.endpointDisplay,
                  key: const Key('home-connection-endpoint'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w700,
                    color: foreground,
                    fontFeatures: tabularFigures,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _companyLogo({required double size, required bool onDark}) {
    final bytes = _companyLogoBytes;
    if (bytes == null) {
      return Container(
        key: const Key('home-company-logo'),
        width: size,
        height: size,
        decoration: BoxDecoration(
          color: onDark ? Colors.white.withValues(alpha: 0.16) : AppColors.teal,
          borderRadius: BorderRadius.circular(10),
        ),
        alignment: Alignment.center,
        child: Icon(
          Icons.business_outlined,
          size: size * 0.5,
          color: Colors.white,
        ),
      );
    }
    return Container(
      key: const Key('home-company-logo'),
      width: size,
      height: size,
      padding: EdgeInsets.all(size * 0.1),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: onDark ? Colors.white : AppColors.line),
      ),
      alignment: Alignment.center,
      child: Image.memory(
        bytes,
        fit: BoxFit.contain,
        errorBuilder: (_, _, _) => Icon(
          Icons.business_outlined,
          size: size * 0.5,
          color: AppColors.teal,
        ),
      ),
    );
  }

  Widget _topBadge({
    required Key key,
    required IconData icon,
    required String text,
  }) {
    return Container(
      key: key,
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: AppColors.line),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 11, color: AppColors.primary),
          const SizedBox(width: 4),
          Text(
            text,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontSize: 9.5,
              fontWeight: FontWeight.w700,
              color: AppColors.ink,
              fontFeatures: tabularFigures,
            ),
          ),
        ],
      ),
    );
  }

  Widget _companyScheduleCard() {
    final schedule = _schedule;
    final zone = schedule?.timezone ?? _office?.timezone ?? 'Asia/Jakarta';
    final now = dateTimeInZone(DateTime.now(), zone);
    final day = schedule?.dayFor(now);
    final holiday = schedule?.holidayOn(now);
    final isWorkday = day?.isWorkday == true && holiday == null;
    final hours = isWorkday
        ? '${day!.startTime} ··· ${day.endTime}'
        : 'Hari Libur';
    final tolerance =
        day?.lateToleranceMinutes ?? schedule?.lateToleranceMinutes ?? 0;
    final checkIn = _firstOf((log) => log.isCheckIn);
    final openSession = _openSession;
    final previousOpenAt = openSession != null &&
            !_isSameDay(openSession.at, DateTime.now())
        ? openSession.at
        : null;
    final previousOpen = previousOpenAt != null;
    final broadcast = _broadcasts.isEmpty ? null : _broadcasts.first;
    final workspace = widget.auth.activeWorkspace;
    final email = widget.auth.user?.email ?? workspace?.name ?? 'Absensi';

    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: AppColors.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          DecoratedBox(
            decoration: const BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [Color(0xFFE9F8F0), Color(0xFFDCF3E8)],
              ),
            ),
            child: Material(
              color: Colors.transparent,
              child: InkWell(
                key: const Key('home-broadcast-banner'),
                onTap: broadcast == null ? null : _openBroadcasts,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 15, 16, 15),
                  child: Row(
                    children: [
                      Container(
                        width: 40,
                        height: 40,
                        decoration: BoxDecoration(
                          color: AppColors.primary,
                          borderRadius: BorderRadius.circular(12),
                        ),
                        alignment: Alignment.center,
                        child: const Icon(
                          Icons.business_outlined,
                          size: 20,
                          color: Colors.white,
                        ),
                      ),
                      const SizedBox(width: 11),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            if (workspace != null)
                              Text(
                                workspace.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 9.5,
                                  fontWeight: FontWeight.w700,
                                  color: AppColors.muted,
                                ),
                              ),
                            Text(
                              email,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w800,
                                color: AppColors.primaryDark,
                              ),
                            ),
                            const SizedBox(height: 1),
                            Text(
                              broadcast?.title ??
                                  'Portal absensi dan jadwal kerja karyawan.',
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 10.5,
                                height: 1.3,
                                color: AppColors.muted,
                              ),
                            ),
                          ],
                        ),
                      ),
                      if (broadcast != null)
                        const Icon(
                          Icons.chevron_right,
                          size: 18,
                          color: AppColors.muted,
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 17, 18, 17),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    const Expanded(
                      child: Text(
                        'Jadwal Anda Hari Ini',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: AppColors.muted,
                        ),
                      ),
                    ),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 9,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        color: isWorkday
                            ? AppColors.greenSoft
                            : AppColors.tableHead,
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(
                          color: isWorkday
                              ? AppColors.greenLine
                              : AppColors.line,
                        ),
                      ),
                      child: Text(
                        isWorkday ? 'Hari Kerja' : 'Hari Libur',
                        style: TextStyle(
                          fontSize: 9.5,
                          fontWeight: FontWeight.w700,
                          color: isWorkday
                              ? AppColors.primaryDark
                              : AppColors.muted,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 7),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Flexible(
                      child: Text(
                        hours,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 29,
                          height: 1.1,
                          fontWeight: FontWeight.w800,
                          letterSpacing: -0.7,
                          color: AppColors.ink,
                          fontFeatures: tabularFigures,
                        ),
                      ),
                    ),
                    if (isWorkday && tolerance > 0) ...[
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          color: AppColors.yellowSoft,
                          borderRadius: BorderRadius.circular(999),
                          border: Border.all(color: AppColors.yellowLine),
                        ),
                        child: Text(
                          '$tolerance menit',
                          style: const TextStyle(
                            fontSize: 9.5,
                            fontWeight: FontWeight.w700,
                            color: AppColors.yellowInk,
                            fontFeatures: tabularFigures,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 5),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Icon(
                      Icons.free_breakfast_outlined,
                      size: 13,
                      color: AppColors.muted,
                    ),
                    const SizedBox(width: 5),
                    Expanded(
                      child: Text(
                        holiday != null
                            ? '${holiday.name} · ${holiday.typeLabel}'
                            : 'Istirahat mengikuti kebijakan kantor.',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 10.5,
                          height: 1.3,
                          color: AppColors.muted,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 13),
                Container(
                  key: const Key('home-checkin-strip'),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 10,
                  ),
                  decoration: BoxDecoration(
                    gradient: const LinearGradient(
                      colors: [AppColors.green, AppColors.primary],
                    ),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        previousOpen
                            ? Icons.logout
                            : checkIn == null
                            ? Icons.login
                            : Icons.check_circle_outline,
                        size: 18,
                        color: Colors.white,
                      ),
                      const SizedBox(width: 9),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Status hari ini',
                              style: TextStyle(
                                fontSize: 9,
                                fontWeight: FontWeight.w600,
                                color: Colors.white.withValues(alpha: 0.78),
                              ),
                            ),
                            const SizedBox(height: 1),
                            Text(
                              checkIn == null
                                  ? previousOpen
                                        ? 'Sesi kemarin belum check-out, '
                                              '${_shortDate(dateTimeInZone(previousOpenAt, zone))} '
                                              '(${_timeText(dateTimeInZone(previousOpenAt, zone))} ${_zoneLabel(zone)})'
                                        : 'Belum Presensi Masuk'
                                  : 'Presensi Masuk, '
                                        '${_shortDate(checkIn.workDate ?? dateTimeInZone(checkIn.eventTime, zone))} '
                                        '(${_timeText(dateTimeInZone(checkIn.eventTime, zone))} ${_zoneLabel(zone)})',
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 12,
                                height: 1.25,
                                fontWeight: FontWeight.w700,
                                color: Colors.white,
                                fontFeatures: tabularFigures,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _serviceGrid() {
    final services = _services();
    final visible = _showMoreServices ? services : services.take(4).toList();
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 14, 12, 12),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: AppColors.line),
      ),
      child: Column(
        children: [
          GridView.builder(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            padding: EdgeInsets.zero,
            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 4,
              mainAxisExtent: 116,
              crossAxisSpacing: 8,
              mainAxisSpacing: 8,
            ),
            itemCount: visible.length,
            itemBuilder: (context, index) => _serviceTile(visible[index]),
          ),
          const SizedBox(height: 4),
          InkWell(
            key: const Key('home-services-toggle'),
            borderRadius: BorderRadius.circular(12),
            onTap: () => setState(() => _showMoreServices = !_showMoreServices),
            child: Container(
              height: 44,
              decoration: BoxDecoration(
                color: AppColors.canvas,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: AppColors.line),
              ),
              alignment: Alignment.center,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    _showMoreServices ? Icons.expand_less : Icons.expand_more,
                    size: 17,
                    color: AppColors.primaryDark,
                  ),
                  const SizedBox(width: 4),
                  Text(
                    _showMoreServices ? 'Tutup' : 'Lainnya',
                    style: const TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w700,
                      color: AppColors.primaryDark,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _serviceTile(_ServiceItem item) {
    return InkWell(
      key: Key(item.key),
      borderRadius: BorderRadius.circular(14),
      onTap: item.onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 9, horizontal: 3),
        decoration: BoxDecoration(
          color: AppColors.surface,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: AppColors.line),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              width: 54,
              height: 54,
              decoration: BoxDecoration(
                color: item.tint,
                borderRadius: BorderRadius.circular(16),
              ),
              child: Icon(item.icon, size: 25, color: item.foreground),
            ),
            const SizedBox(height: 7),
            Text(
              item.label,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontSize: 11,
                height: 1.15,
                fontWeight: FontWeight.w600,
                color: AppColors.ink,
              ),
            ),
          ],
        ),
      ),
    );
  }

  List<_ServiceItem> _services() {
    return [
      _ServiceItem(
        key: 'service-lembur',
        label: 'Lembur',
        icon: Icons.more_time_outlined,
        tint: AppColors.peachSoft,
        foreground: AppColors.peachInk,
        onTap: () => _openPage(EmployeeRequestsScreen(auth: widget.auth)),
      ),
      _ServiceItem(
        key: 'service-cuti',
        label: 'Cuti',
        icon: Icons.beach_access_outlined,
        tint: AppColors.tealSoft,
        foreground: AppColors.tealInk,
        onTap: () => _openPage(LeaveFormScreen(auth: widget.auth)),
      ),
      _ServiceItem(
        key: 'service-izin',
        label: 'Izin',
        icon: Icons.badge_outlined,
        tint: AppColors.yellowSoft,
        foreground: AppColors.yellowInk,
        onTap: () => _openPage(WorkPermitFormScreen(auth: widget.auth)),
      ),
      _ServiceItem(
        key: 'service-proyeksi',
        label: 'Proyeksi',
        icon: Icons.track_changes_outlined,
        tint: AppColors.indigoSoft,
        foreground: AppColors.indigoInk,
        onTap: () => _openPage(WorkProjectionsScreen(auth: widget.auth)),
      ),
      _ServiceItem(
        key: 'service-kunjungan',
        label: 'Kunjungan Klien',
        icon: Icons.location_on_outlined,
        tint: AppColors.greenSoft,
        foreground: AppColors.primaryDark,
        onTap: () => _openPage(ClientVisitsScreen(auth: widget.auth)),
      ),
      _ServiceItem(
        key: 'service-kalender',
        label: 'Kalender Libur',
        icon: Icons.event_busy_outlined,
        tint: AppColors.tealSoft,
        foreground: AppColors.tealInk,
        onTap: () => _openPage(ScheduleScreen(auth: widget.auth)),
      ),
      _ServiceItem(
        key: 'service-slip',
        label: 'Slip Gaji',
        icon: Icons.receipt_long_outlined,
        tint: AppColors.peachSoft,
        foreground: AppColors.peachInk,
        onTap: () => _openPage(PayslipsScreen(auth: widget.auth)),
      ),
      _ServiceItem(
        key: 'service-surat-peringatan',
        label: 'Surat Peringatan',
        icon: Icons.gpp_maybe_outlined,
        tint: AppColors.dangerSoft,
        foreground: AppColors.danger,
        onTap: () => _openPage(WarningLettersScreen(auth: widget.auth)),
      ),
      _ServiceItem(
        key: 'service-revisi',
        label: 'Revisi Presensi',
        icon: Icons.edit_calendar_outlined,
        tint: AppColors.yellowSoft,
        foreground: AppColors.yellowInk,
        onTap: _openCorrection,
      ),
      _ServiceItem(
        key: 'service-broadcast',
        label: 'Broadcast',
        icon: Icons.campaign_outlined,
        tint: AppColors.indigoSoft,
        foreground: AppColors.indigoInk,
        onTap: () => _openPage(BroadcastsScreen(auth: widget.auth)),
      ),
      _ServiceItem(
        key: 'service-profil',
        label: 'Profil Saya',
        icon: Icons.person_outline_rounded,
        tint: AppColors.greenSoft,
        foreground: AppColors.primaryDark,
        onTap: _openProfile,
      ),
    ];
  }

  Widget _attendanceSummaryBanner() {
    return Material(
      key: const Key('home-attendance-summary'),
      color: AppColors.surface,
      borderRadius: BorderRadius.circular(18),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap:
            widget.onOpenActivity ??
            () => _openPage(HistoryScreen(auth: widget.auth)),
        child: Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: AppColors.line),
          ),
          child: Row(
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: AppColors.greenSoft,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: const Icon(
                  Icons.insert_chart_outlined,
                  size: 20,
                  color: AppColors.primary,
                ),
              ),
              const SizedBox(width: 11),
              const Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Ringkasan Kehadiran',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w800,
                        color: AppColors.ink,
                      ),
                    ),
                    SizedBox(height: 2),
                    Text(
                      'Periksa kinerja rekap Anda bulan ini',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 10.5,
                        height: 1.3,
                        color: AppColors.muted,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Container(
                width: 32,
                height: 32,
                decoration: const BoxDecoration(
                  color: AppColors.primary,
                  shape: BoxShape.circle,
                ),
                child: const Icon(
                  Icons.arrow_outward,
                  size: 16,
                  color: Colors.white,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildStickyCta() {
    final action = _nextAction;
    final openSession = _openSession;
    final zone = _schedule?.timezone ?? _office?.timezone ?? 'Asia/Jakarta';
    final previousSessionAt =
        action == 'CHECK_OUT' &&
            openSession != null &&
            !_isSameDay(openSession.at, DateTime.now())
        ? openSession.at
        : null;
    final busy = _locating || _submitting;
    final blocked = _deviceBlocked;
    final label = blocked
        ? 'Menunggu persetujuan perangkat'
        : _locating
        ? 'Mengambil lokasi…'
        : _submitting
        ? 'Mengirim presensi…'
        : action == 'CHECK_IN'
        ? 'Presensi Masuk'
        : 'Presensi Keluar';
    return Container(
      decoration: const BoxDecoration(
        color: AppColors.surface,
        border: Border(top: BorderSide(color: AppColors.line)),
      ),
      padding: const EdgeInsets.fromLTRB(14, 8, 14, 10),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (previousSessionAt != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Row(
                children: [
                  const Icon(
                    Icons.info_outline,
                    size: 13,
                    color: AppColors.yellowInk,
                  ),
                  const SizedBox(width: 5),
                  Expanded(
                    child: InkWell(
                      onTap: busy ? null : _startAttendance,
                      child: Text(
                        'Sesi kemarin belum check-out '
                        '(${_shortDate(dateTimeInZone(previousSessionAt, zone))} · '
                        '${_timeText(dateTimeInZone(previousSessionAt, zone))}). '
                        'Tekan Presensi Keluar untuk menutup sesi tersebut.',
                        key: const Key('attendance-prev-session'),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 9.5,
                          height: 1.25,
                          fontWeight: FontWeight.w700,
                          color: AppColors.yellowInk,
                        ),
                      ),
                    ),
                  ),
                  TextButton(
                    key: const Key('attendance-prev-session-correction'),
                    onPressed: busy ? null : _openCorrection,
                    style: TextButton.styleFrom(
                      minimumSize: const Size(0, 26),
                      padding: const EdgeInsets.symmetric(horizontal: 6),
                      foregroundColor: AppColors.yellowInk,
                      textStyle: const TextStyle(
                        fontSize: 9.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    child: const Text('Revisi'),
                  ),
                ],
              ),
            ),
          Row(
            children: [
              Expanded(
                child: InkWell(
                  key: const Key('home-mode-select'),
                  borderRadius: BorderRadius.circular(10),
                  onTap: busy || action == 'CHECK_OUT' ? null : _openModeSheet,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 3),
                    child: Row(
                      children: [
                        Icon(
                          _outOfTown
                              ? Icons.flight_takeoff
                              : _workMode == 'WFH'
                              ? Icons.home_work_outlined
                              : _workMode == 'WFC'
                              ? Icons.local_cafe_outlined
                              : Icons.business_outlined,
                          size: 16,
                          color: AppColors.primary,
                        ),
                        const SizedBox(width: 6),
                        Flexible(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text(
                                'Mode presensi:',
                                style: TextStyle(
                                  fontSize: 8.5,
                                  color: AppColors.muted,
                                ),
                              ),
                              Text(
                                _modeLabel,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w800,
                                  color: AppColors.ink,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              _locationPill(),
            ],
          ),
          const SizedBox(height: 7),
          Container(
            height: 60,
            decoration: BoxDecoration(
              gradient: LinearGradient(
                colors: action == 'CHECK_OUT'
                    ? const [Color(0xFFEF6847), Color(0xFFD91F55)]
                    : const [AppColors.green, AppColors.primary],
              ),
              borderRadius: BorderRadius.circular(999),
            ),
            child: FilledButton.icon(
              key: const Key('attendance-submit'),
              style: FilledButton.styleFrom(
                backgroundColor: Colors.transparent,
                foregroundColor: Colors.white,
                disabledBackgroundColor: Colors.transparent,
                disabledForegroundColor: Colors.white70,
                shadowColor: Colors.transparent,
                surfaceTintColor: Colors.transparent,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(999),
                ),
                textStyle: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 0.1,
                ),
              ),
              onPressed: busy || blocked ? null : _startAttendance,
              icon: busy
                  ? const SizedBox.square(
                      dimension: 16,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Colors.white,
                      ),
                    )
                  : Icon(
                      action == 'CHECK_OUT' ? Icons.logout : Icons.login,
                      size: 19,
                    ),
              label: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
            ),
          ),
        ],
      ),
    );
  }

  Widget _locationPill() {
    final positive = _locationPositive;
    final neutral = _gps == null && !_wfhToday;
    final foreground = neutral
        ? AppColors.muted
        : positive
        ? AppColors.primaryDark
        : AppColors.yellowInk;
    final distance = _distance;
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 166),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
        decoration: BoxDecoration(
          color: neutral
              ? AppColors.surface
              : positive
              ? AppColors.greenSoft
              : AppColors.yellowSoft,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
            color: neutral
                ? AppColors.line
                : positive
                ? AppColors.greenLine
                : AppColors.yellowLine,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 6,
              height: 6,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: neutral
                    ? AppColors.muted
                    : positive
                    ? AppColors.green
                    : AppColors.amber,
              ),
            ),
            const SizedBox(width: 5),
            Flexible(
              child: Text(
                [
                  _locationLabel,
                  if (distance != null) '${distance.toStringAsFixed(0)} m',
                ].join(' · '),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 9.5,
                  fontWeight: FontWeight.w700,
                  color: foreground,
                  fontFeatures: tabularFigures,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _offlineBanner() {
    final hasFailed =
        _failedOffline > 0 || _failedSubmissions > 0 || _failedVisits > 0;
    final foreground = hasFailed ? AppColors.danger : AppColors.yellowInk;
    final background = hasFailed ? AppColors.dangerSoft : AppColors.yellowSoft;
    final border = hasFailed
        ? AppColors.danger.withValues(alpha: 0.28)
        : AppColors.yellowLine;
    final pending = <String>[
      if (_pendingOffline > 0) '$_pendingOffline absensi',
      if (_pendingSubmissions > 0) '$_pendingSubmissions pengajuan',
      if (_pendingVisits > 0) '$_pendingVisits kunjungan',
    ];
    final failed = _failedOffline + _failedSubmissions + _failedVisits;
    final label = [
      if (pending.isNotEmpty) '${pending.join(' · ')} menunggu sinkronisasi',
      if (failed > 0) '$failed gagal',
    ].join(' · ');
    return Container(
      key: const Key('offline-queue-banner'),
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: border),
      ),
      child: Row(
        children: [
          Icon(
            hasFailed ? Icons.error_outline : Icons.cloud_off,
            size: 16,
            color: foreground,
          ),
          const SizedBox(width: 7),
          Expanded(
            child: Text(
              label,
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
                color: foreground,
                fontFeatures: tabularFigures,
              ),
            ),
          ),
          TextButton(
            key: const Key('sync-offline-now'),
            onPressed: _syncingOffline
                ? null
                : () => _syncOffline(retryFailed: true),
            style: TextButton.styleFrom(
              minimumSize: const Size(0, 30),
              padding: const EdgeInsets.symmetric(horizontal: 6),
              foregroundColor: foreground,
              textStyle: const TextStyle(
                fontSize: 10.5,
                fontWeight: FontWeight.w700,
              ),
            ),
            child: Text(
              _syncingOffline ? 'Menyinkronkan…' : 'Sinkronkan Sekarang',
            ),
          ),
        ],
      ),
    );
  }

  Widget _offlineQueueErrorBanner() => Container(
    key: const Key('offline-queue-error'),
    padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 10),
    decoration: BoxDecoration(
      color: AppColors.dangerSoft,
      borderRadius: BorderRadius.circular(10),
      border: Border.all(color: AppColors.danger.withValues(alpha: 0.28)),
    ),
    child: Row(
      children: [
        const Icon(Icons.error_outline, size: 17, color: AppColors.danger),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            _offlineQueueError!,
            style: const TextStyle(
              fontSize: 11.5,
              color: AppColors.danger,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ],
    ),
  );

  Widget _buildWarningBanner(WarningLetter item) {
    return Material(
      key: const Key('home-warning-banner'),
      color: AppColors.dangerSoft,
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: _openWarnings,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: AppColors.danger.withValues(alpha: 0.28)),
          ),
          child: Row(
            children: [
              const Icon(
                Icons.gpp_maybe_outlined,
                size: 16,
                color: AppColors.danger,
              ),
              const SizedBox(width: 7),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${item.level} aktif · ${item.letterNumber}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w800,
                        color: AppColors.danger,
                        fontFeatures: tabularFigures,
                      ),
                    ),
                    const SizedBox(height: 1),
                    Text(
                      item.isAcknowledged
                          ? 'Surat peringatan sudah dikonfirmasi dibaca.'
                          : 'Buka profil untuk membaca dan mengonfirmasi surat.',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 10,
                        height: 1.3,
                        color: AppColors.muted,
                      ),
                    ),
                  ],
                ),
              ),
              const Icon(Icons.chevron_right, size: 17, color: AppColors.muted),
            ],
          ),
        ),
      ),
    );
  }

  Widget _deviceBanner(MemberDevice device) {
    final revoked = device.isRevoked;
    return Container(
      key: const Key('device-pending-banner'),
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
      decoration: BoxDecoration(
        color: revoked ? AppColors.dangerSoft : AppColors.yellowSoft,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: revoked
              ? AppColors.danger.withValues(alpha: 0.3)
              : AppColors.yellowLine,
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            revoked ? Icons.phonelink_erase : Icons.verified_user_outlined,
            size: 16,
            color: revoked ? AppColors.danger : AppColors.yellowInk,
          ),
          const SizedBox(width: 7),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  revoked
                      ? 'Perangkat sudah direset Admin HR'
                      : 'Perangkat menunggu persetujuan Admin HR',
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                    color: revoked ? AppColors.danger : AppColors.yellowInk,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  '${device.deviceName} · ${device.platform}\n'
                  'ID: ${device.deviceId}\n'
                  'Presensi diblokir sampai perangkat disetujui.',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 10,
                    height: 1.35,
                    color: revoked ? AppColors.danger : AppColors.muted,
                  ),
                ),
                const SizedBox(height: 6),
                OutlinedButton.icon(
                  key: const Key('device-check-again'),
                  onPressed: _refreshingDevice ? null : _refreshDevice,
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(0, 34),
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    textStyle: const TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  icon: _refreshingDevice
                      ? const SizedBox.square(
                          dimension: 13,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.refresh, size: 15),
                  label: Text(
                    _refreshingDevice ? 'Memeriksa…' : 'Cek Status Persetujuan',
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _modeButton({
    required Key key,
    required String label,
    required IconData icon,
    required bool selected,
    required VoidCallback onTap,
  }) {
    return Expanded(
      child: Material(
        color: selected ? AppColors.greenSoft : AppColors.surface,
        borderRadius: BorderRadius.circular(9),
        child: InkWell(
          key: key,
          borderRadius: BorderRadius.circular(9),
          onTap: onTap,
          child: Container(
            padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 8),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(9),
              border: Border.all(
                color: selected ? AppColors.greenLine : AppColors.line,
              ),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(
                  icon,
                  size: 15,
                  color: selected ? AppColors.greenDark : AppColors.muted,
                ),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w700,
                      color: selected ? AppColors.greenDark : AppColors.muted,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  List<Widget> _buildWarnings() {
    final office = _office;
    final gps = _gps;
    final distance = _distance;
    final warnings = <Widget>[];

    if (gps != null && gps.accuracyMeters > AppConfig.accuracyThresholdMeters) {
      warnings.add(
        _warning(
          key: const Key('accuracy-warning'),
          icon: Icons.gps_off,
          text:
              'Akurasi GPS di atas '
              '${AppConfig.accuracyThresholdMeters.toStringAsFixed(0)} m. '
              'Tunggu GPS lebih baik.',
        ),
      );
    }
    if (gps?.isMocked == true) {
      warnings.add(
        _warning(
          key: const Key('mock-warning'),
          icon: Icons.warning_amber,
          text: 'Mock location terdeteksi. Absensi diblokir.',
        ),
      );
    }
    if (!_wfhToday &&
        !_outOfTown &&
        !_remoteMode &&
        distance != null &&
        office != null &&
        distance > office.radiusMeters) {
      warnings.add(
        _warning(
          key: const Key('geofence-warning'),
          icon: Icons.location_off,
          text: 'Anda berada di luar radius kantor.',
        ),
      );
    }
    if (_error != null) {
      warnings.add(
        _warning(
          key: const Key('attendance-error'),
          icon: Icons.error_outline,
          text: _error!,
        ),
      );
    }

    if (warnings.isEmpty) return const [];
    return [
      ...warnings.expand((widget) => [widget, const SizedBox(height: 8)]),
    ];
  }

  Widget _warning({
    required Key key,
    required IconData icon,
    required String text,
  }) {
    return Container(
      key: key,
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
      decoration: BoxDecoration(
        color: AppColors.dangerSoft,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: AppColors.danger.withValues(alpha: 0.22)),
      ),
      child: Row(
        children: [
          Icon(icon, size: 15, color: AppColors.danger),
          const SizedBox(width: 7),
          Expanded(
            child: Text(
              text,
              style: const TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w500,
                color: AppColors.danger,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ServiceItem {
  const _ServiceItem({
    required this.key,
    required this.label,
    required this.icon,
    required this.onTap,
    this.tint = AppColors.tableHead,
    this.foreground = AppColors.ink,
  });

  final String key;
  final String label;
  final IconData icon;
  final VoidCallback onTap;
  final Color tint;
  final Color foreground;
}
