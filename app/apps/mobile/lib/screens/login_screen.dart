import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../services/auth_service.dart';
import '../services/location_service.dart';
import '../services/permission_onboarding_service.dart';
import '../theme/ambient_waves.dart';
import '../theme/app_theme.dart';
import 'offline_visit_form_screen.dart';

class LoginScreen extends StatefulWidget {
  const LoginScreen({
    super.key,
    required this.auth,
    required this.onLoggedIn,
    this.permissionService = const PermissionOnboardingService(),
    this.visitLocationService,
    this.visitOfflineDirectory,
  });

  final AuthService auth;
  final VoidCallback onLoggedIn;
  final PermissionOnboardingService permissionService;
  final LocationService? visitLocationService;
  final Future<Directory> Function()? visitOfflineDirectory;

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final _formKey = GlobalKey<FormState>();
  final _email = TextEditingController();
  final _password = TextEditingController();
  bool _obscure = true;
  bool _rememberDevice = true;
  int _visitPending = 0;
  int _visitFailed = 0;

  @override
  void initState() {
    super.initState();
    widget.auth.addListener(_onAuthChanged);
    unawaited(_refreshVisitQueue());
    // Login tampil lebih dulu; dialog izin OS diminta langsung setelah frame
    // pertama tanpa halaman onboarding kustom.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(widget.permissionService.requestAll());
    });
  }

  @override
  void dispose() {
    widget.auth.removeListener(_onAuthChanged);
    _email.dispose();
    _password.dispose();
    super.dispose();
  }

  void _onAuthChanged() {
    unawaited(_refreshVisitQueue());
  }

  Future<void> _refreshVisitQueue() async {
    final all = await widget.auth.visitQueue.all();
    if (!mounted) return;
    final pending = all.where((entry) => !entry.isFailed).length;
    final failed = all.where((entry) => entry.isFailed).length;
    if (pending != _visitPending || failed != _visitFailed) {
      setState(() {
        _visitPending = pending;
        _visitFailed = failed;
      });
    }
  }

  Future<void> _openOfflineVisit() async {
    final saved = await Navigator.of(context).push<bool>(
      MaterialPageRoute<bool>(
        builder: (_) => OfflineVisitFormScreen(
          auth: widget.auth,
          locationService: widget.visitLocationService,
          offlineDirectory: widget.visitOfflineDirectory,
        ),
      ),
    );
    await _refreshVisitQueue();
    if (saved == true && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Kunjungan tersimpan lokal dan akan dikirim otomatis setelah login dan terhubung ke server.',
          ),
        ),
      );
    }
  }

  Future<void> _submit() async {
    if (!(_formKey.currentState?.validate() ?? false)) return;
    final ok = await widget.auth.login(_email.text, _password.text);
    if (!mounted) return;
    if (ok) widget.onLoggedIn();
  }

  OutlineInputBorder _fieldBorder(Color color, [double width = 1]) {
    return OutlineInputBorder(
      borderRadius: BorderRadius.circular(16),
      borderSide: BorderSide(color: color, width: width),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.canvas,
      body: Stack(
        children: [
          const Positioned.fill(child: AmbientWaves()),
          SafeArea(
            child: LayoutBuilder(
              builder: (context, constraints) {
                return SingleChildScrollView(
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      minHeight: constraints.maxHeight,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        const _BrandBar(),
                        Padding(
                          padding: const EdgeInsets.fromLTRB(20, 14, 20, 28),
                          child: Center(
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 420),
                              child: AnimatedBuilder(
                                animation: widget.auth,
                                builder: (context, _) {
                                  return Container(
                                    padding: const EdgeInsets.fromLTRB(
                                      20,
                                      22,
                                      20,
                                      20,
                                    ),
                                    decoration: const BoxDecoration(),
                                    child: Form(
                                      key: _formKey,
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.stretch,
                                        children: [
                                          Text(
                                            'Masuk Akun',
                                            style: Theme.of(context)
                                                .textTheme
                                                .headlineMedium
                                                ?.copyWith(
                                                  fontSize: 30,
                                                  letterSpacing: -0.8,
                                                ),
                                          ),
                                          const SizedBox(height: 6),
                                          Text(
                                            'Portal Absensi & Kunjungan',
                                            style: Theme.of(context)
                                                .textTheme
                                                .bodySmall,
                                          ),
                                          const SizedBox(height: 24),
                                          TextFormField(
                                            key: const Key('login-email'),
                                            controller: _email,
                                            keyboardType:
                                                TextInputType.emailAddress,
                                            textInputAction:
                                                TextInputAction.next,
                                            autofillHints: const [
                                              AutofillHints.email,
                                            ],
                                            decoration: InputDecoration(
                                              labelText: 'Email atau NIP',
                                              hintText: 'nama@perusahaan.com',
                                              prefixIcon: const Icon(
                                                Icons.mail_outline,
                                                size: 20,
                                              ),
                                              border: _fieldBorder(
                                                AppColors.line,
                                              ),
                                              enabledBorder: _fieldBorder(
                                                AppColors.line,
                                              ),
                                              focusedBorder: _fieldBorder(
                                                AppColors.primary,
                                                1.6,
                                              ),
                                              errorBorder: _fieldBorder(
                                                AppColors.danger,
                                              ),
                                              focusedErrorBorder: _fieldBorder(
                                                AppColors.danger,
                                                1.6,
                                              ),
                                            ),
                                            validator: (value) {
                                              final email = value?.trim() ?? '';
                                              if (!email.contains('@') ||
                                                  !email.contains('.')) {
                                                return 'Masukkan email yang valid';
                                              }
                                              return null;
                                            },
                                          ),
                                          const SizedBox(height: 14),
                                          TextFormField(
                                            key: const Key('login-password'),
                                            controller: _password,
                                            obscureText: _obscure,
                                            textInputAction:
                                                TextInputAction.done,
                                            autofillHints: const [
                                              AutofillHints.password,
                                            ],
                                            onFieldSubmitted: (_) => _submit(),
                                            decoration: InputDecoration(
                                              labelText: 'Password',
                                              prefixIcon: const Icon(
                                                Icons.lock_outline,
                                                size: 20,
                                              ),
                                              suffixIcon: IconButton(
                                                tooltip: _obscure
                                                    ? 'Tampilkan password'
                                                    : 'Sembunyikan password',
                                                onPressed: () => setState(
                                                  () => _obscure = !_obscure,
                                                ),
                                                icon: Icon(
                                                  _obscure
                                                      ? Icons
                                                            .visibility_outlined
                                                      : Icons
                                                            .visibility_off_outlined,
                                                  size: 20,
                                                ),
                                              ),
                                              border: _fieldBorder(
                                                AppColors.line,
                                              ),
                                              enabledBorder: _fieldBorder(
                                                AppColors.line,
                                              ),
                                              focusedBorder: _fieldBorder(
                                                AppColors.primary,
                                                1.6,
                                              ),
                                              errorBorder: _fieldBorder(
                                                AppColors.danger,
                                              ),
                                              focusedErrorBorder: _fieldBorder(
                                                AppColors.danger,
                                                1.6,
                                              ),
                                            ),
                                            validator: (value) =>
                                                (value == null || value.isEmpty)
                                                ? 'Password wajib diisi'
                                                : null,
                                          ),
                                          const SizedBox(height: 6),
                                          Row(
                                            children: [
                                              SizedBox(
                                                width: 24,
                                                height: 24,
                                                child: Checkbox(
                                                  key: const Key(
                                                    'login-remember-device',
                                                  ),
                                                  value: _rememberDevice,
                                                  onChanged: (value) =>
                                                      setState(
                                                        () => _rememberDevice =
                                                            value ?? false,
                                                      ),
                                                  shape: RoundedRectangleBorder(
                                                    borderRadius:
                                                        BorderRadius.circular(
                                                          6,
                                                        ),
                                                  ),
                                                ),
                                              ),
                                              const SizedBox(width: 8),
                                              const Expanded(
                                                child: Text(
                                                  'Ingat perangkat',
                                                  style: TextStyle(
                                                    fontSize: 12.5,
                                                    fontWeight: FontWeight.w600,
                                                    color: AppColors.ink,
                                                  ),
                                                ),
                                              ),
                                            ],
                                          ),
                                          if (widget.auth.error != null) ...[
                                            const SizedBox(height: 12),
                                            Container(
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                    horizontal: 12,
                                                    vertical: 10,
                                                  ),
                                              decoration: BoxDecoration(
                                                color: AppColors.dangerSoft,
                                                borderRadius:
                                                    BorderRadius.circular(12),
                                                border: Border.all(
                                                  color: AppColors.danger
                                                      .withValues(alpha: 0.25),
                                                ),
                                              ),
                                              child: Text(
                                                widget.auth.error!,
                                                key: const Key('login-error'),
                                                style: const TextStyle(
                                                  color: AppColors.danger,
                                                  fontSize: 13,
                                                  fontWeight: FontWeight.w600,
                                                ),
                                              ),
                                            ),
                                          ],
                                          const SizedBox(height: 18),
                                          Container(
                                            height: 56,
                                            decoration: BoxDecoration(
                                              gradient: const LinearGradient(
                                                colors: [
                                                  AppColors.primary,
                                                  AppColors.emerald,
                                                  AppColors.gold,
                                                ],
                                                stops: [0.0, 0.72, 1.0],
                                              ),
                                              borderRadius:
                                                  BorderRadius.circular(999),
                                            ),
                                            child: FilledButton.icon(
                                              key: const Key('login-submit'),
                                              style: FilledButton.styleFrom(
                                                backgroundColor:
                                                    Colors.transparent,
                                                disabledBackgroundColor:
                                                    Colors.transparent,
                                                shadowColor: Colors.transparent,
                                                surfaceTintColor:
                                                    Colors.transparent,
                                                minimumSize:
                                                    const Size.fromHeight(56),
                                                shape: RoundedRectangleBorder(
                                                  borderRadius:
                                                      BorderRadius.circular(
                                                        999,
                                                      ),
                                                ),
                                              ),
                                              onPressed: widget.auth.isBusy
                                                  ? null
                                                  : _submit,
                                              icon: widget.auth.isBusy
                                                  ? const SizedBox.square(
                                                      dimension: 18,
                                                      child:
                                                          CircularProgressIndicator(
                                                            strokeWidth: 2,
                                                            color: Colors.white,
                                                          ),
                                                    )
                                                  : const Icon(
                                                      Icons.arrow_forward,
                                                      size: 20,
                                                    ),
                                              label: const Text('Masuk'),
                                            ),
                                          ),
                                          const SizedBox(height: 18),
                                          Row(
                                            children: [
                                              const Expanded(child: Divider()),
                                              Padding(
                                                padding:
                                                    const EdgeInsets.symmetric(
                                                      horizontal: 12,
                                                    ),
                                                child: Text(
                                                  'atau mode offline',
                                                  style: Theme.of(context)
                                                      .textTheme
                                                      .bodySmall,
                                                ),
                                              ),
                                              const Expanded(child: Divider()),
                                            ],
                                          ),
                                          const SizedBox(height: 14),
                                          OutlinedButton.icon(
                                            key: const Key(
                                              'login-offline-visit',
                                            ),
                                            style: OutlinedButton.styleFrom(
                                              foregroundColor:
                                                  AppColors.primaryDark,
                                              side: const BorderSide(
                                                color: AppColors.line,
                                              ),
                                              minimumSize:
                                                  const Size.fromHeight(48),
                                              shape: RoundedRectangleBorder(
                                                borderRadius:
                                                    BorderRadius.circular(999),
                                              ),
                                            ),
                                            onPressed: widget.auth.isBusy
                                                ? null
                                                : _openOfflineVisit,
                                            icon: const Icon(
                                              Icons.add_location_alt_outlined,
                                              size: 19,
                                            ),
                                            label: const Text(
                                              'Catat Kunjungan Offline',
                                            ),
                                          ),
                                          if (_visitPending > 0 ||
                                              _visitFailed > 0) ...[
                                            const SizedBox(height: 10),
                                            Container(
                                              key: const Key(
                                                'login-visit-queue-status',
                                              ),
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                    horizontal: 12,
                                                    vertical: 9,
                                                  ),
                                              decoration: BoxDecoration(
                                                color: AppColors.yellowSoft,
                                                borderRadius:
                                                    BorderRadius.circular(12),
                                                border: Border.all(
                                                  color: AppColors.yellowLine,
                                                ),
                                              ),
                                              child: Text(
                                                _visitFailed > 0
                                                    ? '$_visitPending kunjungan tertunda dan '
                                                          '$_visitFailed gagal. Data tersimpan '
                                                          'lokal dan dikirim otomatis saat '
                                                          'terhubung.'
                                                    : '$_visitPending kunjungan tertunda '
                                                          'tersimpan lokal. Akan dikirim '
                                                          'otomatis setelah login dan '
                                                          'terhubung ke server.',
                                                style: const TextStyle(
                                                  fontSize: 11.5,
                                                  height: 1.4,
                                                  fontWeight: FontWeight.w600,
                                                  color: AppColors.yellowInk,
                                                ),
                                              ),
                                            ),
                                          ],
                                          const SizedBox(height: 20),
                                          Center(
                                            child: RichText(
                                              textAlign: TextAlign.center,
                                              text: TextSpan(
                                                style: Theme.of(context)
                                                    .textTheme
                                                    .bodySmall,
                                                children: const [
                                                  TextSpan(
                                                    text: 'Belum punya akun? ',
                                                  ),
                                                  TextSpan(
                                                    text: 'Hubungi Admin',
                                                    style: TextStyle(
                                                      color: AppColors.primary,
                                                      fontWeight:
                                                          FontWeight.w700,
                                                    ),
                                                  ),
                                                ],
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  );
                                },
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

/// Bilah merek di bagian atas layar login, di atas latar gelombang.
class _BrandBar extends StatelessWidget {
  const _BrandBar();

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(22, 30, 22, 16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 76,
            height: 76,
            decoration: BoxDecoration(
              gradient: const LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [
                  AppColors.primaryDark,
                  AppColors.emerald,
                  AppColors.gold,
                ],
                stops: [0.0, 0.78, 1.0],
              ),
              borderRadius: BorderRadius.circular(22),
            ),
            alignment: Alignment.center,
            child: const Icon(
              Icons.apartment_rounded,
              color: Colors.white,
              size: 40,
            ),
          ),
          const SizedBox(height: 14),
          const Column(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Text(
                'Solusi Sejalan',
                style: TextStyle(
                  fontSize: 28,
                  fontWeight: FontWeight.w800,
                  letterSpacing: -0.3,
                  color: AppColors.ink,
                ),
              ),
              SizedBox(height: 1),
              Text(
                'Portal Absensi & Kunjungan',
                style: TextStyle(fontSize: 14, color: AppColors.muted),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
