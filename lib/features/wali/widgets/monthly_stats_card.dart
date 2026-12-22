import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:intl/intl.dart';

import '../../../core/ui/animated_counter.dart';
import '../../../core/ui/adaptive_tile_wrap.dart';
import '../../../core/constants.dart';
import '../../../core/ui/bouncing_widget.dart';
import '../../../core/school_clock.dart';
import '../../../data/models/wali_murid_models.dart';
import 'attendance_line_chart.dart';

enum StatsViewMode { summary, lineChart }

/// Monthly Attendance Statistics Card with interactive Line Chart and Ring progress
class MonthlyStatsCard extends StatefulWidget {
  final MonthlyAttendanceStats stats;
  final DateTime selectedMonth;
  final ValueChanged<DateTime> onMonthChanged;

  const MonthlyStatsCard({
    super.key,
    required this.stats,
    required this.selectedMonth,
    required this.onMonthChanged,
  });

  @override
  State<MonthlyStatsCard> createState() => _MonthlyStatsCardState();
}

class _MonthlyStatsCardState extends State<MonthlyStatsCard> {
  StatsViewMode _viewMode = StatsViewMode.summary;

  @override
  Widget build(BuildContext context) {
    final monthName = DateFormat(
      'MMMM yyyy',
      'id_ID',
    ).format(widget.selectedMonth);
    final rate = widget.stats.attendancePercentage;

    return Container(
          margin: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
          padding: const EdgeInsets.all(18),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(24),
            border: Border.all(color: const Color(0xFFE2E8F0)),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.04),
                blurRadius: 14,
                offset: const Offset(0, 4),
              ),
            ],
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Rekap & Tren Kehadiran',
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.bold,
                  color: Color(0xFF1E293B),
                ),
              ),
              const SizedBox(height: 4),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      monthName,
                      style: const TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: Color(0xFF475569),
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Bulan sebelumnya',
                    icon: const Icon(Icons.chevron_left_rounded),
                    onPressed: () => widget.onMonthChanged(
                      DateTime(
                        widget.selectedMonth.year,
                        widget.selectedMonth.month - 1,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Bulan berikutnya',
                    icon: const Icon(Icons.chevron_right_rounded),
                    onPressed: _canAdvanceMonth
                        ? () => widget.onMonthChanged(
                            DateTime(
                              widget.selectedMonth.year,
                              widget.selectedMonth.month + 1,
                            ),
                          )
                        : null,
                  ),
                ],
              ),
              const SizedBox(height: 16),

              if (widget.stats.estimatedDays > 0 ||
                  widget.stats.unknownArrivalDays > 0)
                Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: Text(
                    '${widget.stats.estimatedDays > 0 ? '${widget.stats.estimatedDays} catatan lama memakai perkiraan jadwal. ' : ''}'
                    '${widget.stats.unknownArrivalDays > 0 ? '${widget.stats.unknownArrivalDays} catatan pulang belum memiliki klasifikasi keterlambatan.' : ''}',
                    style: const TextStyle(
                      fontSize: 12,
                      color: Color(0xFF64748B),
                    ),
                  ),
                ),

              // View Switcher (Ringkasan vs Grafik Garis)
              _buildViewModeToggle(),
              const SizedBox(height: 14),

              if (_viewMode == StatsViewMode.summary)
                _buildSummaryBanner(rate)
              else
                _buildLineChartSection(),
              const SizedBox(height: 16),

              AdaptiveTileWrap(
                minTileWidth: 85,
                maxColumns: 3,
                children: [
                  _buildMetricTile(
                    title: 'Hadir',
                    count: widget.stats.totalHadir,
                    color: StatusColors.getAttendanceTextColor('hadir'),
                    bgColor: const Color(0xFFECFDF5),
                    icon: Icons.check_circle_outline_rounded,
                  ),
                  _buildMetricTile(
                    title: 'Telat',
                    count: widget.stats.totalTerlambat,
                    color: StatusColors.getAttendanceTextColor('terlambat'),
                    bgColor: const Color(0xFFFFFBEB),
                    icon: Icons.access_time_rounded,
                  ),
                  _buildMetricTile(
                    title: 'Sakit',
                    count: widget.stats.totalSakit,
                    color: StatusColors.getAttendanceTextColor('sakit'),
                    bgColor: const Color(0xFFEFF6FF),
                    icon: Icons.medical_services_outlined,
                  ),
                  _buildMetricTile(
                    title: 'Izin',
                    count: widget.stats.totalIzin,
                    color: StatusColors.getAttendanceTextColor('izin'),
                    bgColor: const Color(0xFFF5F3FF),
                    icon: Icons.description_outlined,
                  ),
                  _buildMetricTile(
                    title: 'Alfa',
                    count: widget.stats.totalAlfa,
                    color: StatusColors.getAttendanceTextColor('alfa'),
                    bgColor: const Color(0xFFFEF2F2),
                    icon: Icons.cancel_outlined,
                  ),
                ],
              ),
            ],
          ),
        )
        .animate()
        .fadeIn(duration: 400.ms, delay: 100.ms)
        .slideY(begin: 0.05, end: 0, curve: Curves.easeOutCubic);
  }

  bool get _canAdvanceMonth {
    final now = SchoolClock.date();
    return DateTime(
      widget.selectedMonth.year,
      widget.selectedMonth.month,
    ).isBefore(DateTime(now.year, now.month));
  }

  Widget _buildViewModeToggle() {
    return AdaptiveTileWrap(
      minTileWidth: 125,
      maxColumns: 2,
      children: [
        _buildModeButton(
          StatsViewMode.summary,
          'Ringkasan',
          Icons.pie_chart_outline_rounded,
        ),
        _buildModeButton(
          StatsViewMode.lineChart,
          'Grafik Garis',
          Icons.show_chart_rounded,
        ),
      ],
    );
  }

  Widget _buildModeButton(StatsViewMode mode, String label, IconData icon) {
    final selected = _viewMode == mode;
    return BouncingWidget(
      selected: selected,
      onTap: () {
        if (!selected) {
          HapticFeedback.selectionClick();
          setState(() => _viewMode = mode);
        }
      },
      child: Container(
        constraints: const BoxConstraints(minHeight: 48),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
        decoration: BoxDecoration(
          color: selected ? const Color(0xFFEFF6FF) : const Color(0xFFF1F5F9),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: selected ? const Color(0xFF2563EB) : const Color(0xFFE2E8F0),
          ),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, size: 16, color: const Color(0xFF1D4ED8)),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                label,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.bold,
                  color: Color(0xFF1E293B),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSummaryBanner(double rate) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          colors: [Color(0xFF1E3A8A), Color(0xFF2563EB)],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(20),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final ring = AnimatedAttendanceRing(
            rate: rate,
            size: 78,
            strokeWidth: 8,
            gradientColors: _getRingGradient(rate),
          );
          final details = Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                _getPerformanceTitle(rate),
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 15.5,
                  fontWeight: FontWeight.w800,
                  letterSpacing: -0.3,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                _getPerformanceSubtitle(rate, widget.stats),
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 12,
                  height: 1.3,
                ),
              ),
            ],
          );
          final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
          if (constraints.maxWidth < 220 * scale) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Center(child: ring),
                const SizedBox(height: 12),
                details,
              ],
            );
          }
          return Row(
            children: [
              ring,
              const SizedBox(width: 16),
              Expanded(child: details),
            ],
          );
        },
      ),
    );
  }

  Widget _buildLineChartSection() {
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 14, 12, 12),
      decoration: BoxDecoration(
        color: const Color(0xFFF8FAFC),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: const Color(0xFFE2E8F0)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Tren Mingguan',
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.bold,
              color: Color(0xFF1E293B),
            ),
          ),
          const SizedBox(height: 4),
          const Text(
            'Ketuk titik pada grafik untuk detail.',
            style: TextStyle(fontSize: 12, color: Color(0xFF475569)),
          ),
          const SizedBox(height: 12),

          // Custom Bezier Line Chart
          AttendanceLineChart(
            points: widget.stats.weeklyTrend,
            height: 145,
            lineColors: const [Color(0xFF2563EB), Color(0xFF00D2FF)],
          ),
        ],
      ),
    );
  }

  Widget _buildMetricTile({
    required String title,
    required int count,
    required Color color,
    required Color bgColor,
    required IconData icon,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: color.withValues(alpha: 0.25), width: 1),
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
                  style: TextStyle(
                    color: color,
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              Icon(icon, color: color, size: 14),
            ],
          ),
          const SizedBox(height: 4),
          Wrap(
            spacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              AnimatedCountText(
                value: count,
                style: const TextStyle(
                  color: Color(0xFF1E293B),
                  fontSize: 17,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const Text(
                'hari',
                style: TextStyle(
                  color: Color(0xFF475569),
                  fontSize: 12,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  List<Color> _getRingGradient(double rate) {
    if (widget.stats.totalTercatat == 0) {
      return [const Color(0xFF94A3B8), const Color(0xFFCBD5E1)];
    }
    if (rate >= 90) return [const Color(0xFF34D399), const Color(0xFF00FF87)];
    if (rate >= 75) return [const Color(0xFFFBBF24), const Color(0xFFF59E0B)];
    return [const Color(0xFFF87171), const Color(0xFFEF4444)];
  }

  String _getPerformanceTitle(double rate) {
    if (widget.stats.totalTercatat == 0) return 'Belum Ada Data ⏳';
    if (rate >= 95) return 'Kehadiran Prima ⭐';
    if (rate >= 85) return 'Kehadiran Baik 👍';
    if (rate >= 75) return 'Perlu Ditingkatkan ⚠️';
    return 'Perhatian Khusus ❗';
  }

  String _getPerformanceSubtitle(double rate, MonthlyAttendanceStats st) {
    if (widget.stats.totalTercatat == 0) {
      return 'Belum ada catatan presensi ananda untuk bulan ini.';
    }
    if (rate >= 90) {
      if (st.totalTerlambat == 1) {
        return 'Ananda aktif hadir di sekolah (tercatat 1x terlambat).';
      } else if (st.totalTerlambat > 1) {
        return 'Ananda aktif hadir di sekolah, namun tercatat ${st.totalTerlambat}x terlambat.';
      }
      return 'Ananda sangat disiplin hadir tepat waktu ke sekolah.';
    }
    if (rate >= 75) {
      return 'Pertahankan kedisiplinan dan hindari keterlambatan/ketidakhadiran.';
    }
    return 'Jumlah kehadiran ananda di bawah standar minimal.';
  }
}
