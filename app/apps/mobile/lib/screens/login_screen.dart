import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../services/auth_service.dart';
import '../services/location_service.dart';
import '../services/permission_onboarding_service.dart';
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

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.surface,
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) {
            return SingleChildScrollView(
              child: ConstrainedBox(
                constraints: BoxConstraints(minHeight: constraints.maxHeight),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const _LoginHeader(),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(24, 28, 24, 24),
                      child: Center(
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 420),
                          child: AnimatedBuilder(
                            animation: widget.auth,
                            builder: (context, _) {
                              return Form(
                                key: _formKey,
                                child: Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    Text(
                                      'Masuk ke akun Anda',
                                      style: Theme.of(context)
                                          .textTheme
                                          .headlineSmall
                                          ?.copyWith(letterSpacing: -0.5),
                                    ),
                                    const SizedBox(height: 6),
                                    Text(
                                      'Catat kehadiran dengan GPS dan selfie kamera depan.',
                                      style: Theme.of(context)
                                          .textTheme
                                          .bodySmall,
                                    ),
                                    const SizedBox(height: 24),
                                    TextFormField(
                                      key: const Key('login-email'),
                                      controller: _email,
                                      keyboardType: TextInputType.emailAddress,
                                      textInputAction: TextInputAction.next,
                                      autofillHints: const [
                                        AutofillHints.email,
                                      ],
                                      decoration: const InputDecoration(
                                        labelText: 'Email',
                                        prefixIcon: Icon(
                                          Icons.mail_outline,
                                          size: 20,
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
                                      textInputAction: TextInputAction.done,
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
                                                ? Icons.visibility_outlined
                                                : Icons.visibility_off_outlined,
                                            size: 20,
                                          ),
                                        ),
                                      ),
                                      validator: (value) =>
                                          (value == null || value.isEmpty)
                                          ? 'Password wajib diisi'
                                          : null,
                                    ),
                                    if (widget.auth.error != null) ...[
                                      const SizedBox(height: 14),
                                      Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 12,
                                          vertical: 10,
                                        ),
                                        decoration: BoxDecoration(
                                          color: AppColors.dangerSoft,
                                          borderRadius: BorderRadius.circular(
                                            8,
                                          ),
                                          border: Border.all(
                                            color: AppColors.danger.withValues(
                                              alpha: 0.25,
                                            ),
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
                                    const SizedBox(height: 22),
                                    FilledButton.icon(
                                      key: const Key('login-submit'),
                                      onPressed: widget.auth.isBusy
                                          ? null
                                          : _submit,
                                      icon: widget.auth.isBusy
                                          ? const SizedBox.square(
                                              dimension: 18,
                                              child: CircularProgressIndicator(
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
                                    const SizedBox(height: 12),
                                    OutlinedButton.icon(
                                      key: const Key('login-offline-visit'),
                                      onPressed: widget.auth.isBusy
                                          ? null
                                          : _openOfflineVisit,
                                      icon: const Icon(
                                        Icons.add_location_alt_outlined,
                                        size: 19,
                                      ),
                                      label: const Text(
                                        'Input Kunjungan (Offline)',
                                      ),
                                    ),
                                    if (_visitPending > 0 ||
                                        _visitFailed > 0) ...[
                                      const SizedBox(height: 10),
                                      Container(
                                        key: const Key(
                                          'login-visit-queue-status',
                                        ),
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 12,
                                          vertical: 9,
                                        ),
                                        decoration: BoxDecoration(
                                          color: AppColors.yellowSoft,
                                          borderRadius: BorderRadius.circular(
                                            8,
                                          ),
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
                                    Row(
                                      children: [
                                        Container(
                                          width: 6,
                                          height: 6,
                                          decoration: const BoxDecoration(
                                            color: AppColors.yellow,
                                            shape: BoxShape.circle,
                                          ),
                                        ),
                                        const SizedBox(width: 8),
                                        Expanded(
                                          child: Text(
                                            'Khusus karyawan. Hubungi Admin/HR jika belum punya akun.',
                                            style: Theme.of(context)
                                                .textTheme
                                                .bodySmall,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ],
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
    );
  }
}

class _LoginHeader extends StatelessWidget {
  const _LoginHeader();

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 148,
      child: Stack(
        children: [
          Positioned.fill(
            child: Container(
              decoration: const BoxDecoration(
                color: AppColors.green,
                borderRadius: BorderRadius.vertical(
                  bottom: Radius.circular(22),
                ),
              ),
            ),
          ),
          Positioned(
            right: 26,
            top: 24,
            child: Transform.rotate(
              angle: 0.18,
              child: Container(
                width: 54,
                height: 54,
                decoration: BoxDecoration(
                  color: AppColors.yellow,
                  borderRadius: BorderRadius.circular(10),
                ),
              ),
            ),
          ),
          Positioned(
            right: 100,
            bottom: 24,
            child: Container(
              width: 18,
              height: 18,
              decoration: BoxDecoration(
                color: AppColors.yellowSoft,
                borderRadius: BorderRadius.circular(3),
              ),
            ),
          ),
          Positioned(
            left: 24,
            right: 140,
            bottom: 22,
            child: Row(
              children: [
                Container(
                  width: 38,
                  height: 38,
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(9),
                  ),
                  alignment: Alignment.center,
                  child: const Text(
                    'A',
                    style: TextStyle(
                      color: AppColors.greenDark,
                      fontWeight: FontWeight.w800,
                      fontSize: 18,
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                const Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Absensi',
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 21,
                          fontWeight: FontWeight.w800,
                          letterSpacing: -0.4,
                        ),
                      ),
                      SizedBox(height: 2),
                      Text(
                        'Kehadiran presisi',
                        style: TextStyle(
                          color: Color(0xFFD1FAE5),
                          fontSize: 11,
                          fontWeight: FontWeight.w500,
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
}
