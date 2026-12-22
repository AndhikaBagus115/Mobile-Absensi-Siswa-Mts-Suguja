import '../../core/safe_log.dart';
import 'package:flutter/painting.dart';
import 'package:supabase_flutter/supabase_flutter.dart' as supabase;

import '../../core/constants.dart';
import '../../core/exceptions.dart';
import '../models/models.dart';
import '../services/onesignal_service.dart';
import '../services/secure_storage_service.dart';
import '../services/supabase_service.dart';

/// Repository for teacher (guru) and authentication operations
class AuthRepository {
  final supabase.SupabaseClient _client = supabaseService.client;

  /// Sign in with email and password
  Future<supabase.AuthResponse> signIn({
    required String email,
    required String password,
  }) async {
    try {
      final response = await _client.auth.signInWithPassword(
        email: email.trim(),
        password: password,
      );
      if (response.user != null) {
        await OneSignalService.loginUser(response.user!.id);
      }
      return response;
    } on supabase.AuthException catch (e) {
      throw AuthException(message: e.message, originalException: e);
    }
  }

  /// Sign out current user
  Future<void> signOut() async {
    try {
      await OneSignalService.logoutUser();
      await _client.auth.signOut();
    } on supabase.AuthException {
      SafeLog.debug('auth_repository.sign_out_error');
    } catch (e) {
      SafeLog.debug('auth_repository.sign_out_error');
    } finally {
      try {
        if (_client.auth.currentSession != null) {
          await _client.auth.signOut(scope: supabase.SignOutScope.local);
        }
      } finally {
        await clearLocalSessionData();
      }
    }
  }

  static Future<void> clearLocalSessionData() async {
    await OneSignalService.logoutUser();
    await SecureUserPreferences.clearPrivateCache();
    await eraseLegacyPrivatePreferences();
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
  }

  /// Check the token with Auth before using a persisted session for routing.
  Future<void> validateSession() async {
    final response = await _client.auth.getUser();
    if (response.user?.id != currentUserId) {
      throw AuthException(message: 'Sesi tidak valid. Silakan masuk kembali.');
    }
  }

  Future<void> requestParentOtp(String contact) async {
    final normalized = normalizeParentContact(contact);
    await _client.auth.signInWithOtp(
      email: normalized.contains('@') ? normalized : null,
      phone: normalized.contains('@') ? null : normalized,
      shouldCreateUser: false,
    );
  }

  Future<void> verifyParentOtp({
    required String contact,
    required String token,
  }) async {
    final normalized = normalizeParentContact(contact);
    if (!RegExp(r'^\d{6}$').hasMatch(token.trim())) {
      throw ValidationException(
        message: 'Kode OTP harus terdiri dari 6 angka.',
      );
    }
    final isEmail = normalized.contains('@');
    final response = await _client.auth.verifyOTP(
      email: isEmail ? normalized : null,
      phone: isEmail ? null : normalized,
      token: token.trim(),
      type: isEmail ? supabase.OtpType.email : supabase.OtpType.sms,
    );
    if (response.session == null) {
      throw AuthException(message: 'Kode OTP tidak valid atau kedaluwarsa.');
    }
  }

  static String normalizeParentContact(String contact) {
    final value = contact.trim();
    if (RegExp(r'^[^\s@]+@[^\s@]+\.[^\s@]+$').hasMatch(value)) {
      return value.toLowerCase();
    }
    var phone = value.replaceAll(RegExp(r'[\s()-]'), '');
    if (phone.startsWith('08')) phone = '+62${phone.substring(1)}';
    if (phone.startsWith('628')) phone = '+$phone';
    if (!RegExp(r'^\+[1-9]\d{7,14}$').hasMatch(phone)) {
      throw ValidationException(
        message: 'Masukkan email atau nomor HP terdaftar yang valid.',
      );
    }
    return phone;
  }

  /// Get current user's guru profile
  Future<Guru?> getCurrentGuruProfile() async {
    final userId = supabaseService.currentUserId;
    if (userId == null) return null;

    try {
      final response = await _client
          .from(DbTables.guru)
          .select()
          .eq(GuruColumns.id, userId)
          .maybeSingle();

      if (response == null) return null;
      return Guru.fromJson(response);
    } on supabase.PostgrestException catch (e) {
      throw RepositoryException(
        message: 'Gagal mengambil profil guru: ${e.message}',
        originalException: e,
      );
    }
  }

  /// Get user role for routing
  Future<UserRole?> getCurrentUserRole() async {
    final userId = supabaseService.currentUserId;
    if (userId == null) return null;

    try {
      final response = await _client
          .from(DbTables.guru)
          .select(GuruColumns.role)
          .eq(GuruColumns.id, userId)
          .maybeSingle();

      if (response == null) return null;
      final value = response[GuruColumns.role] as String?;
      for (final role in UserRole.values) {
        if (role.value == value) return role;
      }
      return null;
    } on supabase.PostgrestException {
      SafeLog.debug('auth_repository.error_getting_user_role');
      return null;
    }
  }

  /// Get dashboard summary for teacher
  Future<List<ClassSummary>> getDashboardSummary() async {
    final userId = supabaseService.currentUserId;
    if (userId == null) {
      throw AuthException(message: 'User tidak terautentikasi');
    }

    try {
      final response = await _client.rpc(
        RpcFunctions.getGuruDashboardSummary,
        params: {'p_guru_id': userId},
      );

      final summaries = (response as List)
          .map((item) => ClassSummary.fromJson(item as Map<String, dynamic>))
          .toList();

      return summaries;
    } on supabase.PostgrestException catch (e) {
      throw RepositoryException(
        message: 'Gagal mengambil data dashboard: ${e.message}',
        originalException: e,
      );
    }
  }

  /// Check if current session is valid
  bool get hasValidSession => supabaseService.isAuthenticated;

  /// Get current user ID
  String? get currentUserId => supabaseService.currentUserId;

  /// Update personal fields and return the row actually stored by the server.
  /// Omitted optional values preserve existing data; an explicit change to null
  /// clears the corresponding field. Empty strings are normalized to null.
  Future<Guru> updateProfile({
    required String nama,
    String? noHp,
    String? fotoUrl,
    bool changeNoHp = false,
    bool changeAvatar = false,
  }) async {
    final userId = supabaseService.currentUserId;
    if (userId == null) {
      throw AuthException(message: 'User tidak terautentikasi');
    }

    String? normalized(String? value) =>
        value == null || value.trim().isEmpty ? null : value.trim();
    final name = nama.trim();
    if (name.isEmpty) throw ValidationException(message: 'Nama wajib diisi.');
    final updates = <String, dynamic>{
      GuruColumns.nama: name,
      if (changeNoHp || noHp != null) GuruColumns.noHp: normalized(noHp),
    };
    try {
      if (changeAvatar || fotoUrl != null) {
        // Read the actual schema shape before writing. Installations may use
        // either legacy photo column or both. Never fall back to a partial save.
        final existing = await _client
            .from(DbTables.guru)
            .select()
            .eq(GuruColumns.id, userId)
            .maybeSingle();
        if (existing == null || existing[GuruColumns.id] != userId) {
          throw RepositoryException(message: 'Profil guru belum tersedia.');
        }
        final columns = [
          GuruColumns.fotoUrl,
          GuruColumns.avatarUrl,
        ].where(existing.containsKey).toList();
        if (columns.isEmpty) {
          throw RepositoryException(
            message: 'Kolom foto profil belum tersedia pada server.',
          );
        }
        for (final column in columns) {
          updates[column] = normalized(fotoUrl);
        }
      }
      if (currentUserId != userId) {
        throw AuthException(message: 'Sesi akun berubah.');
      }
      final saved = await _client
          .from(DbTables.guru)
          .update(updates)
          .eq(GuruColumns.id, userId)
          .select()
          .maybeSingle();
      if (currentUserId != userId ||
          saved == null ||
          saved[GuruColumns.id] != userId ||
          updates.entries.any(
            (entry) =>
                !saved.containsKey(entry.key) ||
                saved[entry.key] != entry.value,
          )) {
        throw RepositoryException(
          message:
              'Perubahan profil belum dapat dipastikan tersimpan. Muat ulang data.',
        );
      }
      return Guru.fromJson(saved);
    } on AppException {
      rethrow;
    } catch (error) {
      SafeLog.debug('auth_repository.profile_update_failed');
      throw RepositoryException(
        message: 'Gagal memperbarui profil. Periksa koneksi dan coba lagi.',
        originalException: error,
      );
    }
  }

  /// Upload avatar image to Supabase Storage
  Future<String?> uploadAvatar(dynamic file) async {
    final userId = supabaseService.currentUserId;
    if (userId == null) return null;

    try {
      final ext = file.path.split('.').last;
      final fileName =
          'avatar_${userId}_${DateTime.now().millisecondsSinceEpoch}.$ext';

      await _client.storage
          .from('avatars')
          .upload(
            '$userId/$fileName',
            file,
            fileOptions: const supabase.FileOptions(upsert: false),
          );
      return _client.storage.from('avatars').getPublicUrl('$userId/$fileName');
    } catch (e) {
      SafeLog.debug('auth_repository.authrepo_error_uploadavatar');
      throw RepositoryException(message: 'Gagal mengunggah foto profil: $e');
    }
  }

  /// Update teacher email in Supabase Auth and database table
  Future<void> updateEmail(String newEmail) async {
    final userId = supabaseService.currentUserId;
    if (userId == null) {
      throw AuthException(message: 'User tidak terautentikasi');
    }

    try {
      final attrs = supabase.UserAttributes(email: newEmail.trim());
      await _client.auth.updateUser(attrs);

      try {
        await _client
            .from(DbTables.guru)
            .update({
              GuruColumns.email: newEmail.trim(),
              GuruColumns.updatedAt: DateTime.now().toIso8601String(),
            })
            .eq(GuruColumns.id, userId);
      } catch (e) {
        SafeLog.debug(
          'auth_repository.authrepo_notice_could_not_update_email_column_in_guru_table',
        );
      }
    } on supabase.AuthException catch (e) {
      throw AuthException(
        message: 'Gagal memperbarui email: ${e.message}',
        originalException: e,
      );
    }
  }

  /// Update teacher password in Supabase Auth
  Future<void> updatePassword(String newPassword) async {
    try {
      final attrs = supabase.UserAttributes(password: newPassword);
      await _client.auth.updateUser(attrs);
    } on supabase.AuthException catch (e) {
      throw AuthException(
        message: 'Gagal mengubah password: ${e.message}',
        originalException: e,
      );
    }
  }
}
