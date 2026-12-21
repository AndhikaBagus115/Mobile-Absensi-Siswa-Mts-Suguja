import '../../core/safe_log.dart';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:image_picker/image_picker.dart';
import 'package:intl/intl.dart';

import '../../core/constants.dart';
import '../../data/repositories/repositories.dart';
import '../../data/services/onesignal_service.dart';

/// Logic class for Edit Siswa screen using ChangeNotifier
class EditSiswaLogic extends ChangeNotifier {
  final AbsensiRepository _absensiRepository = AbsensiRepository();
  final ImagePicker _picker = ImagePicker();

  bool isLoading = false;
  String? lastError;
  File? selectedFile;

  /// Fetch existing keterangan from database for initial load
  Future<String?> fetchInitialKeterangan({
    required int siswaId,
    required DateTime tanggal,
  }) async {
    try {
      final absensi = await _absensiRepository.getAbsensiByDate(
        siswaId: siswaId,
        tanggal: tanggal,
      );
      return absensi?.keterangan;
    } catch (e) {
      SafeLog.debug('edit_siswa_logic.error_fetchinitialketerangan');
      return null;
    }
  }

  /// Pick image from camera or gallery
  Future<void> pickImage(ImageSource source) async {
    try {
      final XFile? picked = await _picker.pickImage(
        source: source,
        imageQuality: 70,
        maxWidth: 1024,
      );

      if (picked != null) {
        selectedFile = File(picked.path);
        notifyListeners();
      }
    } catch (e) {
      SafeLog.debug('edit_siswa_logic.error_pick_image');
    }
  }

  /// Clear selected file
  void clearSelectedFile() {
    selectedFile = null;
    notifyListeners();
  }

  /// Submit attendance update
  Future<bool> submitAbsensi({
    required int siswaId,
    required DateTime tanggal,
    required String status,
    String? keterangan,
    String? namaSiswa,
    String? oldSuratUrl,
  }) async {
    if (isLoading) return false;
    isLoading = true;
    lastError = null;
    notifyListeners();

    try {
      final attendanceStatus = AttendanceStatus.fromValue(status);

      // Upload and commit the document plus attendance through one server transaction.
      final absensiSuccess = await _absensiRepository.upsertAbsensi(
        siswaId: siswaId,
        tanggal: tanggal,
        status: attendanceStatus,
        keterangan: keterangan,
        file: attendanceStatus.requiresDocument ? selectedFile : null,
      );

      if (!absensiSuccess) {
        lastError = _absensiRepository.lastError;
        return false;
      }

      // Request push only after the stored mutation has been acknowledged.
      if (namaSiswa != null && namaSiswa.isNotEmpty) {
        try {
          final tglStr = DateFormat('yyyy-MM-dd').format(tanggal);
          await OneSignalService.sendAbsensiStatusUpdateNotification(
            siswaId: siswaId,
            namaSiswa: namaSiswa,
            status: attendanceStatus.value,
            tanggal: tglStr,
            keterangan: keterangan,
          );
        } catch (e) {
          SafeLog.debug('edit_siswa_logic.error_sending_status_notification');
        }
      }

      return true;
    } catch (e) {
      lastError = 'Penyimpanan belum dapat dipastikan. Silakan coba lagi.';
      SafeLog.debug('edit_siswa_logic.error_submit');
      return false;
    } finally {
      isLoading = false;
      notifyListeners();
    }
  }
}
