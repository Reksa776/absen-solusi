import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'core/root_navigator.dart';
import 'screens/main_shell_screen.dart';
import 'screens/login_screen.dart';
import 'screens/workspace_picker_screen.dart';
import 'services/app_update_service.dart';
import 'services/auth_service.dart';
import 'services/push_notification_service.dart';
import 'theme/ambient_waves.dart';
import 'theme/app_theme.dart';
import 'widgets/update_dialog.dart';

class AbsensiApp extends StatefulWidget {
  const AbsensiApp({
    super.key,
    required this.auth,
    this.updateService,
    this.notificationService,
    this.checkForUpdates = true,
  });

  final AuthService auth;
  final AppUpdateService? updateService;
  final PushNotificationService? notificationService;
  final bool checkForUpdates;

  @override
  State<AbsensiApp> createState() => _AbsensiAppState();
}

class _AbsensiAppState extends State<AbsensiApp> with WidgetsBindingObserver {
  bool _picked = false;
  late final AppUpdateService _updates =
      widget.updateService ?? AppUpdateService();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.auth.api.connection?.addListener(_onConnectionChanged);
    widget.auth.restore();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.auth.api.connection?.removeListener(_onConnectionChanged);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && widget.auth.isAuthenticated) {
      unawaited(widget.auth.refreshSession());
      unawaited(widget.auth.syncOfflineClientVisits());
      unawaited(widget.auth.syncOfflineSubmissions());
    }
  }

  void _onConnectionChanged() {
    if (!mounted) return;
    final connection = widget.auth.api.connection;
    if (connection == null || connection.isOffline) return;
    if (widget.auth.isAuthenticated && widget.auth.isOfflineSession) {
      unawaited(widget.auth.refreshSession());
    }
    if (widget.auth.isAuthenticated) {
      unawaited(widget.auth.syncOfflineClientVisits());
      unawaited(widget.auth.syncOfflineSubmissions());
    }
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      navigatorKey: rootNavigatorKey,
      title: 'mengGawe',
      debugShowCheckedModeBanner: false,
      theme: buildAppTheme(),
      builder: _withAppBackdrop,
      home: _AppUpdateGate(
        service: _updates,
        notificationService: widget.notificationService,
        enabled: widget.checkForUpdates,
        child: AnimatedBuilder(
          animation: widget.auth,
          builder: (context, _) {
            final auth = widget.auth;
            if (auth.isLoading && !auth.isAuthenticated) {
              return const Scaffold(
                body: Center(child: CircularProgressIndicator()),
              );
            }
            if (!auth.isAuthenticated) {
              return LoginScreen(
                auth: auth,
                onLoggedIn: () => setState(() => _picked = false),
              );
            }
            final needsPicker =
                !_picked && (auth.profile?.workspaces.length ?? 0) > 1;
            if (needsPicker) {
              return WorkspacePickerScreen(
                auth: auth,
                onSelected: () => setState(() => _picked = true),
              );
            }
            return MainShellScreen(auth: auth, updateService: _updates);
          },
        ),
      ),
    );
  }
}

/// Cek pembaruan sekali setelah layar pertama tampil. Kegagalan jaringan
/// diabaikan agar login dan absensi tidak pernah terhalang.
class _AppUpdateGate extends StatefulWidget {
  const _AppUpdateGate({
    required this.service,
    required this.notificationService,
    required this.enabled,
    required this.child,
  });

  final AppUpdateService service;
  final PushNotificationService? notificationService;
  final bool enabled;
  final Widget child;

  @override
  State<_AppUpdateGate> createState() => _AppUpdateGateState();
}

class _AppUpdateGateState extends State<_AppUpdateGate>
    with WidgetsBindingObserver {
  bool _showing = false;
  DateTime? _lastCheck;
  int? _lastStaleBuildShown;
  int? _lastUpdateNotificationBuild;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (!widget.enabled) return;
    WidgetsBinding.instance.addPostFrameCallback((_) => _check());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed || !widget.enabled) return;
    final last = _lastCheck;
    if (last != null &&
        DateTime.now().difference(last) < const Duration(minutes: 5)) {
      return;
    }
    unawaited(_check());
  }

  Future<void> _check() async {
    if (!mounted || _showing) return;
    _showing = true;
    _lastCheck = DateTime.now();
    try {
      final result = await widget.service.checkForUpdate();
      if (result == null || !mounted) return;
      if (!result.staleArtifact &&
          _lastUpdateNotificationBuild != result.info.buildNumber) {
        _lastUpdateNotificationBuild = result.info.buildNumber;
        unawaited(
          widget.notificationService?.showUpdateAvailable(result.info) ??
              Future<void>.value(),
        );
      }
      if (result.staleArtifact) {
        // Dialog stale hanya menampilkan informasi sekali per sesi; tidak
        // memicu unduh/install dan tidak mengulang otomatis setiap resume.
        if (_lastStaleBuildShown == result.info.buildNumber) return;
        _lastStaleBuildShown = result.info.buildNumber;
      }
      await UpdateAvailableDialog.show(
        context,
        service: widget.service,
        result: result,
      );
    } catch (_) {
      // Pemeriksaan otomatis bersifat opsional.
    } finally {
      _showing = false;
    }
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// Layar error konfigurasi saat `.env` tidak ada atau URL tidak valid.
class ConfigurationErrorApp extends StatelessWidget {
  const ConfigurationErrorApp({super.key, required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'mengGawe',
      debugShowCheckedModeBanner: false,
      theme: buildAppTheme(),
      builder: _withAppBackdrop,
      home: Scaffold(
        key: const Key('config-error-screen'),
        backgroundColor: Colors.transparent,
        body: SafeArea(
          child: Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 420),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Icon(
                      Icons.settings_ethernet,
                      size: 34,
                      color: AppColors.danger,
                    ),
                    const SizedBox(height: 14),
                    const Text(
                      'Konfigurasi aplikasi belum lengkap',
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w800,
                        color: AppColors.ink,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      message,
                      key: const Key('config-error-message'),
                      style: const TextStyle(
                        fontSize: 13,
                        height: 1.5,
                        color: AppColors.muted,
                      ),
                    ),
                    const SizedBox(height: 14),
                    const Text(
                      'Salin apps/mobile/.env.example menjadi apps/mobile/.env, '
                      'isi API_PUBLIC_URL (HTTPS/HTTP) dan/atau API_LOCAL_URL (LAN), '
                      'lalu build ulang aplikasi.',
                      style: TextStyle(
                        fontSize: 12,
                        height: 1.5,
                        color: AppColors.ink,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

Widget _withAppBackdrop(BuildContext context, Widget? child) {
  return Stack(
    fit: StackFit.expand,
    children: [
      const ColoredBox(color: AppColors.canvas),
      const AmbientWaves(),
      ?child,
    ],
  );
}
