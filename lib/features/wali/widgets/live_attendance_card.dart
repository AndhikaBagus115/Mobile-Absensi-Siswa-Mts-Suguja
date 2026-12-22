import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:intl/intl.dart';

import '../../../core/constants.dart';
import '../../../core/ui/adaptive_tile_wrap.dart';
import '../../../core/school_clock.dart';
import '../../../data/models/wali_murid_models.dart';

/// Live Attendance Card for Parents with dynamic colors, status pulses, and check-in/out timestamps
class LiveAttendanceCard extends StatelessWidget {
  final TodayAttendance attendance;
  final String namaSiswa;
  final VoidCallback? onRefresh;

  const LiveAttendanceCard({
    super.key,
    required this.attendance,
    required this.namaSiswa,
    this.onRefresh,
  });

  @override
  Widget build(BuildContext context) {
    final dateStr = DateFormat(
      'EEEE, d MMMM yyyy',
      'id_ID',
    ).format(attendance.tanggal);

    final statusConfig = _getStatusConfig(attendance);

    return Container(
          margin: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
          decoration: BoxDecoration(
            gradient: LinearGradient(
              colors: statusConfig.gradientColors,
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
            ),
            borderRadius: BorderRadius.circular(28),
            boxShadow: [
              BoxShadow(
                color: statusConfig.shadowColor.withValues(alpha: 0.3),
                blurRadius: 20,
                offset: const Offset(0, 8),
              ),
            ],
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(28),
            child: Stack(
              children: [
                // Background decorative glow shapes
                Positioned(
                  right: -30,
                  top: -30,
                  child: Container(
                    width: 140,
                    height: 140,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: Colors.white.withValues(alpha: 0.04),
                    ),
                  ),
                ),
                Positioned(
                  left: -40,
                  bottom: -40,
                  child: Container(
                    width: 120,
                    height: 120,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: Colors.black.withValues(alpha: 0.06),
                    ),
                  ),
                ),

                // Content
                Padding(
                  padding: const EdgeInsets.all(22),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(
                                Icons.calendar_today_rounded,
                                color: Colors.white,
                                size: 15,
                              ),
                              const SizedBox(width: 6),
                              Flexible(
                                child: Text(
                                  dateStr,
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 13,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 4,
                            ),
                            decoration: BoxDecoration(
                              color: Colors.black.withValues(alpha: 0.28),
                              borderRadius: BorderRadius.circular(20),
                            ),
                            child: Text(
                              SchoolClock.key(attendance.tanggal) ==
                                      SchoolClock.key(SchoolClock.date())
                                  ? 'HARI INI'
                                  : 'RIWAYAT',
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 18),

                      // Main Status Heading & Icon
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.center,
                        children: [
                          Container(
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                              color: Colors.white.withValues(alpha: 0.2),
                              borderRadius: BorderRadius.circular(16),
                              border: Border.all(
                                color: Colors.white.withValues(alpha: 0.3),
                              ),
                            ),
                            child: Icon(
                              statusConfig.icon,
                              color: Colors.white,
                              size: 28,
                            ),
                          ),
                          const SizedBox(width: 14),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  statusConfig.title,
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 20,
                                    fontWeight: FontWeight.w800,
                                    letterSpacing: -0.5,
                                  ),
                                ),
                                const SizedBox(height: 3),
                                Text(
                                  statusConfig.subtitle,
                                  style: TextStyle(
                                    color: Colors.white,
                                    fontSize: 13,
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 20),

                      // Timestamp Cards: Masuk & Pulang
                      AdaptiveTileWrap(
                        minTileWidth: 126,
                        maxColumns: 2,
                        spacing: 12,
                        children: [
                          // Card Masuk
                          _buildTimeBox(
                            title: 'JAM MASUK',
                            time: attendance.hasScannedMasuk
                                ? '${attendance.waktuMasuk!.substring(0, 5)} WIB'
                                : (attendance.isAlfa
                                      ? 'ALFA'
                                      : (attendance.isSakit
                                            ? 'SAKIT'
                                            : (attendance.isIzin
                                                  ? 'IZIN'
                                                  : '-- : --'))),
                            icon: attendance.isAlfa
                                ? Icons.cancel_outlined
                                : (attendance.isSakit
                                      ? Icons.medical_services_outlined
                                      : (attendance.isIzin
                                            ? Icons.assignment_outlined
                                            : Icons.login_rounded)),
                            isFilled:
                                attendance.hasScannedMasuk ||
                                attendance.hasRecord,
                            badgeText: attendance.isManualPresence
                                ? 'Validasi guru'
                                : attendance.isLate
                                ? (attendance.lateMinutes == null
                                      ? 'Terlambat'
                                      : '${attendance.lateEstimated ? '± ' : ''}Telat ${attendance.lateMinutes} mnt')
                                : (attendance.hasScannedMasuk
                                      ? (attendance.latenessKnown
                                            ? (attendance.lateEstimated
                                                  ? 'Perkiraan tepat'
                                                  : 'Tepat Waktu')
                                            : 'Waktu lama')
                                      : (attendance.isAlfa
                                            ? 'Tidak Hadir'
                                            : (attendance.isSakit
                                                  ? 'Izin Sakit'
                                                  : (attendance.isIzin
                                                        ? 'Izin Masuk'
                                                        : 'Belum Scan')))),
                            badgeColor: attendance.isLate || attendance.isAlfa
                                ? const Color(0xFFEF4444)
                                : (attendance.hasScannedMasuk
                                      ? const Color(0xFF10B981)
                                      : (attendance.isSakit
                                            ? const Color(0xFF3B82F6)
                                            : (attendance.isIzin
                                                  ? const Color(0xFF8B5CF6)
                                                  : Colors.white24))),
                          ),

                          // Card Pulang
                          _buildTimeBox(
                            title: 'JAM PULANG',
                            time: attendance.hasScannedPulang
                                ? '${attendance.waktuPulang!.substring(0, 5)} WIB'
                                : '-- : --',
                            icon: Icons.logout_rounded,
                            isFilled: attendance.hasScannedPulang,
                            badgeText: attendance.hasScannedPulang
                                ? 'Selesai'
                                : (attendance.hasScannedMasuk
                                      ? 'Di Sekolah'
                                      : (attendance.isAlfa
                                            ? 'Tidak Ada'
                                            : (attendance.isSakit ||
                                                      attendance.isIzin
                                                  ? 'Tidak Hadir'
                                                  : 'Belum Ada'))),
                            badgeColor: attendance.hasScannedPulang
                                ? const Color(0xFF10B981)
                                : (attendance.hasScannedMasuk
                                      ? const Color(0xFF3B82F6)
                                      : Colors.white24),
                          ),
                        ],
                      ),

                      // Catatan / Keterangan Penolakan / Izin
                      if (attendance.keterangan != null &&
                          attendance.keterangan!.trim().isNotEmpty &&
                          !attendance.hasScannedMasuk) ...[
                        const SizedBox(height: 12),
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 10,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.black.withValues(alpha: 0.22),
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(
                              color: Colors.white.withValues(alpha: 0.2),
                            ),
                          ),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Icon(
                                Icons.info_outline_rounded,
                                size: 16,
                                color: Colors.white,
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  attendance.keterangan!,
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w600,
                                    height: 1.3,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        )
        .animate()
        .fadeIn(duration: 400.ms)
        .slideY(begin: 0.05, end: 0, curve: Curves.easeOutCubic);
  }

  Widget _buildTimeBox({
    required String title,
    required String time,
    required IconData icon,
    required bool isFilled,
    required String badgeText,
    required Color badgeColor,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.18),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: Colors.white.withValues(alpha: 0.2)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Flexible(
                child: Text(
                  title,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              Icon(
                icon,
                color: isFilled ? Colors.white : Colors.white38,
                size: 16,
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            time,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 17,
              fontWeight: FontWeight.w800,
              letterSpacing: -0.5,
            ),
          ),
          const SizedBox(height: 6),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: 0.32),
              borderRadius: BorderRadius.circular(6),
              border: Border.all(
                color: badgeColor.withValues(alpha: 0.6),
                width: 0.8,
              ),
            ),
            child: Text(
              badgeText,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 12,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ),
    );
  }

  _StatusConfig _getStatusConfig(TodayAttendance att) {
    if (att.isManualPresence) {
      return _StatusConfig(
        title: att.isLate ? 'Terlambat' : 'Hadir',
        subtitle: 'Kehadiran divalidasi guru. Jam scan belum tercatat.',
        icon: Icons.verified_rounded,

        gradientColors: [const Color(0xFF047857), const Color(0xFF166534)],
        shadowColor: const Color(0xFF059669),
      );
    }
    if (att.hasScannedPulang) {
      return _StatusConfig(
        title: 'Sudah Pulang',
        subtitle: 'Ananda telah menyelesaikan kegiatan belajar hari ini.',
        icon: Icons.home_rounded,

        gradientColors: [const Color(0xFF0369A1), const Color(0xFF075985)],
        shadowColor: const Color(0xFF0284C7),
      );
    }

    if (att.hasScannedMasuk) {
      if (att.isLate) {
        return _StatusConfig(
          title: 'Hadir (Terlambat)',
          subtitle: att.lateMinutes == null
              ? 'Ananda tercatat terlambat.'
              : 'Ananda tiba terlambat ${att.lateMinutes} menit di sekolah.',
          icon: Icons.warning_amber_rounded,

          gradientColors: [const Color(0xFFB45309), const Color(0xFF92400E)],
          shadowColor: const Color(0xFFD97706),
        );
      }
      return _StatusConfig(
        title: 'Di Sekolah (Tepat Waktu)',
        subtitle: 'Alhamdulillah, Ananda hadir tepat waktu dan sedang belajar.',
        icon: Icons.check_circle_rounded,

        gradientColors: [const Color(0xFF047857), const Color(0xFF166534)],
        shadowColor: const Color(0xFF059669),
      );
    }

    if (att.status == AttendanceStatus.sakit && att.hasRecord) {
      return _StatusConfig(
        title: 'Izin Sakit',
        subtitle: att.keterangan != null && att.keterangan!.isNotEmpty
            ? att.keterangan!
            : 'Tercatat izin sakit untuk hari ini.',
        icon: Icons.medical_services_rounded,

        gradientColors: [const Color(0xFF1D4ED8), const Color(0xFF1E40AF)],
        shadowColor: const Color(0xFF2563EB),
      );
    }

    if (att.status == AttendanceStatus.izin && att.hasRecord) {
      return _StatusConfig(
        title: 'Izin Berhalangan',
        subtitle: att.keterangan != null && att.keterangan!.isNotEmpty
            ? att.keterangan!
            : 'Tercatat izin tidak masuk sekolah hari ini.',
        icon: Icons.assignment_rounded,

        gradientColors: [const Color(0xFF6D28D9), const Color(0xFF5B21B6)],
        shadowColor: const Color(0xFF7C3AED),
      );
    }

    if (att.status == AttendanceStatus.alfa && att.hasRecord) {
      return _StatusConfig(
        title: 'Tidak Hadir (Alfa)',
        subtitle: att.keterangan != null && att.keterangan!.isNotEmpty
            ? att.keterangan!
            : 'Ananda tercatat tidak hadir / alfa hari ini.',
        icon: Icons.cancel_rounded,

        gradientColors: [const Color(0xFFB91C1C), const Color(0xFF991B1B)],
        shadowColor: const Color(0xFFDC2626),
      );
    }

    return _StatusConfig(
      title: 'Menunggu Presensi',
      subtitle: 'Belum ada catatan presensi masuk hari ini.',
      icon: Icons.schedule_rounded,

      gradientColors: [const Color(0xFF334155), const Color(0xFF1E293B)],
      shadowColor: const Color(0xFF334155),
    );
  }
}

class _StatusConfig {
  final String title;
  final String subtitle;
  final IconData icon;
  final List<Color> gradientColors;
  final Color shadowColor;

  _StatusConfig({
    required this.title,
    required this.subtitle,
    required this.icon,
    required this.gradientColors,
    required this.shadowColor,
  });
}
