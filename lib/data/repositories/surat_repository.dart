import 'dart:convert';
import 'dart:io';

import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/constants.dart';
import '../../core/exceptions.dart';
import '../../core/mutation_request.dart';
import '../models/surat.dart';
import '../services/onesignal_service.dart';
import '../services/private_document_service.dart';
import '../services/supabase_service.dart';

/// Letter workflow is persisted by versioned server transactions. Attendance
/// never supplies a decision, and the client never writes attendance on review.
class SuratRepository {
  SuratRepository({SupabaseClient? client, PrivateDocumentService? documents})
    : _client = client ?? supabaseService.client,
      _documents = documents ?? PrivateDocumentService(client: client);

  final SupabaseClient _client;
  final PrivateDocumentService _documents;
  final _submissions = <String, _SubmissionIntent>{};
  final _decisions = <String, String>{};
  String? _cacheOwner;
  PushDispatchStatus lastPushStatus = PushDispatchStatus.unavailable;

  String _owner() {
    final session = _client.auth.currentSession;
    if (session == null || session.isExpired) {
      throw RepositoryException(
        message: 'Silakan masuk kembali untuk mengubah surat.',
      );
    }
    if (_cacheOwner != session.user.id) {
      _submissions.clear();
      _decisions.clear();
      _cacheOwner = session.user.id;
    }
    return session.user.id;
  }

  void _checkOwner(String owner) {
    if (_client.auth.currentUser?.id != owner) {
      throw RepositoryException(
        message: 'Sesi akun berubah. Masuk kembali sebelum melanjutkan.',
      );
    }
  }

  Future<SuratPengajuan> submitPengajuanSurat({
    required int siswaId,
    required String jenis,
    required DateTime tanggalMulai,
    DateTime? tanggalSelesai,
    required String keterangan,
    File? file,
    String? requestId,
  }) async {
    final owner = _owner();
    final start = DateTime.utc(
      tanggalMulai.year,
      tanggalMulai.month,
      tanggalMulai.day,
    );
    final endValue = tanggalSelesai ?? tanggalMulai;
    final end = DateTime.utc(endValue.year, endValue.month, endValue.day);
    final normalizedKind = jenis.trim().toLowerCase();
    final reason = keterangan.trim();
    if (siswaId <= 0 ||
        !{'izin', 'sakit'}.contains(normalizedKind) ||
        reason.isEmpty) {
      throw ValidationException(
        message: 'Lengkapi siswa, jenis, dan alasan pengajuan surat.',
      );
    }
    if (end.isBefore(start) || end.difference(start).inDays >= 31) {
      throw ValidationException(
        message: 'Rentang tanggal surat tidak valid atau melebihi 31 hari.',
      );
    }
    if (normalizedKind == 'sakit' && file == null) {
      throw ValidationException(
        message: 'Lampiran wajib disertakan untuk surat sakit.',
      );
    }
    final firstDate = start.toIso8601String().split('T').first;
    final lastDate = end.toIso8601String().split('T').first;
    final fileStat = file == null ? null : await file.stat();
    _checkOwner(owner);
    final signature = jsonEncode([
      owner,
      requestId,
      siswaId,
      normalizedKind,
      firstDate,
      lastDate,
      reason,
      file?.path,
      fileStat?.size,
      fileStat?.modified.toUtc().toIso8601String(),
    ]);
    final intent = _submissions.putIfAbsent(
      signature,
      () => _SubmissionIntent(requestId ?? MutationRequest.newId()),
    );
    final running = intent.inFlight;
    if (running != null) return running;
    final operation = _submit(
      intent: intent,
      owner: owner,
      signature: signature,
      siswaId: siswaId,
      kind: normalizedKind,
      start: firstDate,
      end: lastDate,
      reason: reason,
      file: file,
    );
    intent.inFlight = operation;
    try {
      return await operation;
    } finally {
      intent.inFlight = null;
    }
  }

  Future<SuratPengajuan> _submit({
    required _SubmissionIntent intent,
    required String owner,
    required String signature,
    required int siswaId,
    required String kind,
    required String start,
    required String end,
    required String reason,
    File? file,
  }) async {
    try {
      if (file != null && intent.filePath == null) {
        intent.filePath = await _documents.upload(file: file, siswaId: siswaId);
      }
      _checkOwner(owner);
      final response = await _client.rpc(
        'siab_submit_letter',
        params: {
          'p_siswa_id': siswaId,
          'p_jenis': kind,
          'p_tanggal_mulai': start,
          'p_tanggal_selesai': end,
          'p_keterangan': reason,
          'p_file_path': intent.filePath,
          'p_request_id': intent.requestId,
        },
      );
      _checkOwner(owner);
      final stored = _storedLetter(response);
      if (stored.siswaId != siswaId ||
          stored.jenis != kind ||
          stored.tanggal != start ||
          (stored.tanggalSelesai ?? stored.tanggal) != end ||
          stored.keterangan != reason ||
          stored.fileUrl != intent.filePath) {
        throw RepositoryException(
          message:
              'Hasil pengajuan belum dapat dipastikan. Periksa riwayat atau coba lagi tanpa mengubah isian.',
        );
      }
      _submissions.remove(signature);
      return stored;
    } catch (error) {
      if (MutationRequest.isDefiniteFailure(error)) {
        _submissions.remove(signature);
        if (intent.filePath != null) {
          await _documents.removeUnreferenced(intent.filePath!);
        }
      }
      if (error is AppException) rethrow;
      throw RepositoryException(
        message: MutationRequest.errorMessage(
          error,
          fallback:
              'Hasil pengajuan belum dapat dipastikan. Periksa riwayat atau coba lagi dengan data yang sama.',
        ),
        originalException: error,
      );
    }
  }

  static const int letterPageSize = 40;
  static const _letterColumns =
      'id,siswa_id,jenis,tanggal,tanggal_selesai,keterangan,file_url,status,catatan_guru,version,reviewed_by,reviewed_at,created_at';

  Future<List<SuratPengajuan>> getRiwayatSuratBySiswa(
    int siswaId, {
    int? pageSize,
    SuratPengajuan? before,
  }) async {
    try {
      final query = _client
          .from(DbTables.surat)
          .select(
            '$_letterColumns, siswa:siswa_id(nama, nis, kelas_id, kelas:kelas_id(nama_kelas))',
          )
          .eq('siswa_id', siswaId);
      return await _readPage(query, pageSize: pageSize, before: before);
    } catch (error) {
      throw RepositoryException(
        message: 'Riwayat surat belum dapat dimuat. Silakan coba lagi.',
        originalException: error,
      );
    }
  }

  Future<List<SuratPengajuan>> getDaftarPengajuanGuru({
    int? kelasId,
    String? statusFilter,
    int? pageSize,
    SuratPengajuan? before,
  }) async {
    try {
      var query = _client
          .from(DbTables.surat)
          .select(
            '$_letterColumns, siswa!inner(id, nama, nis, kelas_id, kelas:kelas_id(id, nama_kelas))',
          );
      if (kelasId != null) query = query.eq('siswa.kelas_id', kelasId);
      if (statusFilter != null &&
          statusFilter.isNotEmpty &&
          statusFilter != 'semua') {
        query = query.eq('status', statusFilter.toLowerCase());
      }
      return await _readPage(query, pageSize: pageSize, before: before);
    } catch (error) {
      throw RepositoryException(
        message: 'Daftar surat belum dapat dimuat. Silakan coba lagi.',
        originalException: error,
      );
    }
  }

  /// Stable date/ID ordering avoids skipping rows when new letters arrive.
  /// One extra row lets callers determine whether another page exists.
  Future<List<SuratPengajuan>> _readPage(
    PostgrestFilterBuilder<PostgrestList> query, {
    int? pageSize,
    SuratPengajuan? before,
  }) async {
    if (pageSize != null && (pageSize < 1 || pageSize > 100)) {
      throw ArgumentError('Invalid letter page size');
    }
    if (before != null) {
      final date = before.tanggal;
      if (before.id <= 0 ||
          !RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(date) ||
          DateTime.tryParse(date) == null) {
        throw const FormatException('Invalid letter cursor');
      }
      query = query.or(
        'tanggal.lt.$date,and(tanggal.eq.$date,id.lt.${before.id})',
      );
    }
    var ordered = query
        .order('tanggal', ascending: false)
        .order('id', ascending: false);
    if (pageSize != null) ordered = ordered.limit(pageSize + 1);
    final rows = await ordered;
    return rows.map(SuratPengajuan.fromJson).toList();
  }

  Future<bool> approvePengajuan({
    required SuratPengajuan surat,
    String? catatanGuru,
    String? requestId,
  }) => _decide(
    surat: surat,
    status: SuratStatus.disetujui,
    note: catatanGuru?.trim(),
    requestId: requestId,
  );

  Future<bool> rejectPengajuan({
    required SuratPengajuan surat,
    required String alasan,
    String? requestId,
  }) async {
    if (alasan.trim().isEmpty) {
      throw ValidationException(message: 'Alasan penolakan wajib diisi.');
    }
    return _decide(
      surat: surat,
      status: SuratStatus.ditolak,
      note: alasan.trim(),
      requestId: requestId,
    );
  }

  Future<bool> _decide({
    required SuratPengajuan surat,
    required SuratStatus status,
    String? note,
    String? requestId,
  }) async {
    final owner = _owner();
    if (surat.id <= 0 || surat.version < 1) {
      throw RepositoryException(
        message:
            'Versi surat belum tersedia. Muat ulang daftar sebelum memutuskan.',
      );
    }
    final signature = jsonEncode([
      owner,
      requestId,
      surat.id,
      surat.version,
      status.value,
      note,
    ]);
    final id = _decisions.putIfAbsent(
      signature,
      () => requestId ?? MutationRequest.newId(),
    );
    try {
      final response = await _client.rpc(
        'siab_decide_letter',
        params: {
          'p_surat_id': surat.id,
          'p_decision': status.value,
          'p_catatan': note,
          'p_expected_version': surat.version,
          'p_request_id': id,
        },
      );
      _checkOwner(owner);
      final stored = _storedLetter(response);
      if (stored.id != surat.id ||
          stored.status != status ||
          stored.version <= surat.version ||
          stored.reviewedBy == null ||
          stored.reviewedAt == null) {
        throw RepositoryException(
          message:
              'Keputusan belum dapat dipastikan tersimpan. Muat ulang daftar atau coba lagi.',
        );
      }
      _decisions.remove(signature);
      // Notification delivery is separate from the committed transaction.
      lastPushStatus = await OneSignalService.requestEventDelivery(
        eventType: 'letter_decision',
        recordId: stored.id,
      );
      return true;
    } catch (error) {
      if (MutationRequest.isDefiniteFailure(error)) {
        _decisions.remove(signature);
      }
      if (error is AppException) rethrow;
      throw RepositoryException(
        message: MutationRequest.errorMessage(
          error,
          fallback:
              'Keputusan belum dapat dipastikan tersimpan. Muat ulang daftar atau coba lagi.',
        ),
        originalException: error,
      );
    }
  }

  SuratPengajuan _storedLetter(dynamic response) {
    if (response is! Map) {
      throw RepositoryException(
        message:
            'Hasil penyimpanan surat belum dapat dipastikan. Muat ulang data.',
      );
    }
    final map = Map<String, dynamic>.from(response);
    final stored = SuratPengajuan.fromJson(map);
    if (stored.id <= 0 ||
        stored.siswaId <= 0 ||
        stored.version < 1 ||
        !SuratStatus.values.any((status) => status.value == map['status'])) {
      throw RepositoryException(
        message:
            'Hasil penyimpanan surat belum dapat dipastikan. Muat ulang data.',
      );
    }
    return stored;
  }

  Future<String?> uploadSuratFile({
    required File file,
    required int siswaId,
    required String tanggalStr,
  }) => _documents.upload(file: file, siswaId: siswaId);

  Future<int> getPendingSuratCount({int? kelasId}) async {
    try {
      final count = await _client.rpc(
        'siab_pending_surat_count',
        params: {'p_kelas_id': kelasId},
      );
      if (count is! int || count < 0) {
        throw const FormatException('Invalid pending letter count');
      }
      return count;
    } catch (error) {
      throw RepositoryException(
        message: 'Jumlah surat menunggu belum dapat dimuat.',
        originalException: error,
      );
    }
  }
}

class _SubmissionIntent {
  _SubmissionIntent(this.requestId);
  final String requestId;
  String? filePath;
  Future<SuratPengajuan>? inFlight;
}
