import '../../core/safe_log.dart';
import '../../core/refresh_scheduler.dart';
import 'dart:async';
import 'package:flutter/material.dart';

import '../../core/constants.dart';
import '../../data/models/models.dart';
import '../../data/repositories/repositories.dart';
import '../../data/services/supabase_service.dart';

/// Logic class for Class (Kelas) screen using ChangeNotifier with search & status filter
class KelasLogic extends ChangeNotifier {
  final SiswaRepository _siswaRepository = SiswaRepository();

  // State Data
  List<SiswaWithAbsensi> _originalList = [];
  List<SiswaWithAbsensi> filteredList = [];

  bool isLoading = true;
  String errorMessage = '';

  // Filter State
  String selectedFilter =
      'all'; // 'all', 'hadir', 'terlambat', 'sakit_izin', 'alfa', 'belum'

  // Search State
  final TextEditingController searchController = TextEditingController();

  // Timer for auto-refresh
  late final _poller = RefreshScheduler(
    () => fetchData(isBackground: true),
    const Duration(seconds: UiConstants.autoRefreshSeconds),
  );
  Future<void>? _request;
  String? _requestClass;
  int _generation = 0;
  bool _disposed = false;
  bool _searchListening = false;

  // Current class name
  String currentClassName = '';

  void init(String namaKelas) {
    if (_disposed) return;
    if (currentClassName != namaKelas) {
      _generation++;
      _request = null;
      _originalList = [];
      filteredList = [];
      selectedFilter = 'all';
    }
    currentClassName = namaKelas;
    fetchData();
    if (!_searchListening) {
      searchController.addListener(_applyFilters);
      _searchListening = true;
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _generation++;
    _poller.stop();
    searchController.removeListener(_applyFilters);
    searchController.dispose();
    super.dispose();
  }

  void startAutoRefresh({bool refresh = false}) {
    if (_disposed || _poller.isActive) return;
    _poller.start();
    if (refresh) unawaited(_refreshAfterCurrent());
  }

  void stopAutoRefresh() => _poller.stop();

  Future<void> _refreshAfterCurrent() async {
    await _request;
    if (!_disposed && _poller.isActive) await fetchData(isBackground: true);
  }

  void setFilter(String filter) {
    selectedFilter = filter;
    _applyFilters();
  }

  void _applyFilters() {
    if (_disposed) return;
    final query = searchController.text.toLowerCase().trim();

    filteredList = _originalList.where((s) {
      // 1. Check search query
      final matchesQuery =
          query.isEmpty || s.nama.toLowerCase().contains(query);
      if (!matchesQuery) return false;

      // 2. Check status filter
      if (selectedFilter == 'all') return true;

      final status = s.statusAbsensi?.toLowerCase();
      if (selectedFilter == 'hadir') {
        return s.arrivedPresent;
      } else if (selectedFilter == 'terlambat') {
        return s.arrivedLate;
      } else if (selectedFilter == 'sakit_izin') {
        return status == 'sakit' || status == 'izin';
      } else if (selectedFilter == 'alfa') {
        return status == 'alfa';
      } else if (selectedFilter == 'belum') {
        return status == null;
      }
      return true;
    }).toList();

    notifyListeners();
  }

  // Count Getters for quick badges
  int get totalCount => _originalList.length;
  int get hadirCount => _originalList.where((s) => s.arrivedPresent).length;
  int get terlambatCount => _originalList.where((s) => s.arrivedLate).length;
  int get sakitIzinCount => _originalList
      .where((s) => s.statusAbsensi == 'sakit' || s.statusAbsensi == 'izin')
      .length;
  int get alfaCount =>
      _originalList.where((s) => s.statusAbsensi == 'alfa').length;

  Future<void> fetchData({bool isBackground = false}) {
    if (_disposed || currentClassName.isEmpty) return Future.value();
    final name = currentClassName;
    if (_requestClass == name && _request != null) return _request!;
    final generation = ++_generation;
    final owner = supabaseService.currentUserId;
    _requestClass = name;
    final future = Future<void>.microtask(
      () => _fetchData(name, generation, owner, isBackground),
    );
    _request = future;
    return future.whenComplete(() {
      if (identical(_request, future)) _request = null;
    });
  }

  Future<void> _fetchData(
    String name,
    int generation,
    String? owner,
    bool isBackground,
  ) async {
    bool current() =>
        !_disposed &&
        generation == _generation &&
        currentClassName == name &&
        supabaseService.currentUserId == owner &&
        owner != null;
    if (!current()) return;
    if (!isBackground) {
      isLoading = true;
      errorMessage = '';
      notifyListeners();
    }

    try {
      final dataList = await _siswaRepository.getStudentsByClassToday(name);
      if (!current()) return;

      // Sort by name alphabetically
      dataList.sort((a, b) => a.nama.compareTo(b.nama));

      // Assign sequential number
      for (int i = 0; i < dataList.length; i++) {
        dataList[i] = dataList[i].copyWith(no: i + 1);
      }

      _originalList = dataList;
      _applyFilters();
    } catch (e) {
      if (current() && !isBackground) {
        errorMessage = 'Gagal memuat data. Silakan coba lagi.';
      }
      SafeLog.debug('kelas_logic.error_kelaslogic');
    } finally {
      if (current()) {
        isLoading = false;
        notifyListeners();
      }
    }
  }

  /// Get status display text
  String getStatusDisplay(SiswaWithAbsensi item) {
    if (item.statusAbsensi == null) return 'Belum Absen';
    final st = item.statusAbsensi!.toLowerCase();
    if (st == 'hadir') return 'Hadir';
    if (st == 'terlambat') return 'Terlambat';
    if (st == 'sakit') return 'Sakit';
    if (st == 'izin') return 'Izin';
    if (st == 'alfa') return 'Alfa';
    if (st == 'pulang') return item.arrivedLate ? 'Pulang (Telat)' : 'Pulang';
    return item.statusAbsensi!.toUpperCase();
  }

  /// Get status color
  Color getStatusColor(SiswaWithAbsensi item) {
    if (item.statusAbsensi == null) return const Color(0xFF94A3B8);
    return StatusColors.getAttendanceColor(item.statusAbsensi);
  }
}
