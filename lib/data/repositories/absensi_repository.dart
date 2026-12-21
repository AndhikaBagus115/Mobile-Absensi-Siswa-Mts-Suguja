import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:intl/intl.dart';
import 'package:supabase_flutter/supabase_flutter.dart' as supabase;

import '../../core/constants.dart';
import '../../core/exceptions.dart';
import '../../core/mutation_request.dart';
import '../../core/safe_log.dart';
import '../models/models.dart';
import '../services/private_document_service.dart';
import '../services/supabase_service.dart';

/// Attendance decisions, timestamps and audit actors belong to the server.
class AbsensiRepository {
  AbsensiRepository({supabase.SupabaseClient? client})
    : _client = client ?? supabaseService.client;

  final supabase.SupabaseClient _client;
  final _pendingScans = <String, String>{};
  final _pendingRecords = <String, _PendingAttendance>{};
  String? _cacheOwner;
  String? lastError;

  Future<Absensi?> getAbsensiByDate({
    required int siswaId,
    required DateTime tanggal,
  }) async {
    try {
      final response = await _client
          .from(DbTables.absensi)
          .select()
          .eq(AbsensiColumns.siswaId, siswaId)
          .eq(AbsensiColumns.tanggal, DateFormat('yyyy-MM-dd').format(tanggal))
          .maybeSingle();
      return response == null ? null : Absensi.fromJson(response);
    } on supabase.PostgrestException catch (error) {
      throw RepositoryException(
        message: 'Data presensi belum dapat dimuat. Silakan coba lagi.',
        originalException: error,
      );
    }
  }

  String _verifiedCacheOwner() {
    final session = _client.auth.currentSession;
    if (session == null || session.isExpired) {
      throw AttendanceException(
        message: 'Silakan masuk kembali untuk mencatat presensi.',
      );
    }
    final owner = session.user.id;
    if (_cacheOwner != owner) {
      _pendingScans.clear();
      _pendingRecords.clear();
      _cacheOwner = owner;
    }
    return owner;
  }

  /// One request ID survives an uncertain response so retry cannot become checkout.
  /// Legacy display arguments never control authorization, status or timing.
  Future<AbsensiResult> processCheckIn({
    required int siswaId,
    String? nis,
    required String namaSiswa,
    required int? kelasId,
    String? requestId,
  }) async {
    final owner = _verifiedCacheOwner();
    final key = '$owner:$siswaId';
    final id = _pendingScans.putIfAbsent(
      key,
      () => requestId ?? MutationRequest.newId(),
    );
    try {
      final response = await _client.rpc(
        'siab_scan_attendance',
        params: {'p_siswa_id': siswaId, 'p_request_id': id},
      );
      if (_client.auth.currentUser?.id != owner) {
        throw StateError('Account changed during attendance request.');
      }
      final result = AbsensiResult.fromServer(response);
      _pendingScans.remove(key);
      return result;
    } catch (error) {
      if (MutationRequest.isDefiniteFailure(error)) _pendingScans.remove(key);
      SafeLog.debug('attendance.scan_failed');
      throw AttendanceException(
        message: MutationRequest.errorMessage(
          error,
          fallback: 'Presensi belum dapat dipastikan. Silakan scan kembali.',
        ),
      );
    }
  }

  /// Upload first, then commit attendance and an optional teacher document in one RPC.
  /// The legacy actor/time-clearing arguments are ignored; the server sets them.
  Future<bool> upsertAbsensi({
    required int siswaId,
    required DateTime tanggal,
    required AttendanceStatus status,
    String? keterangan,
    bool clearWaktuMasuk = false,
    String? updatedBy,
    File? file,
    String? requestId,
  }) async =>
      (await recordAttendance(
        siswaId: siswaId,
        tanggal: tanggal,
        status: status,
        keterangan: keterangan,
        file: file,
        requestId: requestId,
      )) !=
      null;

  /// Return the confirmed record identity for a follow-up delivery request.
  Future<int?> recordAttendance({
    required int siswaId,
    required DateTime tanggal,
    required AttendanceStatus status,
    String? keterangan,
    File? file,
    String? requestId,
  }) async {
    lastError = null;
    String? key;
    _PendingAttendance? pending;
    Completer<int?>? operation;
    try {
      final owner = _verifiedCacheOwner();
      final date = DateFormat('yyyy-MM-dd').format(tanggal);
      final note = keterangan?.trim();
      if (file != null && !status.requiresDocument) {
        throw ValidationException(
          message: 'Lampiran hanya untuk status izin atau sakit.',
        );
      }
      final metadata = file == null ? null : await file.stat();
      key = jsonEncode([
        owner,
        requestId,
        siswaId,
        date,
        status.value,
        note?.isEmpty == true ? null : note,
        file?.path,
        metadata?.size,
        metadata?.modified.toUtc().toIso8601String(),
      ]);
      pending = _pendingRecords.putIfAbsent(
        key,
        () => _PendingAttendance(requestId ?? MutationRequest.newId()),
      );
      final running = pending.inFlight;
      if (running != null) return await running;
      operation = Completer<int?>();
      pending.inFlight = operation.future;
      if (file != null && pending.documentPath == null) {
        pending.documentPath = await PrivateDocumentService(
          client: _client,
        ).upload(file: file, siswaId: siswaId);
      }
      if (_client.auth.currentUser?.id != owner) {
        throw StateError('Account changed during attendance request.');
      }
      final response = await _client.rpc(
        'siab_record_attendance',
        params: {
          'p_siswa_id': siswaId,
          'p_tanggal': date,
          'p_status': status.value,
          'p_keterangan': note?.isEmpty == true ? null : note,
          'p_file_path': pending.documentPath,
          'p_request_id': pending.requestId,
        },
      );
      if (_client.auth.currentUser?.id != owner ||
          response is! Map ||
          response['success'] != true ||
          response['attendance_id'] is! int ||
          (response['attendance_id'] as int) <= 0 ||
          response['status'] != status.value ||
          AbsensiResult.serverTimestamp(response['recorded_at']) == null) {
        throw const FormatException('Attendance result is not confirmed.');
      }
      _pendingRecords.remove(key);
      final attendanceId = response['attendance_id'] as int;
      operation.complete(attendanceId);
      return attendanceId;
    } catch (error) {
      if (MutationRequest.isDefiniteFailure(error)) {
        if (key != null) _pendingRecords.remove(key);
        if (pending?.documentPath != null) {
          await PrivateDocumentService(
            client: _client,
          ).removeUnreferenced(pending!.documentPath!);
        }
      }
      lastError = error is AppException
          ? error.message
          : MutationRequest.errorMessage(
              error,
              fallback:
                  'Penyimpanan belum dapat dipastikan. Silakan coba lagi.',
            );
      SafeLog.debug('attendance.manual_update_failed');
      operation?.complete(null);
      return null;
    } finally {
      if (operation != null) pending?.inFlight = null;
    }
  }

  Future<String?> uploadSuratKeterangan({
    required int siswaId,
    required DateTime tanggal,
    required File file,
  }) => PrivateDocumentService(
    client: _client,
  ).upload(file: file, siswaId: siswaId);
}

class _PendingAttendance {
  _PendingAttendance(this.requestId);
  final String requestId;
  String? documentPath;
  Future<int?>? inFlight;
}
