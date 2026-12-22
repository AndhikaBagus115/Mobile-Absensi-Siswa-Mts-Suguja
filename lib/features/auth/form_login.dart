import '../../core/safe_log.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_animate/flutter_animate.dart';

import '../../core/constants.dart';
import '../../core/exceptions.dart';
import '../../core/ui/bouncing_widget.dart';
import '../../data/repositories/repositories.dart';
import 'auth_wrapper.dart';

enum LoginMode { guru, wali }

class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key});

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final _guruFormKey = GlobalKey<FormState>();
  final _waliFormKey = GlobalKey<FormState>();

  final _emailController = TextEditingController();
  final _passwordController = TextEditingController();
  final _contactController = TextEditingController();
  final _otpController = TextEditingController();
  String? _requestedContact;
  int _otpCooldown = 0;
  Timer? _otpTimer;

  final _authRepository = AuthRepository();

  LoginMode _selectedMode = LoginMode.guru;
  bool _obscurePassword = true;
  bool _isLoading = false;

  @override
  void dispose() {
    _emailController.dispose();
    _passwordController.dispose();
    _contactController.dispose();
    _otpController.dispose();
    _otpTimer?.cancel();
    super.dispose();
  }

  Future<void> _handleGuruLogin() async {
    if (_isLoading || !_guruFormKey.currentState!.validate()) return;

    setState(() => _isLoading = true);

    try {
      SafeLog.debug('form_login.login_guru_email');
      await _authRepository.signIn(
        email: _emailController.text.trim(),
        password: _passwordController.text,
      );

      if (mounted) {
        Navigator.pushReplacement(
          context,
          MaterialPageRoute(builder: (context) => const AuthWrapper()),
        );
      }
    } catch (e) {
      final msg = ErrorFormatter.format(e);
      _showErrorSnackbar(msg);
      HapticFeedback.vibrate();
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _handleWaliLogin() async {
    if (_isLoading || !_waliFormKey.currentState!.validate()) return;
    setState(() => _isLoading = true);
    try {
      if (_requestedContact == null) {
        await _requestOtp();
      } else {
        await _authRepository.verifyParentOtp(
          contact: _requestedContact!,
          token: _otpController.text,
        );
        if (!mounted) return;
        Navigator.of(context).pushAndRemoveUntil(
          MaterialPageRoute(builder: (_) => const AuthWrapper()),
          (_) => false,
        );
      }
    } catch (_) {
      _showErrorSnackbar(
        _requestedContact == null
            ? 'Kode belum dapat dikirim. Coba lagi atau hubungi admin sekolah.'
            : 'Kode OTP tidak valid atau kedaluwarsa. Silakan coba lagi.',
      );
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _requestOtp() async {
    if (_otpCooldown > 0) return;
    final contact = AuthRepository.normalizeParentContact(
      _contactController.text,
    );
    await _authRepository.requestParentOtp(contact);
    if (!mounted) return;
    setState(() {
      _requestedContact = contact;
      _otpCooldown = 60;
    });
    _otpTimer?.cancel();
    _otpTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted || _otpCooldown <= 1) {
        timer.cancel();
        if (mounted) setState(() => _otpCooldown = 0);
        return;
      }
      setState(() => _otpCooldown--);
    });
  }

  Future<void> _resendOtp() async {
    if (_isLoading || _otpCooldown > 0) return;
    setState(() => _isLoading = true);
    try {
      await _requestOtp();
    } catch (_) {
      _showErrorSnackbar('Kode belum dapat dikirim ulang. Silakan coba lagi.');
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  void _showErrorSnackbar(String message) {
    if (!mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(
        content: Row(
          children: [
            const Icon(
              Icons.info_outline_rounded,
              color: Colors.white,
              size: 20,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                message,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  height: 1.3,
                ),
              ),
            ),
          ],
        ),
        backgroundColor: const Color(0xFFDC2626),
        behavior: SnackBarBehavior.floating,
        duration: const Duration(seconds: 4),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF8FAFC),
      body: LayoutBuilder(
        builder: (context, constraints) {
          return SingleChildScrollView(
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            child: ConstrainedBox(
              constraints: BoxConstraints(minHeight: constraints.maxHeight),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Column(
                    children: [
                      _buildHeader(),
                      Transform.translate(
                        offset: const Offset(0, -30),
                        child: _buildMainForm(),
                      ),
                    ],
                  ),
                  _buildFooter(),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildHeader() {
    return Container(
      width: double.infinity,
      padding: EdgeInsets.fromLTRB(
        24,
        MediaQuery.paddingOf(context).top + 24,
        24,
        48,
      ),
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          colors: [
            Color(0xFF1E3A8A), // Deep Navy
            Color(0xFF1D4ED8), // Royal Blue
            Color(0xFF2563EB), // Blue
          ],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.only(
          bottomLeft: Radius.circular(36),
          bottomRight: Radius.circular(36),
        ),
      ),
      child: Column(
        children: [
          // Logo / Icon with glowing ring
          Container(
                padding: const EdgeInsets.all(4),
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: Colors.white.withValues(alpha: 0.2),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.15),
                      blurRadius: 15,
                      offset: const Offset(0, 6),
                    ),
                  ],
                ),
                child: CircleAvatar(
                  radius: 40,
                  backgroundColor: Colors.white,
                  child: ClipOval(
                    child: Image.asset(
                      'assets/logoMts.png',
                      width: 66,
                      height: 66,
                      fit: BoxFit.contain,
                      errorBuilder: (context, error, stackTrace) => const Icon(
                        Icons.school_rounded,
                        size: 44,
                        color: Color(0xFF2563EB),
                      ),
                    ),
                  ),
                ),
              )
              .animate()
              .scale(duration: 600.ms, curve: Curves.easeOutBack)
              .shimmer(delay: 700.ms, duration: 1200.ms, color: Colors.white38),

          const SizedBox(height: 14),

          // App / School Title
          Text(
                AppConstants.schoolName,
                style: const TextStyle(
                  fontSize: 21,
                  fontWeight: FontWeight.w800,
                  color: Colors.white,
                  letterSpacing: 0.3,
                ),
                textAlign: TextAlign.center,
              )
              .animate()
              .fadeIn(delay: 200.ms, duration: 500.ms)
              .slideY(begin: 0.2, end: 0),

          const SizedBox(height: 6),

          // Subtitle Badge
          Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 5,
                ),
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.18),
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(color: Colors.white30, width: 1),
                ),
                child: const Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.qr_code_scanner_rounded,
                      size: 14,
                      color: Colors.white,
                    ),
                    SizedBox(width: 6),
                    Flexible(
                      child: Text(
                        'Sistem Presensi Digital Siswa',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 12,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                  ],
                ),
              )
              .animate()
              .fadeIn(delay: 350.ms, duration: 500.ms)
              .scale(begin: const Offset(0.9, 0.9)),
        ],
      ),
    );
  }

  Widget _buildMainForm() {
    return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20),
          child: Container(
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(24),
              boxShadow: [
                BoxShadow(
                  color: const Color(0xFF1E3A8A).withValues(alpha: 0.08),
                  blurRadius: 24,
                  offset: const Offset(0, 10),
                ),
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.03),
                  blurRadius: 6,
                  offset: const Offset(0, 2),
                ),
              ],
            ),
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Mode Selector Tabs (Guru / Admin vs Wali Murid)
                  _buildModeSelector(),
                  const SizedBox(height: 24),

                  // Animated Form Switcher
                  AnimatedCrossFade(
                    duration: const Duration(milliseconds: 300),
                    crossFadeState: _selectedMode == LoginMode.guru
                        ? CrossFadeState.showFirst
                        : CrossFadeState.showSecond,
                    firstChild: _buildGuruForm(),
                    secondChild: _buildWaliForm(),
                  ),
                ],
              ),
            ),
          ),
        )
        .animate()
        .fadeIn(delay: 300.ms, duration: 600.ms)
        .slideY(begin: 0.15, end: 0, curve: Curves.easeOutCubic);
  }

  Widget _buildModeSelector() {
    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: const Color(0xFFF1F5F9),
        borderRadius: BorderRadius.circular(16),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final guru = _buildModeTab(
            LoginMode.guru,
            'Guru / Admin',
            Icons.badge_rounded,
          );
          final wali = _buildModeTab(
            LoginMode.wali,
            'Wali Murid',
            Icons.family_restroom_rounded,
          );
          final scale = MediaQuery.textScalerOf(context).scale(13) / 13;
          if (constraints.maxWidth < 240 * scale) {
            return Column(children: [guru, wali]);
          }
          return Row(
            children: [
              Expanded(child: guru),
              Expanded(child: wali),
            ],
          );
        },
      ),
    );
  }

  Widget _buildModeTab(LoginMode mode, String label, IconData icon) {
    final selected = _selectedMode == mode;
    return BouncingWidget(
      selected: selected,
      onTap: _isLoading
          ? null
          : () {
              if (!selected) {
                FocusScope.of(context).unfocus();
                setState(() => _selectedMode = mode);
                HapticFeedback.selectionClick();
              }
            },
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        constraints: const BoxConstraints(minHeight: 48),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
        decoration: BoxDecoration(
          color: selected ? Colors.white : Colors.transparent,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              icon,
              size: 16,
              color: selected
                  ? const Color(0xFF2563EB)
                  : const Color(0xFF475569),
            ),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                label,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.bold,
                  color: selected
                      ? const Color(0xFF1E293B)
                      : const Color(0xFF475569),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildGuruForm() {
    return Form(
      key: _guruFormKey,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Portal Guru & Admin',
            style: TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.w800,
              color: Color(0xFF1E293B),
            ),
          ),
          const SizedBox(height: 4),
          const Text(
            'Masukkan email dan kata sandi akun terdaftar.',
            style: TextStyle(fontSize: 12, color: Color(0xFF64748B)),
          ),
          const SizedBox(height: 20),

          // Email Field
          TextFormField(
            controller: _emailController,
            keyboardType: TextInputType.emailAddress,
            textInputAction: TextInputAction.next,
            style: const TextStyle(fontWeight: FontWeight.w500),
            decoration: InputDecoration(
              labelText: 'Email Akun',
              hintText: 'nama@sekolah.sch.id',
              errorMaxLines: 5,
              prefixIcon: const Icon(
                Icons.alternate_email_rounded,
                color: Color(0xFF2563EB),
              ),
              filled: true,
              fillColor: const Color(0xFFF8FAFC),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(16),
                borderSide: BorderSide(color: Colors.grey.shade300),
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(16),
                borderSide: BorderSide(color: Colors.grey.shade200),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(16),
                borderSide: const BorderSide(
                  color: Color(0xFF2563EB),
                  width: 2,
                ),
              ),
            ),
            validator: (value) {
              if (value == null || value.trim().isEmpty) {
                return 'Email tidak boleh kosong';
              }
              if (!value.contains('@')) {
                return 'Format email tidak valid';
              }
              return null;
            },
          ),
          const SizedBox(height: 16),

          // Password Field
          TextFormField(
            controller: _passwordController,
            obscureText: _obscurePassword,
            textInputAction: TextInputAction.done,
            onFieldSubmitted: (_) => _handleGuruLogin(),
            style: const TextStyle(fontWeight: FontWeight.w500),
            decoration: InputDecoration(
              labelText: 'Kata Sandi',
              hintText: 'Kata sandi',
              errorMaxLines: 5,
              prefixIcon: const Icon(
                Icons.lock_outline_rounded,
                color: Color(0xFF2563EB),
              ),
              suffixIcon: IconButton(
                tooltip: _obscurePassword
                    ? 'Tampilkan kata sandi'
                    : 'Sembunyikan kata sandi',
                icon: Icon(
                  _obscurePassword
                      ? Icons.visibility_off_outlined
                      : Icons.visibility_outlined,
                  color: Colors.grey.shade600,
                ),
                onPressed: () {
                  setState(() => _obscurePassword = !_obscurePassword);
                },
              ),
              filled: true,
              fillColor: const Color(0xFFF8FAFC),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(16),
                borderSide: BorderSide(color: Colors.grey.shade300),
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(16),
                borderSide: BorderSide(color: Colors.grey.shade200),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(16),
                borderSide: const BorderSide(
                  color: Color(0xFF2563EB),
                  width: 2,
                ),
              ),
            ),
            validator: (value) {
              if (value == null || value.isEmpty) {
                return 'Kata sandi tidak boleh kosong';
              }
              if (value.length < 6) {
                return 'Kata sandi minimal 6 karakter';
              }
              return null;
            },
          ),
          const SizedBox(height: 24),

          // Submit Button
          BouncingWidget(
            onTap: _isLoading ? null : _handleGuruLogin,
            semanticLabel: _isLoading ? 'Sedang masuk' : null,
            child: _buildSubmitButton(label: 'MASUK'),
          ),
          const SizedBox(height: 12),
          const Text(
            'Lupa kata sandi atau akun bermasalah? Hubungi admin sekolah.',
            style: TextStyle(
              fontSize: 12,
              height: 1.4,
              color: Color(0xFF475569),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildWaliForm() {
    final awaitingCode = _requestedContact != null;
    return Form(
      key: _waliFormKey,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Portal Wali Murid',
            style: TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.bold,
              color: Color(0xFF1E293B),
            ),
          ),
          const SizedBox(height: 6),
          const Text(
            'Masuk dengan kode OTP ke email atau nomor HP yang terdaftar di sekolah.',
            style: TextStyle(fontSize: 12, color: Color(0xFF64748B)),
          ),
          const SizedBox(height: 20),
          TextFormField(
            controller: _contactController,
            enabled: !awaitingCode && !_isLoading,
            keyboardType: TextInputType.emailAddress,
            autofillHints: const [
              AutofillHints.email,
              AutofillHints.telephoneNumber,
            ],
            textInputAction: TextInputAction.done,
            onFieldSubmitted: (_) => _handleWaliLogin(),
            decoration: _otpDecoration('Kontak', Icons.contact_mail_outlined),
            validator: (value) {
              if (value == null || value.trim().isEmpty) {
                return 'Kontak terdaftar wajib diisi';
              }
              try {
                AuthRepository.normalizeParentContact(value);
                return null;
              } catch (_) {
                return 'Masukkan email atau nomor HP yang valid';
              }
            },
          ),
          if (awaitingCode) ...[
            const SizedBox(height: 16),
            const Text(
              'Masukkan kode 6 angka dari email atau SMS Anda.',
              style: TextStyle(fontSize: 12, color: Color(0xFF64748B)),
            ),
            const SizedBox(height: 12),
            TextFormField(
              controller: _otpController,
              keyboardType: TextInputType.number,
              autofillHints: const [AutofillHints.oneTimeCode],
              inputFormatters: [FilteringTextInputFormatter.digitsOnly],
              maxLength: 6,
              enabled: !_isLoading,
              textInputAction: TextInputAction.done,
              onFieldSubmitted: (_) => _handleWaliLogin(),
              decoration: _otpDecoration('Kode OTP', Icons.password_rounded),
              validator: (value) => RegExp(r'^\d{6}$').hasMatch(value ?? '')
                  ? null
                  : 'Kode OTP harus terdiri dari 6 angka',
            ),
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              spacing: 8,
              children: [
                TextButton(
                  onPressed: _isLoading || _otpCooldown > 0 ? null : _resendOtp,
                  child: Text(
                    _otpCooldown > 0
                        ? 'Kirim ulang ($_otpCooldown dtk)'
                        : 'Kirim ulang OTP',
                  ),
                ),
                TextButton(
                  onPressed: _isLoading
                      ? null
                      : () => setState(() {
                          _requestedContact = null;
                          _otpController.clear();
                        }),
                  child: const Text('Ganti kontak'),
                ),
              ],
            ),
          ],
          const SizedBox(height: 24),
          BouncingWidget(
            onTap: _isLoading || (!awaitingCode && _otpCooldown > 0)
                ? null
                : _handleWaliLogin,
            semanticLabel: _isLoading ? 'Memproses kode OTP' : null,
            child: _buildSubmitButton(
              label: awaitingCode ? 'VERIFIKASI OTP' : 'KIRIM KODE OTP',
            ),
          ),
          const SizedBox(height: 12),
          const Text(
            'Jika kontak berubah atau kode tidak diterima, hubungi admin sekolah untuk bantuan akun dan hubungan anak.',
            style: TextStyle(
              fontSize: 12,
              height: 1.4,
              color: Color(0xFF64748B),
            ),
          ),
        ],
      ),
    );
  }

  InputDecoration _otpDecoration(String label, IconData icon) =>
      InputDecoration(
        labelText: label,
        errorMaxLines: 5,
        prefixIcon: Icon(icon, color: const Color(0xFF2563EB)),
        filled: true,
        fillColor: const Color(0xFFF8FAFC),
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(16)),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: const BorderSide(color: Color(0xFFE2E8F0)),
        ),
      );

  Widget _buildSubmitButton({required String label}) {
    return Container(
      width: double.infinity,
      constraints: const BoxConstraints(minHeight: 52),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: _isLoading
              ? [Colors.grey.shade400, Colors.grey.shade500]
              : [const Color(0xFF1D4ED8), const Color(0xFF2563EB)],
          begin: Alignment.centerLeft,
          end: Alignment.centerRight,
        ),
        borderRadius: BorderRadius.circular(16),
        boxShadow: _isLoading
            ? null
            : [
                BoxShadow(
                  color: const Color(0xFF2563EB).withValues(alpha: 0.4),
                  blurRadius: 16,
                  offset: const Offset(0, 6),
                ),
              ],
      ),
      child: Center(
        child: _isLoading
            ? const SizedBox(
                width: 24,
                height: 24,
                child: CircularProgressIndicator(
                  color: Colors.white,
                  strokeWidth: 2.5,
                ),
              )
            : Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Flexible(
                    child: Text(
                      label,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.bold,
                        color: Colors.white,
                        letterSpacing: 0.6,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  const Icon(
                    Icons.arrow_forward_rounded,
                    color: Colors.white,
                    size: 18,
                  ),
                ],
              ),
      ),
    );
  }

  Widget _buildFooter() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
      child: Column(
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const Icon(
                Icons.verified_user_rounded,
                size: 14,
                color: Color(0xFF94A3B8),
              ),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  '© ${DateTime.now().year} ${AppConstants.schoolName}',
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    color: Color(0xFF475569),
                    fontSize: 12,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
