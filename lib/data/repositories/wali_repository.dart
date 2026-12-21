import '../../core/safe_log.dart';
import '../../core/school_clock.dart';
import 'package:supabase_flutter/supabase_flutter.dart' hide AuthException;

import '../../core/constants.dart';
import '../../core/exceptions.dart';
import '../models/models.dart';
import '../services/supabase_service.dart';
import '../services/wali_storage_service.dart';

/// Repository for Wali Murid (Parent Portal) data access
class WaliRepository {
  final SupabaseClient _client = supabaseService.client;

  /// The server derives the parent account from auth.uid(); no caller user ID.
  Future<List<ChildProfile>> getLinkedChildren() async {
    if (!supabaseService.isAuthenticated) {
      throw AuthException(message: 'Silakan masuk dengan OTP terlebih dahulu.');
    }
    try {
      final rows = await _client.rpc('siab_my_children') as List;
      return rows
          .map(
            (row) =>
                ChildProfile.fromJson(Map<String, dynamic>.from(row as Map)),
          )
          .toList();
    } on PostgrestException catch (error) {
      throw RepositoryException(
        message: 'Akses anak belum tersedia. Hubungi admin sekolah.',
        originalException: error,
      );
    }
  }

  /// NIS selects an already linked child; it never creates authentication.
  Future<ChildProfile> findLinkedChildByNis({required String nis}) async {
    final children = await getLinkedChildren();
    for (final child in children) {
      if (child.nis == nis.trim()) return child;
    }
    throw ValidationException(
      message: 'Anak belum ditautkan ke akun ini. Hubungi admin sekolah.',
    );
  }

  Future<ChildProfile?> getChildProfileById(int siswaId) async {
    final children = await getLinkedChildren();
    for (final child in children) {
      if (child.id == siswaId) return child;
    }
    return null;
  }

  /// Only a successful empty response means the student has no record that day.
  Future<TodayAttendance> getTodayAttendance(
    int siswaId, {
    int? kelasId,
    DateTime? date,
  }) async {
    final selectedDate = date ?? SchoolClock.date();
    final day = SchoolClock.key(selectedDate);
    try {
      final response = await _client
          .from(DbTables.absensi)
          .select(
            'id,siswa_id,tanggal,status,waktu_masuk,waktu_pulang,keterangan,is_late,late_minutes,late_estimated,source',
          )
          .eq(AbsensiColumns.siswaId, siswaId)
          .eq(AbsensiColumns.tanggal, day)
          .maybeSingle();
      final fetched = DateTime.now().toUtc();
      if (response == null) {
        return TodayAttendance.empty(
          siswaId,
          date: selectedDate,
          fetchedAt: fetched,
        );
      }
      if (response['siswa_id'] != siswaId ||
          response['tanggal'] != day ||
          !AttendanceStatus.values.any(
            (status) => status.value == response['status'],
          )) {
        throw const FormatException('Mismatched attendance record');
      }
      return TodayAttendance.fromJson({
        ...response,
        'fetched_at': fetched.toIso8601String(),
      });
    } catch (_) {
      SafeLog.debug('wali_repository.today_unavailable');
      throw RepositoryException(
        message: 'Presensi hari ini belum dapat dimuat.',
      );
    }
  }

  /// Count arrivals separately from checkout, using the stored classification.
  Future<MonthlyAttendanceStats> getMonthlyAttendanceStats({
    required int siswaId,
    required int month,
    required int year,
  }) async {
    if (month < 1 || month > 12) throw ArgumentError('Invalid month');
    final start = DateTime.utc(year, month);
    final end = DateTime.utc(year, month + 1, 0);
    try {
      final records = await _client
          .from(DbTables.absensi)
          .select('siswa_id,status,tanggal,is_late,late_minutes,late_estimated')
          .eq(AbsensiColumns.siswaId, siswaId)
          .gte(AbsensiColumns.tanggal, SchoolClock.key(start))
          .lte(AbsensiColumns.tanggal, SchoolClock.key(end));
      final counts = <AttendanceStatus, int>{};
      final weeks = List.generate((end.day + 6) ~/ 7, (_) => [0, 0]);
      final seen = <String>{};
      int estimated = 0;
      int unknown = 0;
      for (final item in records) {
        final rawDate = item['tanggal'] as String;
        final day = DateTime.parse(rawDate);
        final statuses = AttendanceStatus.values.where(
          (status) => status.value == item['status'],
        );
        if (item['siswa_id'] != siswaId ||
            day.month != month ||
            day.year != year ||
            !seen.add(rawDate) ||
            statuses.isEmpty) {
          throw const FormatException('Mismatched monthly attendance record');
        }
        final status = statuses.first;
        final present = status.isPresent || status.isLate;
        final late = present && (item['is_late'] == true || status.isLate);
        final category = present
            ? (late ? AttendanceStatus.terlambat : AttendanceStatus.hadir)
            : status;
        counts.update(category, (count) => count + 1, ifAbsent: () => 1);
        if (present && item['late_estimated'] == true) estimated++;
        if (status == AttendanceStatus.pulang && item['is_late'] == null) {
          unknown++;
        }
        final week = weeks[(day.day - 1) ~/ 7];
        week[1]++;
        if (present) week[0]++;
      }
      final now = SchoolClock.date();
      final maxDay = start.isAfter(now)
          ? 0
          : (end.isAfter(now) ? now.day : end.day);
      final schoolDays = List.generate(
        maxDay,
        (i) => DateTime.utc(year, month, i + 1),
      ).where((d) => d.weekday != DateTime.sunday).length;
      return MonthlyAttendanceStats(
        totalHariSekolah: schoolDays,
        totalHadir: counts[AttendanceStatus.hadir] ?? 0,
        totalTerlambat: counts[AttendanceStatus.terlambat] ?? 0,
        totalSakit: counts[AttendanceStatus.sakit] ?? 0,
        totalIzin: counts[AttendanceStatus.izin] ?? 0,
        totalAlfa: counts[AttendanceStatus.alfa] ?? 0,
        bulan: month,
        tahun: year,
        fetchedAt: DateTime.now().toUtc(),
        estimatedDays: estimated,
        unknownArrivalDays: unknown,
        weeklyTrend: [
          for (var i = 0; i < weeks.length; i++)
            AttendanceChartPoint(
              label: 'Mgg ${i + 1}',
              percentage: weeks[i][1] == 0
                  ? 0
                  : weeks[i][0] / weeks[i][1] * 100,
              hadir: weeks[i][0],
              totalHari: weeks[i][1],
            ),
        ],
      );
    } catch (_) {
      SafeLog.debug('wali_repository.monthly_unavailable');
      throw RepositoryException(message: 'Rekap kehadiran belum dapat dimuat.');
    }
  }

  /// Get student's monthly attendance history
  Future<List<Absensi>> getAttendanceHistory({
    required int siswaId,
    required int month,
    required int year,
  }) async {
    try {
      final monthStr = month.toString().padLeft(2, '0');
      final daysInMonth = DateTime(year, month + 1, 0).day;
      final startDate = '$year-$monthStr-01';
      final endDate =
          '$year-$monthStr-${daysInMonth.toString().padLeft(2, '0')}';

      final response = await _client
          .from(DbTables.absensi)
          .select()
          .eq(AbsensiColumns.siswaId, siswaId)
          .gte(AbsensiColumns.tanggal, startDate)
          .lte(AbsensiColumns.tanggal, endDate)
          .order(AbsensiColumns.tanggal, ascending: false);

      return (response as List).map((json) => Absensi.fromJson(json)).toList();
    } on PostgrestException {
      SafeLog.debug('wali_repository.walirepo_error_fetching_history');
      throw RepositoryException(
        message: 'Riwayat presensi belum dapat dimuat.',
      );
    }
  }

  /// Get committed attendance/letter events, announcements and local broadcasts.
  Future<List<WaliNotificationItem>> getNotificationsForChild(
    ChildProfile child,
  ) async {
    final readIds = await waliStorageService.getReadNotificationIds();
    final List<WaliNotificationItem> items = [];
    final Set<String> processedIds = {};

    // The server verifies the currently signed-in parent's relationship to the
    // selected child. It returns events independently of push delivery success.
    try {
      final events = await _client.rpc(
        'siab_child_push_inbox',
        params: {'p_siswa_id': child.id},
      );
      if (events is! List) {
        throw const FormatException('Invalid notification inbox');
      }
      for (final event in events) {
        if (event is! Map ||
            event['siswa_id'] != child.id ||
            !{'attendance', 'letter_decision'}.contains(event['event_type']) ||
            event['event_id'] is! String ||
            !RegExp(r'^[a-f0-9-]{36}$').hasMatch(event['event_id'] as String)) {
          throw const FormatException('Invalid notification event');
        }
        final timestamp = DateTime.parse(event['created_at'] as String);
        final id = 'event_${event['event_id']}';
        if (!processedIds.add(id)) continue;
        final letter = event['event_type'] == 'letter_decision';
        items.add(
          WaliNotificationItem(
            id: id,
            title: letter ? 'Keputusan surat tersedia' : 'Presensi diperbarui',
            message: letter
                ? 'Buka riwayat pengajuan untuk melihat keputusan guru.'
                : 'Buka dasbor ananda untuk melihat informasi presensi terbaru.',
            timestamp: timestamp,
            type: letter ? 'surat' : 'absensi',
            isRead: readIds.contains(id),
            author: 'Sekolah',
          ),
        );
      }
    } catch (_) {
      throw RepositoryException(
        message: 'Notifikasi belum dapat dimuat. Silakan coba lagi.',
      );
    }

    // 1. Fetch announcements from Supabase 'pengumuman' table
    try {
      List<dynamic>? response;
      try {
        response = await _client
            .from(DbTables.pengumuman)
            .select()
            .order('created_at', ascending: false);
      } catch (_) {
        try {
          // Fallback if created_at column is not present or named differently
          response = await _client.from(DbTables.pengumuman).select();
        } catch (e) {
          SafeLog.debug('wali_repository.walirepo_info_query_tabel_pengumuman');
        }
      }

      if (response != null && response.isNotEmpty) {
        for (final row in response) {
          final map = row as Map<String, dynamic>;

          // Target Role Filter (e.g. 'all', 'wali_murid', 'semua', 'umum')
          final targetRole =
              (map['target_role'] ?? map['target'] ?? map['role'])
                  ?.toString()
                  .toLowerCase();
          if (targetRole != null &&
              targetRole.isNotEmpty &&
              targetRole != 'all' &&
              targetRole != 'semua' &&
              targetRole != 'wali' &&
              targetRole != 'wali_murid' &&
              targetRole != 'umum') {
            if (targetRole.contains('guru') || targetRole.contains('admin')) {
              continue; // Announcement is only for teachers / admins
            }
          }

          // Target Class Filter
          final rawKelasId = map['kelas_id'] ?? map['id_kelas'];
          if (rawKelasId != null && child.kelasId != null) {
            final parsedKelasId = int.tryParse(rawKelasId.toString());
            if (parsedKelasId != null && parsedKelasId != child.kelasId) {
              continue; // Announcement is targeted to a different class
            }
          }

          // Target Student (Siswa) Filter
          final rawSiswaId =
              map['siswa_id'] ??
              map['target_siswa_id'] ??
              map['id_siswa'] ??
              map['student_id'];
          if (rawSiswaId != null) {
            final parsedSiswaId = int.tryParse(rawSiswaId.toString());
            if (parsedSiswaId != null && parsedSiswaId != child.id) {
              continue; // Announcement is targeted to a different student
            }
          }

          final rawNis = map['nis'] ?? map['student_nis'];
          if (rawNis != null && rawNis.toString().trim().isNotEmpty) {
            if (rawNis.toString().trim() != child.nis.trim()) {
              continue; // Announcement is targeted to a different NIS
            }
          }

          final id =
              (map['id'] ?? map['uuid'] ?? map['pengumuman_id'])?.toString() ??
              'pengumuman_${map.hashCode}';
          final title =
              (map['judul'] ??
                      map['title'] ??
                      map['subjek'] ??
                      map['nama'] ??
                      'Pengumuman Sekolah')
                  .toString();
          final message =
              (map['isi'] ??
                      map['konten'] ??
                      map['pesan'] ??
                      map['deskripsi'] ??
                      map['keterangan'] ??
                      map['content'] ??
                      '')
                  .toString();
          final rawTime =
              map['created_at'] ??
              map['tanggal'] ??
              map['tgl'] ??
              map['waktu'] ??
              map['updated_at'];
          final timestamp = rawTime != null
              ? (DateTime.tryParse(rawTime.toString()) ?? DateTime.now())
              : DateTime.now();
          final author =
              (map['penulis'] ??
                      map['author'] ??
                      map['created_by'] ??
                      map['nama_guru'] ??
                      map['sender'])
                  ?.toString();
          final category = (map['kategori'] ?? map['tipe'] ?? map['category'])
              ?.toString();

          processedIds.add(id);
          items.add(
            WaliNotificationItem(
              id: id,
              title: title,
              message: message,
              timestamp: timestamp,
              type: 'pengumuman',
              isRead: readIds.contains(id),
              author: author,
              category: category,
              data: map,
            ),
          );
        }
      }
    } catch (e) {
      SafeLog.debug('wali_repository.walirepo_error_fetching_pengumuman');
    }

    // 2. Merge local push notifications received via OneSignal (inbox) - FILTERED BY CHILD
    try {
      final localPushItems = await waliStorageService
          .getLocalInAppNotifications();
      for (final localItem in localPushItems) {
        if ({
          'siab_event',
          'absensi',
          'absensi_status_update',
          'surat',
        }.contains(localItem.type)) {
          continue;
        }
        if (processedIds.contains(localItem.id)) continue;

        // Check if this push notification was targeted to a specific child
        final notifData = localItem.data ?? {};
        final rawNotifSiswaId =
            notifData['siswa_id'] ??
            notifData['student_id'] ??
            notifData['id_siswa'];
        if (rawNotifSiswaId != null) {
          final parsedId = int.tryParse(rawNotifSiswaId.toString());
          if (parsedId != null && parsedId != child.id) {
            continue; // Push notification belongs to a different child
          }
        }

        final rawNotifNis = notifData['nis'] ?? notifData['student_nis'];
        if (rawNotifNis != null && rawNotifNis.toString().trim().isNotEmpty) {
          if (rawNotifNis.toString().trim() != child.nis.trim()) {
            continue; // Push notification belongs to a different NIS
          }
        }

        final rawNotifKelasId =
            notifData['kelas_id'] ?? notifData['student_class'];
        if (rawNotifKelasId != null && child.kelasId != null) {
          final parsedKId = int.tryParse(rawNotifKelasId.toString());
          if (parsedKId != null && parsedKId != child.kelasId) {
            continue; // Push notification belongs to a different class
          }
        }

        processedIds.add(localItem.id);
        items.add(
          WaliNotificationItem(
            id: localItem.id,
            title: localItem.title,
            message: localItem.message,
            timestamp: localItem.timestamp,
            type: 'pengumuman',
            isRead: readIds.contains(localItem.id),
            author: localItem.author,
            category: localItem.category,
            data: localItem.data,
          ),
        );
      }
    } catch (e) {
      SafeLog.debug(
        'wali_repository.walirepo_error_merging_local_notifications',
      );
    }

    // 3. Sort newest first
    items.sort((a, b) => b.timestamp.compareTo(a.timestamp));
    return items;
  }

  /// Get unread notification count for child
  Future<int> getUnreadNotificationCount(ChildProfile child) async {
    try {
      final items = await getNotificationsForChild(child);
      return items.where((item) => !item.isRead).length;
    } catch (e) {
      return 0;
    }
  }
}
