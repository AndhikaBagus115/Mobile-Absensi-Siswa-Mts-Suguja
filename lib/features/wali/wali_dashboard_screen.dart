import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/constants.dart';
import '../../core/refresh_scheduler.dart';
import '../../core/ui/screen_activity.dart';
import '../../core/school_clock.dart';
import '../../data/services/supabase_service.dart';
import 'package:intl/intl.dart';
import '../../core/ui/bouncing_widget.dart';
import '../../data/models/wali_murid_models.dart';
import '../../data/repositories/wali_repository.dart';
import '../../data/repositories/auth_repository.dart';
import '../../data/services/wali_storage_service.dart';
import '../auth/form_login.dart';
import 'widgets/add_child_dialog.dart';
import 'widgets/child_switcher_bar.dart';
import 'widgets/live_attendance_card.dart';
import 'widgets/monthly_stats_card.dart';
import 'pengajuan_surat_screen.dart';
import 'wali_notifications_screen.dart';

/// Main Dashboard Screen for Wali Murid (Parents)
class WaliDashboardScreen extends StatefulWidget {
  const WaliDashboardScreen({super.key});

  @override
  State<WaliDashboardScreen> createState() => _WaliDashboardScreenState();
}

class _WaliDashboardScreenState extends State<WaliDashboardScreen>
    with WidgetsBindingObserver, ScreenActivity<WaliDashboardScreen> {
  final _waliRepository = WaliRepository();

  List<ChildProfile> _children = [];
  ChildProfile? _activeChild;

  TodayAttendance? _todayAttendance;
  MonthlyAttendanceStats? _monthlyStats;
  DateTime _selectedMonth = SchoolClock.date();
  DateTime _scopeDate = SchoolClock.date();
  int _generation = 0;
  (int, int, int, String)? _requestScope;
  Future<void>? _request;
  bool _refreshing = false;
  bool _dailyStale = false;
  bool _monthlyStale = false;
  final Set<int> _unlinkedChildren = {};
  String? _dailyError;
  String? _monthlyError;
  int _unreadNotifCount = 0;

  bool _isLoading = true;
  late final _poller = RefreshScheduler(
    _pollChild,
    const Duration(seconds: UiConstants.autoRefreshSeconds),
  );
  bool _hasBeenActive = false;
  int _pollCycles = 0;
  bool _unreadNeedsRefresh = true;

  @override
  void initState() {
    super.initState();
    _loadInitialData();
  }

  @override
  void dispose() {
    _poller.stop();
    _generation++;
    super.dispose();
  }

  @override
  void onScreenActivityChanged(bool active) {
    if (!active) {
      _poller.stop();
      return;
    }
    if (_activeChild != null && !_isLoading) {
      _poller.start();
      if (_hasBeenActive) unawaited(_refreshAfterCurrent());
      unawaited(waliStorageService.syncOneSignalTags(_children));
    }
    _hasBeenActive = true;
  }

  Future<void> _pollChild() async {
    final child = _activeChild;
    if (child != null && mounted && screenIsActive && !_isLoading) {
      await _fetchChildData(child, isBackground: true);
    }
  }

  Future<void> _refreshAfterCurrent() async {
    await _request;
    final child = _activeChild;
    if (mounted && screenIsActive && child != null) {
      await _fetchChildData(child);
    }
  }

  Future<void> _loadInitialData() async {
    try {
      final children = await waliStorageService.getSavedChildren();
      final active = await waliStorageService.getActiveChild();
      if (!mounted) return;
      if (children.isEmpty) {
        Navigator.pushReplacement(
          context,
          MaterialPageRoute(builder: (_) => const LoginScreen()),
        );
        return;
      }
      final child = active ?? children.first;
      setState(() {
        _children = children;
        _activeChild = child;
        _isLoading = false;
      });
      await _fetchChildData(child);
      if (mounted && screenIsActive) _poller.start();
    } catch (_) {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  /// A refresh for the same scope shares its running request. A new child,
  /// month or school day invalidates previous responses before any await.
  Future<void> _fetchChildData(
    ChildProfile child, {
    bool isBackground = false,
  }) {
    if (!mounted || _activeChild?.id != child.id) return Future.value();
    final day = SchoolClock.date();
    final month = _selectedMonth.month;
    final year = _selectedMonth.year;
    final scope = (child.id, month, year, SchoolClock.key(day));
    if (_requestScope == scope && _request != null) return _request!;
    final full = !isBackground || _requestScope != scope;
    if (full) {
      _pollCycles = 0;
    } else {
      _pollCycles++;
    }
    final refreshMonth =
        full || _monthlyStats == null || _monthlyStale || _pollCycles % 6 == 0;
    final refreshUnread = full || _unreadNeedsRefresh || _pollCycles % 3 == 0;
    final refreshProfile =
        full || _unlinkedChildren.contains(child.id) || _pollCycles % 6 == 0;
    final token = ++_generation;
    final owner = supabaseService.currentUserId;
    bool current() =>
        mounted &&
        token == _generation &&
        owner != null &&
        supabaseService.currentUserId == owner;
    setState(() {
      if (SchoolClock.key(_scopeDate) != scope.$4) _todayAttendance = null;
      _scopeDate = day;
      _refreshing = true;
      _dailyError = null;
      if (refreshMonth) _monthlyError = null;
    });
    _requestScope = scope;
    final request = _loadScope(
      child,
      day,
      month,
      year,
      current,
      refreshProfile: refreshProfile,
      refreshMonth: refreshMonth,
      refreshUnread: refreshUnread,
    );
    _request = request;
    return request.whenComplete(() {
      if (!current()) return;
      _request = null;
      setState(() => _refreshing = false);
    });
  }

  Future<void> _loadScope(
    ChildProfile child,
    DateTime day,
    int month,
    int year,
    bool Function() current, {
    required bool refreshProfile,
    required bool refreshMonth,
    required bool refreshUnread,
  }) async {
    if (refreshProfile) {
      final cachedToday = await waliStorageService.getCachedTodayAttendance(
        child.id,
      );
      final cachedMonth = await waliStorageService.getCachedMonthlyStats(
        child.id,
        month,
        year,
      );
      if (!current()) return;
      setState(() {
        if (!_unlinkedChildren.contains(child.id) &&
            _todayAttendance == null &&
            cachedToday != null) {
          _todayAttendance = cachedToday;
          _dailyStale = true;
        }
        if (!_unlinkedChildren.contains(child.id) &&
            _monthlyStats == null &&
            cachedMonth != null) {
          _monthlyStats = cachedMonth;
          _monthlyStale = true;
        }
      });
      try {
        final profile = await _waliRepository.getChildProfileById(child.id);
        if (!current()) return;
        if (profile == null) {
          _unlinkedChildren.add(child.id);
          setState(() {
            _todayAttendance = null;
            _monthlyStats = null;
            _unreadNotifCount = 0;
            _dailyError = _monthlyError =
                'Akses anak tidak tersedia. Hubungi admin sekolah.';
          });
          return;
        }
        _unlinkedChildren.remove(child.id);
        setState(() {
          _activeChild = profile;
          _children = _children
              .map((item) => item.id == profile.id ? profile : item)
              .toList();
        });
      } catch (_) {
        if (!current()) return;
        if (_unlinkedChildren.contains(child.id)) {
          setState(
            () => _dailyError = _monthlyError =
                'Akses anak belum dapat diverifikasi.',
          );
          return;
        }
        // Network failure does not invalidate an already verified cached profile.
      }
    }
    if (!current()) return;
    Future<bool> loadDaily() async {
      try {
        final fresh = await _waliRepository.getTodayAttendance(
          child.id,
          date: day,
        );
        if (!current() ||
            SchoolClock.key(SchoolClock.date()) != SchoolClock.key(day)) {
          return false;
        }
        final previous = _todayAttendance;
        // Monthly classifications only depend on the recorded status/arrival.
        final changed =
            previous == null ||
            previous.id != fresh.id ||
            previous.status != fresh.status ||
            previous.isLate != fresh.isLate ||
            previous.lateEstimated != fresh.lateEstimated ||
            previous.latenessKnown != fresh.latenessKnown;
        setState(() {
          _todayAttendance = fresh;
          _dailyStale = false;
        });
        await waliStorageService.cacheTodayAttendance(child.id, fresh);
        return changed;
      } catch (_) {
        if (current()) {
          setState(() {
            _dailyStale = _todayAttendance != null;
            _dailyError = 'Presensi hari ini belum dapat dimuat.';
          });
        }
        // Check the monthly read on a daily failure so the stale status is
        // based on its own response rather than a guessed network condition.
        return true;
      }
    }

    Future<void> loadMonthly() async {
      if (!current()) return;
      setState(() => _monthlyError = null);
      try {
        final fresh = await _waliRepository.getMonthlyAttendanceStats(
          siswaId: child.id,
          month: month,
          year: year,
        );
        if (!current()) return;
        setState(() {
          _monthlyStats = fresh;
          _monthlyStale = false;
        });
        await waliStorageService.cacheMonthlyStats(
          child.id,
          month,
          year,
          fresh,
        );
      } catch (_) {
        if (current()) {
          setState(() {
            _monthlyStale = _monthlyStats != null;
            _monthlyError = 'Rekap bulan ini belum dapat dimuat.';
          });
        }
      }
    }

    Future<void> updateUnread() async {
      if (!refreshUnread) return;
      try {
        final count = await _waliRepository.getUnreadNotificationCount(child);
        if (current()) {
          setState(() {
            _unreadNotifCount = count;
            _unreadNeedsRefresh = false;
          });
        }
      } catch (_) {
        if (current()) _unreadNeedsRefresh = true;
      }
    }

    final daily = loadDaily();
    final monthly = refreshMonth
        ? loadMonthly()
        : daily.then((changed) async {
            if (changed &&
                month == day.month &&
                year == day.year &&
                current()) {
              await loadMonthly();
            }
          });
    await Future.wait([daily, monthly, updateUnread()]);
  }

  Future<void> _handleChildSwitch(ChildProfile newChild) async {
    if (!mounted || _activeChild?.id == newChild.id) return;
    HapticFeedback.selectionClick();
    _generation++;
    _request = null;
    setState(() {
      _activeChild = newChild;
      _todayAttendance = null;
      _monthlyStats = null;
      _unreadNotifCount = 0;
      _dailyStale = _monthlyStale = false;
    });
    // Persist the selection immediately. The data loader independently guards
    // results against a subsequent selection.
    unawaited(waliStorageService.setActiveChildId(newChild.id));
    await _fetchChildData(newChild);
  }

  void _handleMonthSwitch(DateTime newMonth) {
    if (_activeChild == null ||
        (newMonth.month == _selectedMonth.month &&
            newMonth.year == _selectedMonth.year)) {
      return;
    }
    _generation++;
    _request = null;
    setState(() {
      _selectedMonth = newMonth;
      _monthlyStats = null;
      _monthlyStale = false;
    });
    _fetchChildData(_activeChild!);
  }

  Future<void> _handleRefresh() async {
    if (_activeChild != null) await _fetchChildData(_activeChild!);
  }

  void _handleAddChild() {
    AddChildBottomSheet.show(
      context,
      onChildAdded: (newChild) async {
        final updatedList = await waliStorageService.getSavedChildren();
        if (!mounted) return;
        setState(() => _children = updatedList);
        await _handleChildSwitch(newChild);
      },
    );
  }

  Future<void> _handleLogout() async {
    final shouldLogout = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: const Text('Keluar dari Akun Orang Tua?'),
        content: const Text(
          'Anda dapat masuk kembali menggunakan OTP ke kontak yang terdaftar di sekolah.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Batal'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFFEF4444),
              foregroundColor: Colors.white,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
            ),
            child: const Text('Keluar'),
          ),
        ],
      ),
    );

    if (shouldLogout == true) {
      await AuthRepository().signOut();
      if (mounted) {
        Navigator.pushReplacement(
          context,
          MaterialPageRoute(builder: (_) => const LoginScreen()),
        );
      }
    }
  }

  Future<void> _openWhatsApp(String? phone, String namaSiswa) async {
    String? targetPhone = phone;
    final childId = _activeChild?.id;

    // If phone is null or empty, attempt an instant live refresh
    if ((targetPhone == null || targetPhone.isEmpty) && _activeChild != null) {
      try {
        final fresh = await _waliRepository.getChildProfileById(
          _activeChild!.id,
        );
        if (!mounted || _activeChild?.id != childId) return;
        if (fresh != null) {
          setState(() => _activeChild = fresh);
          targetPhone = fresh.waliKelasNoHp;
        }
      } catch (_) {}
    }

    if (!mounted || _activeChild?.id != childId) return;
    if (targetPhone == null || targetPhone.isEmpty) {
      if (!mounted) return;
      final waliName = _activeChild?.waliKelasNama;
      final info = waliName != null && waliName.isNotEmpty
          ? 'Nomor WhatsApp Wali Kelas ($waliName) belum tersedia.'
          : 'Nomor WhatsApp wali kelas untuk ${_activeChild?.namaKelas ?? 'kelas ini'} belum tersedia.';

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(info), behavior: SnackBarBehavior.floating),
      );
      return;
    }

    var cleanPhone = targetPhone.replaceAll(RegExp(r'[^0-9]'), '');
    if (cleanPhone.startsWith('0')) {
      cleanPhone = '62${cleanPhone.substring(1)}';
    }

    final message = Uri.encodeComponent(
      'Assalamu\'alaikum Bapak/Ibu Wali Kelas, saya orang tua dari ananda $namaSiswa.',
    );
    final url = Uri.parse('https://wa.me/$cleanPhone?text=$message');

    try {
      await launchUrl(url, mode: LaunchMode.externalApplication);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Tidak dapat membuka WhatsApp')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF8FAFC),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator())
          : _activeChild == null
          ? Center(
              child: TextButton(
                onPressed: _loadInitialData,
                child: const Text('Muat ulang profil anak'),
              ),
            )
          : RefreshIndicator(
              onRefresh: _handleRefresh,
              color: const Color(0xFF2563EB),
              child: CustomScrollView(
                physics: const AlwaysScrollableScrollPhysics(),
                slivers: [
                  _buildSliverHeader(),
                  SliverToBoxAdapter(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        // 1. Multi-Child Switcher Bar
                        ChildSwitcherBar(
                          children: _children,
                          activeChild: _activeChild,
                          onChildSelected: _handleChildSwitch,
                          onAddChild: _handleAddChild,
                        ),

                        // 2. Live Today Attendance Status Card
                        _freshnessLabel(
                          _todayAttendance?.fetchedAt,
                          _dailyStale,
                          _dailyError,
                        ),
                        if (_todayAttendance != null && _activeChild != null)
                          LiveAttendanceCard(
                            attendance: _todayAttendance!,
                            namaSiswa: _activeChild!.nama,
                            onRefresh: _handleRefresh,
                          )
                        else
                          _buildLoadingCard(error: _dailyError),

                        // 3. Quick Action Navigation Bar
                        _buildQuickActionsBar(),

                        // 4. Monthly Attendance Summary Card
                        _freshnessLabel(
                          _monthlyStats?.fetchedAt,
                          _monthlyStale,
                          _monthlyError,
                        ),
                        if (_monthlyStats != null)
                          MonthlyStatsCard(
                            stats: _monthlyStats!,
                            selectedMonth: _selectedMonth,
                            onMonthChanged: _handleMonthSwitch,
                          )
                        else
                          _buildLoadingCard(
                            error: _monthlyError,
                            isMonthly: true,
                          ),

                        const SizedBox(height: 32),
                      ],
                    ),
                  ),
                ],
              ),
            ),
    );
  }

  Widget _buildSliverHeader() {
    return SliverAppBar(
      expandedHeight: 180,
      pinned: true,
      backgroundColor: const Color(0xFF1E3A8A),
      elevation: 0,
      flexibleSpace: FlexibleSpaceBar(
        background: Container(
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              colors: [
                Color(0xFF1E3A8A), // Deep Navy
                Color(0xFF2563EB), // Royal Blue
                Color(0xFF3B82F6), // Vibrant Blue
              ],
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
            ),
          ),
          child: SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Top Row: School Label & Logout
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Row(
                        children: [
                          Container(
                            padding: const EdgeInsets.all(6),
                            decoration: BoxDecoration(
                              color: Colors.white.withValues(alpha: 0.2),
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: const Icon(
                              Icons.school_rounded,
                              color: Colors.white,
                              size: 18,
                            ),
                          ),
                          const SizedBox(width: 8),
                          const Text(
                            AppConstants.schoolName,
                            style: TextStyle(
                              color: Colors.white,
                              fontSize: 14,
                              fontWeight: FontWeight.w700,
                              letterSpacing: 0.2,
                            ),
                          ),
                        ],
                      ),

                      // Logout / Exit Button
                      BouncingWidget(
                        onTap: _handleLogout,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 6,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.white.withValues(alpha: 0.15),
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                              color: Colors.white.withValues(alpha: 0.25),
                            ),
                          ),
                          child: const Row(
                            children: [
                              Icon(
                                Icons.logout_rounded,
                                color: Colors.white,
                                size: 14,
                              ),
                              SizedBox(width: 4),
                              Text(
                                'Keluar',
                                style: TextStyle(
                                  color: Colors.white,
                                  fontSize: 11,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                  const Spacer(),

                  // Student Title & Class Badge
                  if (_activeChild != null) ...[
                    Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                _activeChild!.nama,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 22,
                                  fontWeight: FontWeight.w800,
                                  letterSpacing: -0.5,
                                ),
                              ),
                              const SizedBox(height: 4),
                              Row(
                                children: [
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 8,
                                      vertical: 3,
                                    ),
                                    decoration: BoxDecoration(
                                      color: Colors.white.withValues(
                                        alpha: 0.25,
                                      ),
                                      borderRadius: BorderRadius.circular(8),
                                    ),
                                    child: Text(
                                      _activeChild!.namaKelas,
                                      style: const TextStyle(
                                        color: Colors.white,
                                        fontSize: 12,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  Text(
                                    'NIS: ${_activeChild!.nis}',
                                    style: TextStyle(
                                      color: Colors.white.withValues(
                                        alpha: 0.85,
                                      ),
                                      fontSize: 12,
                                      fontWeight: FontWeight.w500,
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 16),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildQuickActionsBar() {
    if (_activeChild == null) return const SizedBox.shrink();

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 6),
      child: Column(
        children: [
          // 1. Banner Ajukan Surat Izin / Sakit Mandiri
          BouncingWidget(
            onTap: () async {
              await Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => PengajuanSuratScreen(child: _activeChild!),
                ),
              );
            },
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
              decoration: BoxDecoration(
                gradient: const LinearGradient(
                  colors: [Color(0xFF4F46E5), Color(0xFF7C3AED)],
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                ),
                borderRadius: BorderRadius.circular(18),
                boxShadow: [
                  BoxShadow(
                    color: const Color(0xFF7C3AED).withValues(alpha: 0.3),
                    blurRadius: 12,
                    offset: const Offset(0, 4),
                  ),
                ],
              ),
              child: Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.2),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: const Icon(
                      Icons.note_add_rounded,
                      color: Colors.white,
                      size: 22,
                    ),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          _activeChild!.isActive
                              ? 'Ajukan Surat Izin / Sakit'
                              : 'Riwayat Surat',
                          style: const TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.bold,
                            color: Colors.white,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          _activeChild!.isActive
                              ? 'Kirim surat izin/sakit mandiri ke Wali Kelas'
                              : 'Pengajuan baru hanya untuk siswa aktif',
                          style: const TextStyle(
                            fontSize: 11,
                            color: Colors.white70,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const Icon(
                    Icons.arrow_forward_ios_rounded,
                    color: Colors.white,
                    size: 15,
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 10),

          // 2. Secondary Row: Riwayat Info & Chat Wali Kelas
          Row(
            children: [
              // Riwayat Notifikasi
              Expanded(
                child: BouncingWidget(
                  onTap: () {
                    Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) =>
                            WaliNotificationsScreen(child: _activeChild!),
                      ),
                    );
                  },
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 12,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(
                        color: _unreadNotifCount > 0
                            ? const Color(0xFF93C5FD)
                            : const Color(0xFFE2E8F0),
                        width: _unreadNotifCount > 0 ? 1.5 : 1,
                      ),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withValues(alpha: 0.03),
                          blurRadius: 8,
                          offset: const Offset(0, 2),
                        ),
                      ],
                    ),
                    child: Row(
                      children: [
                        Stack(
                          clipBehavior: Clip.none,
                          children: [
                            Container(
                              padding: const EdgeInsets.all(7),
                              decoration: BoxDecoration(
                                color: const Color(
                                  0xFF8B5CF6,
                                ).withValues(alpha: 0.12),
                                borderRadius: BorderRadius.circular(10),
                              ),
                              child: const Icon(
                                Icons.campaign_rounded,
                                color: Color(0xFF8B5CF6),
                                size: 18,
                              ),
                            ),
                            if (_unreadNotifCount > 0)
                              Positioned(
                                top: -2,
                                right: -2,
                                child: Container(
                                  width: 8,
                                  height: 8,
                                  decoration: const BoxDecoration(
                                    color: Color(0xFFEF4444),
                                    shape: BoxShape.circle,
                                  ),
                                ),
                              ),
                          ],
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  const Flexible(
                                    child: Text(
                                      'Notifikasi',
                                      style: TextStyle(
                                        fontSize: 12,
                                        fontWeight: FontWeight.bold,
                                        color: Color(0xFF1E293B),
                                      ),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                  if (_unreadNotifCount > 0) ...[
                                    const SizedBox(width: 4),
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 5,
                                        vertical: 1.5,
                                      ),
                                      decoration: BoxDecoration(
                                        color: const Color(0xFFEF4444),
                                        borderRadius: BorderRadius.circular(8),
                                      ),
                                      child: Text(
                                        '$_unreadNotifCount',
                                        style: const TextStyle(
                                          color: Colors.white,
                                          fontSize: 9,
                                          fontWeight: FontWeight.bold,
                                        ),
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                              Text(
                                _unreadNotifCount > 0
                                    ? '$_unreadNotifCount pengumuman baru'
                                    : 'Info resmi sekolah',
                                style: TextStyle(
                                  fontSize: 10,
                                  color: _unreadNotifCount > 0
                                      ? const Color(0xFF7C3AED)
                                      : const Color(0xFF64748B),
                                  fontWeight: _unreadNotifCount > 0
                                      ? FontWeight.bold
                                      : FontWeight.normal,
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 10),

              // Chat Wali Kelas
              Expanded(
                child: BouncingWidget(
                  onTap: () => _openWhatsApp(
                    _activeChild?.waliKelasNoHp,
                    _activeChild?.nama ?? '',
                  ),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 12,
                    ),
                    decoration: BoxDecoration(
                      color: const Color(0xFF10B981),
                      borderRadius: BorderRadius.circular(16),
                      boxShadow: [
                        BoxShadow(
                          color: const Color(0xFF10B981).withValues(alpha: 0.2),
                          blurRadius: 8,
                          offset: const Offset(0, 3),
                        ),
                      ],
                    ),
                    child: const Row(
                      children: [
                        Icon(Icons.chat_rounded, color: Colors.white, size: 18),
                        SizedBox(width: 8),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'Wali Kelas',
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.bold,
                                  color: Colors.white,
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              Text(
                                'Kirim pesan WA',
                                style: TextStyle(
                                  fontSize: 10,
                                  color: Colors.white70,
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _freshnessLabel(DateTime? fetchedAt, bool stale, String? error) {
    if (fetchedAt == null && !stale && error == null) {
      return const SizedBox.shrink();
    }
    final timestamp = fetchedAt == null
        ? 'Waktu pembaruan tidak tersedia'
        : '${DateFormat('dd MMM HH:mm', 'id_ID').format(SchoolClock.asWib(fetchedAt))} WIB';
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 10, 20, 0),
      child: Row(
        children: [
          Expanded(
            child: Text(
              stale ? 'Data terakhir $timestamp' : 'Diperbarui $timestamp',
              style: TextStyle(
                fontSize: 12,
                color: stale
                    ? const Color(0xFF92400E)
                    : const Color(0xFF475569),
              ),
            ),
          ),
          if (error != null)
            TextButton(
              onPressed: _refreshing ? null : _handleRefresh,
              child: const Text('Coba lagi'),
            ),
        ],
      ),
    );
  }

  Widget _buildLoadingCard({String? error, bool isMonthly = false}) {
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: const Color(0xFFE2E8F0)),
      ),
      child: Column(
        children: [
          if (isMonthly)
            Row(
              children: [
                IconButton(
                  onPressed: () => _handleMonthSwitch(
                    DateTime(_selectedMonth.year, _selectedMonth.month - 1),
                  ),
                  icon: const Icon(Icons.chevron_left),
                ),
                Expanded(
                  child: Text(
                    DateFormat('MMMM yyyy', 'id_ID').format(_selectedMonth),
                    textAlign: TextAlign.center,
                  ),
                ),
                IconButton(
                  onPressed:
                      DateTime(
                        _selectedMonth.year,
                        _selectedMonth.month + 1,
                      ).isAfter(SchoolClock.date())
                      ? null
                      : () => _handleMonthSwitch(
                          DateTime(
                            _selectedMonth.year,
                            _selectedMonth.month + 1,
                          ),
                        ),
                  icon: const Icon(Icons.chevron_right),
                ),
              ],
            ),
          if (_refreshing)
            const Padding(
              padding: EdgeInsets.all(24),
              child: CircularProgressIndicator(strokeWidth: 2.5),
            )
          else ...[
            Text(error ?? 'Data belum tersedia.', textAlign: TextAlign.center),
            TextButton(
              onPressed: _handleRefresh,
              child: const Text('Coba lagi'),
            ),
          ],
        ],
      ),
    );
  }
}
