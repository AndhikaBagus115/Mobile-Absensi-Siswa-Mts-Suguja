import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:provider/provider.dart';

import '../../core/constants.dart';
import '../../core/ui/screen_activity.dart';
import '../../data/models/models.dart';
import 'kelas_logic.dart';
import '../edit_siswa/edit_siswa_screen.dart';

class KelasScreen extends StatefulWidget {
  final String namaKelas;

  const KelasScreen({super.key, required this.namaKelas});

  @override
  State<KelasScreen> createState() => _KelasScreenState();
}

class _KelasScreenState extends State<KelasScreen>
    with WidgetsBindingObserver, ScreenActivity<KelasScreen> {
  late final KelasLogic _logic;
  bool _hasBeenActive = false;

  @override
  void initState() {
    super.initState();
    _logic = KelasLogic()..init(widget.namaKelas);
  }

  @override
  void onScreenActivityChanged(bool active) {
    if (active) {
      _logic.startAutoRefresh(refresh: _hasBeenActive);
      _hasBeenActive = true;
    } else {
      _logic.stopAutoRefresh();
    }
  }

  @override
  void didUpdateWidget(covariant KelasScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.namaKelas != widget.namaKelas) _logic.init(widget.namaKelas);
  }

  @override
  void dispose() {
    _logic.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ChangeNotifierProvider.value(
      value: _logic,
      child: const _KelasScreenView(),
    );
  }
}

class _KelasScreenView extends StatelessWidget {
  const _KelasScreenView();

  @override
  Widget build(BuildContext context) {
    final logic = context.watch<KelasLogic>();

    return Column(
      children: [
        // Header & Search Filter Card
        Container(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
          decoration: BoxDecoration(
            color: Colors.white,
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.04),
                blurRadius: 10,
                offset: const Offset(0, 4),
              ),
            ],
          ),
          child: Column(
            children: [
              // Search Input
              TextField(
                controller: logic.searchController,
                decoration: InputDecoration(
                  hintText: 'Cari siswa aktif...',
                  hintStyle: TextStyle(
                    color: Colors.grey.shade400,
                    fontSize: 14,
                  ),
                  prefixIcon: const Icon(
                    Icons.search_rounded,
                    color: Color(0xFF2563EB),
                  ),
                  suffixIcon: logic.searchController.text.isNotEmpty
                      ? IconButton(
                          icon: const Icon(Icons.cancel_rounded, size: 20),
                          onPressed: () => logic.searchController.clear(),
                        )
                      : null,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(14),
                    borderSide: BorderSide(color: Colors.grey.shade300),
                  ),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(14),
                    borderSide: BorderSide(color: Colors.grey.shade200),
                  ),
                  focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(14),
                    borderSide: const BorderSide(
                      color: Color(0xFF2563EB),
                      width: 1.8,
                    ),
                  ),
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 12,
                  ),
                  filled: true,
                  fillColor: const Color(0xFFF8FAFC),
                ),
              ),
              const SizedBox(height: 12),

              // Filter Chips Row
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    _buildFilterChip(
                      label: 'Semua Aktif',
                      count: logic.totalCount,
                      filterKey: 'all',
                      selectedKey: logic.selectedFilter,
                      color: const Color(0xFF2563EB),
                      onTap: () => logic.setFilter('all'),
                    ),
                    const SizedBox(width: 8),
                    _buildFilterChip(
                      label: 'Hadir',
                      count: logic.hadirCount,
                      filterKey: 'hadir',
                      selectedKey: logic.selectedFilter,
                      color: const Color(0xFF10B981),
                      onTap: () => logic.setFilter('hadir'),
                    ),
                    const SizedBox(width: 8),
                    _buildFilterChip(
                      label: 'Telat',
                      count: logic.terlambatCount,
                      filterKey: 'terlambat',
                      selectedKey: logic.selectedFilter,
                      color: const Color(0xFFF59E0B),
                      onTap: () => logic.setFilter('terlambat'),
                    ),
                    const SizedBox(width: 8),
                    _buildFilterChip(
                      label: 'Sakit/Izin',
                      count: logic.sakitIzinCount,
                      filterKey: 'sakit_izin',
                      selectedKey: logic.selectedFilter,
                      color: const Color(0xFF8B5CF6),
                      onTap: () => logic.setFilter('sakit_izin'),
                    ),
                    const SizedBox(width: 8),
                    _buildFilterChip(
                      label: 'Alfa',
                      count: logic.alfaCount,
                      filterKey: 'alfa',
                      selectedKey: logic.selectedFilter,
                      color: const Color(0xFFEF4444),
                      onTap: () => logic.setFilter('alfa'),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),

        // List Content
        Expanded(
          child: logic.isLoading
              ? const Center(
                  child: CircularProgressIndicator(color: Color(0xFF2563EB)),
                )
              : logic.errorMessage.isNotEmpty
              ? _buildErrorState(context, logic)
              : RefreshIndicator(
                  onRefresh: () async => await logic.fetchData(),
                  color: const Color(0xFF2563EB),
                  child: logic.filteredList.isEmpty
                      ? _buildEmptyState(context, logic)
                      : ListView.builder(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 12,
                          ),
                          itemCount: logic.filteredList.length,
                          itemBuilder: (context, index) {
                            final item = logic.filteredList[index];
                            return _SiswaCardItem(
                                  key: ValueKey(item.id),
                                  item: item,
                                  index: index + 1,
                                )
                                .animate()
                                .fadeIn(
                                  delay: (40 * (index % 12)).ms,
                                  duration: 350.ms,
                                )
                                .slideY(
                                  begin: 0.1,
                                  end: 0,
                                  curve: Curves.easeOutCubic,
                                );
                          },
                        ),
                ),
        ),
      ],
    );
  }

  Widget _buildFilterChip({
    required String label,
    required int count,
    required String filterKey,
    required String selectedKey,
    required Color color,
    required VoidCallback onTap,
  }) {
    final isSelected = selectedKey == filterKey;
    final foreground = StatusColors.getAttendanceTextColor(filterKey);
    return ChoiceChip(
      label: Text('$label ($count)'),
      selected: isSelected,
      onSelected: (_) {
        HapticFeedback.lightImpact();
        onTap();
      },
      labelStyle: TextStyle(
        fontSize: 12,
        fontWeight: FontWeight.w600,
        color: isSelected ? Colors.white : foreground,
      ),
      checkmarkColor: Colors.white,
      selectedColor: foreground,
      backgroundColor: color.withValues(alpha: 0.08),
      side: BorderSide(color: foreground.withValues(alpha: 0.4)),
      materialTapTargetSize: MaterialTapTargetSize.padded,
    );
  }

  Widget _buildEmptyState(BuildContext context, KelasLogic logic) {
    return SingleChildScrollView(
      physics: const AlwaysScrollableScrollPhysics(),
      child: Container(
        constraints: const BoxConstraints(minHeight: 240),
        alignment: Alignment.center,
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              padding: const EdgeInsets.all(20),
              decoration: BoxDecoration(
                color: Colors.blue.shade50,
                shape: BoxShape.circle,
              ),
              child: const Icon(
                Icons.person_search_rounded,
                size: 48,
                color: Color(0xFF2563EB),
              ),
            ),
            const SizedBox(height: 16),
            const Text(
              'Tidak ada siswa aktif ditemukan',
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.bold,
                color: Color(0xFF1E293B),
              ),
            ),
            const SizedBox(height: 6),
            Text(
              logic.searchController.text.isNotEmpty
                  ? 'Coba gunakan kata kunci pencarian yang lain'
                  : 'Belum ada data pada kategori filter ini',
              textAlign: TextAlign.center,
              style: const TextStyle(color: Color(0xFF64748B), fontSize: 13),
            ),
            const SizedBox(height: 16),
            if (logic.searchController.text.isNotEmpty ||
                logic.selectedFilter != 'all')
              TextButton.icon(
                onPressed: () {
                  logic.searchController.clear();
                  logic.setFilter('all');
                },
                icon: const Icon(Icons.refresh_rounded, size: 18),
                label: const Text('Reset Filter'),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildErrorState(BuildContext context, KelasLogic logic) {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          const Icon(Icons.error_outline_rounded, size: 48, color: Colors.red),
          const SizedBox(height: 16),
          Text(logic.errorMessage, textAlign: TextAlign.center),
          const SizedBox(height: 16),
          ElevatedButton.icon(
            onPressed: () => logic.fetchData(),
            icon: const Icon(Icons.refresh_rounded),
            label: const Text('Coba Lagi'),
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFF2563EB),
              foregroundColor: Colors.white,
            ),
          ),
        ],
      ),
    );
  }
}

class _SiswaCardItem extends StatelessWidget {
  final SiswaWithAbsensi item;
  final int index;

  const _SiswaCardItem({super.key, required this.item, required this.index});

  @override
  Widget build(BuildContext context) {
    final logic = context.read<KelasLogic>();
    final statusText = logic.getStatusDisplay(item);
    final statusColor = logic.getStatusColor(item);
    final foreground = StatusColors.getAttendanceTextColor(item.statusAbsensi);
    final statusIcon = switch (item.statusAbsensi?.toLowerCase()) {
      'hadir' => Icons.check_circle_outline_rounded,
      'terlambat' => Icons.schedule_rounded,
      'sakit' => Icons.healing_rounded,
      'izin' => Icons.assignment_outlined,
      'alfa' => Icons.cancel_outlined,
      'pulang' => Icons.home_outlined,
      _ => Icons.schedule_rounded,
    };

    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Colors.grey.shade200),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ExcludeSemantics(
            child: CircleAvatar(
              radius: 20,
              backgroundColor: statusColor.withValues(alpha: 0.12),
              foregroundColor: foreground,
              child: const Icon(Icons.person_outline_rounded),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  item.nama,
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 14,
                    color: Color(0xFF1E293B),
                  ),
                ),
                Text(
                  '#${item.no > 0 ? item.no : index}',
                  style: const TextStyle(
                    fontSize: 12,
                    color: Color(0xFF475569),
                  ),
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 5,
                      ),
                      decoration: BoxDecoration(
                        color: statusColor.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(
                          color: foreground.withValues(alpha: 0.25),
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(statusIcon, size: 16, color: foreground),
                          const SizedBox(width: 4),
                          Flexible(
                            child: Text(
                              statusText,
                              style: TextStyle(
                                color: foreground,
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    Text(
                      item.jamMasuk != null
                          ? 'Masuk: ${item.jamMasuk!.substring(0, 5)} WIB'
                          : 'ID Siswa: #${item.id}',
                      style: const TextStyle(
                        fontSize: 12,
                        color: Color(0xFF475569),
                      ),
                    ),
                    if (item.fileUrl != null && item.fileUrl!.isNotEmpty)
                      const Text(
                        'Ada Surat',
                        style: TextStyle(
                          fontSize: 12,
                          color: Color(0xFF1D4ED8),
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                  ],
                ),
                if (item.keterangan != null &&
                    item.keterangan!.trim().isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    item.keterangan!,
                    style: const TextStyle(
                      fontSize: 12,
                      color: Color(0xFF92400E),
                    ),
                  ),
                ],
              ],
            ),
          ),
          IconButton(
            tooltip: 'Edit absensi ${item.nama}',
            icon: const Icon(Icons.edit_note_rounded, color: Color(0xFF1D4ED8)),
            onPressed: () async {
              await Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (context) => EditSiswaScreen(
                    siswaId: item.id,
                    tanggal: DateTime.now(),
                    no: item.no.toString(),
                    nama: item.nama,
                    statusAwal: item.statusAbsensi,
                    keteranganAwal: item.keterangan,
                    suratUrl: item.fileUrl,
                  ),
                ),
              );
            },
          ),
        ],
      ),
    );
  }
}
