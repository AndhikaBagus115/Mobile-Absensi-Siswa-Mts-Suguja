import 'dart:math';

import 'package:supabase_flutter/supabase_flutter.dart';

/// Request IDs identify one mutation across retries; they are not credentials.
abstract final class MutationRequest {
  static String newId() {
    final random = Random.secure();
    final bytes = List<int>.generate(16, (_) => random.nextInt(256));
    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;
    final hex = bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-'
        '${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}';
  }

  /// A SQL rejection rolls back the RPC. Network/proxy errors do not prove
  /// rollback and must retain the request ID and uploaded file for retry.
  static bool isDefiniteFailure(Object error) {
    if (error is! PostgrestException) return false;
    final code = error.code ?? '';
    return RegExp(r'^(22|23|40|42)[A-Z0-9]{3}$').hasMatch(code) ||
        code == 'P0001' ||
        const {'PGRST202', 'PGRST203', 'PGRST204', 'PGRST205'}.contains(code);
  }

  static String errorMessage(Object error, {required String fallback}) {
    if (error is! PostgrestException) return fallback;
    const messages = {
      'STUDENT_INACTIVE':
          'Siswa tidak aktif. Presensi atau surat baru tidak dapat dibuat.',
      'ATTENDANCE_CONFLICT':
          'Sudah ada presensi pada tanggal tersebut. Muat ulang data sebelum melanjutkan.',
      'LETTER_ALREADY_DECIDED':
          'Surat sudah diputuskan. Muat ulang daftar surat.',
      'VERSION_CONFLICT':
          'Data surat telah berubah. Muat ulang sebelum memutuskan.',
      'DATE_OUT_OF_RANGE': 'Tanggal berada di luar rentang yang diizinkan.',
      'INVALID_DATE_RANGE': 'Rentang tanggal surat tidak valid.',
      'DOCUMENT_REQUIRED': 'Lampiran wajib disertakan untuk surat sakit.',
      'DOCUMENT_NOT_FOUND':
          'Lampiran belum tersedia. Pilih dan unggah kembali lampiran.',
      'SCHEDULE_UNAVAILABLE':
          'Jadwal kelas belum tersedia. Hubungi admin sekolah.',
      'REQUEST_CONFLICT':
          'Permintaan telah berubah. Muat ulang sebelum mencoba lagi.',
    };
    if (messages.containsKey(error.message)) return messages[error.message]!;
    if (error.code == '42501') {
      return 'Akun ini tidak memiliki izin untuk mengubah data tersebut.';
    }
    if (error.code == 'PGRST202' || error.code == '42883') {
      return 'Layanan belum diperbarui. Hubungi admin sekolah.';
    }
    return fallback;
  }
}
