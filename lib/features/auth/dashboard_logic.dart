import 'dart:async';
import 'package:flutter/material.dart';

import '../../core/constants.dart';
import '../../core/exceptions.dart';
import '../../core/refresh_scheduler.dart';
import '../../core/safe_log.dart';
import '../../data/models/models.dart';
import '../../data/repositories/repositories.dart';

/// Logic class for Dashboard using ChangeNotifier.
class DashboardLogic extends ChangeNotifier {
  final AuthRepository _authRepository = AuthRepository();
  final SuratRepository _suratRepository = SuratRepository();

  bool isLoading = true;
  String errorMessage = '';
  Guru? guruProfile;
  Map<String, List<String>> kelasDiampu = {};
  List<ClassSummary> summaryList = [];
  double attendanceRate = 0.0;
  int pendingSuratCount = 0;

  late final _poller = RefreshScheduler(
    () => loadDashboard(isBackground: true),
    const Duration(seconds: UiConstants.autoRefreshSeconds),
  );
  Future<void>? _request;
  bool _disposed = false;
  bool _loggingOut = false;
  int _pollCycles = 0;
  bool _pendingNeedsRefresh = true;

  int get totalSiswa =>
      summaryList.fold<int>(0, (sum, item) => sum + item.totalSiswa);
  int get totalHadir =>
      summaryList.fold<int>(0, (sum, item) => sum + item.totalPresent);

  Future<void> loadDashboard({
    bool isBackground = false,
    bool refreshAll = false,
  }) {
    if (_disposed || _loggingOut) return Future.value();
    if (_request != null) return _request!;
    final future = Future<void>.microtask(
      () => _loadDashboard(isBackground: isBackground, refreshAll: refreshAll),
    );
    _request = future;
    return future.whenComplete(() {
      if (identical(_request, future)) _request = null;
    });
  }

  Future<void> _loadDashboard({
    required bool isBackground,
    required bool refreshAll,
  }) async {
    if (_disposed || _loggingOut) return;
    final owner = _authRepository.currentUserId;
    bool current() =>
        !_disposed && !_loggingOut && _authRepository.currentUserId == owner;
    final full = !isBackground || refreshAll || guruProfile == null;
    if (full) {
      _pollCycles = 0;
    } else {
      _pollCycles++;
    }
    if (!isBackground) {
      isLoading = true;
      errorMessage = '';
      notifyListeners();
    }
    try {
      // Attendance remains live. Profile refreshes on entry, manual refresh,
      // route return and every sixth polling cycle.
      if (full || _pollCycles % 6 == 0) {
        final profile = await _authRepository.getCurrentGuruProfile();
        if (!current()) return;
        if (profile == null) {
          guruProfile = null;
          summaryList = [];
          kelasDiampu = {};
          pendingSuratCount = 0;
          attendanceRate = 0;
          throw AuthException(message: 'Profil guru belum tersedia.');
        }
        guruProfile = profile;
        kelasDiampu = profile.kelasDiampu ?? {};
      }
      if (!current() || owner == null) return;
      Future<void> loadSummary() async {
        final summaries = await _authRepository.getDashboardSummary();
        if (!current()) return;
        summaryList = summaries;
        attendanceRate = totalSiswa == 0 ? 0 : (totalHadir / totalSiswa) * 100;
      }

      Future<void> loadPending() async {
        if (!full && !_pendingNeedsRefresh && _pollCycles % 3 != 0) return;
        try {
          final count = await _suratRepository.getPendingSuratCount();
          if (!current()) return;
          pendingSuratCount = count;
          _pendingNeedsRefresh = false;
        } catch (_) {
          if (current()) _pendingNeedsRefresh = true;
          SafeLog.debug('dashboard_logic.pending_count_unavailable');
        }
      }

      await Future.wait([loadSummary(), loadPending()]);
      if (current()) errorMessage = '';
    } on AppException catch (e) {
      if (current() && (!isBackground || guruProfile == null)) {
        errorMessage = 'Gagal memuat data: ${e.message}';
      }
      SafeLog.debug('dashboard_logic.dashboard_error');
    } catch (_) {
      if (current() && (!isBackground || guruProfile == null)) {
        errorMessage = 'Gagal memuat data. Silakan coba lagi.';
      }
      SafeLog.debug('dashboard_logic.dashboard_error');
    } finally {
      if (current()) {
        isLoading = false;
        notifyListeners();
      }
    }
  }

  void startAutoRefresh({bool refresh = false}) {
    if (_disposed || _loggingOut || _poller.isActive) return;
    _poller.start();
    if (refresh) unawaited(_refreshAfterCurrent());
  }

  Future<void> _refreshAfterCurrent() async {
    await _request;
    if (_poller.isActive && !_disposed && !_loggingOut) {
      await loadDashboard(isBackground: true, refreshAll: true);
    }
  }

  void stopAutoRefresh() => _poller.stop();

  @override
  void dispose() {
    _disposed = true;
    stopAutoRefresh();
    super.dispose();
  }

  Future<void> logout() async {
    _loggingOut = true;
    stopAutoRefresh();
    await _authRepository.signOut();
  }
}
