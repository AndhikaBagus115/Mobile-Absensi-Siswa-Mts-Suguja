import 'dart:async';
import 'dart:convert';

import 'package:app_absensi_mts/core/constants.dart';
import 'package:app_absensi_mts/data/models/class_summary.dart';
import 'package:app_absensi_mts/data/models/wali_murid_models.dart';
import 'package:app_absensi_mts/data/repositories/wali_repository.dart';
import 'package:app_absensi_mts/data/services/secure_storage_service.dart';
import 'package:app_absensi_mts/data/services/wali_storage_service.dart';
import 'package:app_absensi_mts/features/wali/wali_dashboard_screen.dart';
import 'package:app_absensi_mts/features/wali/widgets/child_switcher_bar.dart';
import 'package:app_absensi_mts/features/wali/widgets/live_attendance_card.dart';
import 'package:app_absensi_mts/features/wali/widgets/monthly_stats_card.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'support/test_backend.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late TestBackend backend;
  final schoolDate = DateTime.now().toUtc().add(const Duration(hours: 7));
  final date = DateTime.utc(schoolDate.year, schoolDate.month, schoolDate.day);
  final day = date.toIso8601String().split('T').first;
  const a = TestBackend.childId;
  const b = a + 1;
  Map<String, dynamic> row(
    int child, {
    String? date,
    String status = 'pulang',
  }) => {
    'id': child,
    'siswa_id': child,
    'tanggal': date ?? day,
    'status': status,
    'waktu_masuk': '07:15:00',
    'waktu_pulang': '14:00:00',
    'is_late': true,
    'late_minutes': 15,
    'source': 'scan',
  };
  http.Response response(http.Request r, Object? data, [int status = 200]) =>
      http.Response(
        jsonEncode(data),
        status,
        request: r,
        headers: {'content-type': 'application/json'},
      );
  bool daily(http.Request r) =>
      r.url.queryParameters['tanggal']?.startsWith('eq.') ?? false;
  int childId(http.Request r) =>
      int.parse(r.url.queryParameters['siswa_id']!.substring(3));
  String queryDay(http.Request r) => r.url.queryParametersAll['tanggal']!
      .firstWhere(
        (value) => value.startsWith('eq.') || value.startsWith('gte.'),
      )
      .split('.')
      .last;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    await initializeDateFormatting('id_ID');
    backend = TestBackend()..role = 'wali_murid';
    backend.linkedChildren = [
      TestBackend.child,
      {...TestBackend.child, 'id': b, 'nama': 'Anak B'},
    ];
    await Supabase.initialize(
      url: TestBackend.url,
      anonKey: 'synthetic-test-key',
      debug: false,
      httpClient: backend.client,
      authOptions: const FlutterAuthClientOptions(
        autoRefreshToken: false,
        detectSessionInUri: false,
        authFlowType: AuthFlowType.implicit,
        localStorage: SecureSessionStorage(),
      ),
    );
    await Supabase.instance.client.auth.recoverSession(
      jsonEncode(backend.session),
    );
  });
  tearDown(() async {
    await SecureUserPreferences.clearPrivateCache();
    await Supabase.instance.dispose();
    expect(backend.unexpectedRequests, isEmpty);
  });

  test('C04: cache round trip retains lateness after checkout', () {
    final record = TodayAttendance(
      id: 1,
      siswaId: a,
      tanggal: date,
      status: AttendanceStatus.pulang,
      waktuMasuk: '07:15:00',
      waktuPulang: '14:00:00',
      isLate: true,
      lateMinutes: 15,
    );
    final restored = TodayAttendance.fromJson(record.toJson());
    expect(restored.isLate, isTrue);
    expect(restored.lateMinutes, 15);
  });

  test('C04: monthly stats retain lateness of checked-out child', () async {
    backend.attendanceResponder = (r) async => response(r, [row(a)]);
    final stats = await WaliRepository().getMonthlyAttendanceStats(
      siswaId: a,
      month: date.month,
      year: date.year,
    );
    expect(stats.totalTerlambat, 1);
    expect(stats.totalHadir, 0);
    expect(stats.totalKehadiran, 1);
  });

  test('C04: teacher checkout overlap is only counted once', () {
    final summary = ClassSummary.fromJson({
      'nama_kelas': 'Uji',
      'total_siswa': 2,
      'hadir': 1,
      'terlambat': 1,
      'pulang': 1,
      'pulang_terlambat': 1,
    });
    expect(summary.onTimeCount, 1);
    expect(summary.totalPresent, 2);
    expect(summary.attendanceRate, 100);
  });

  test(
    'C06: old monthly cache cannot supply previous checkout statistics',
    () async {
      final prefs = await SecureUserPreferences.getInstance();
      await prefs.setString(
        'cache_month_stats_${a}_${date.month}_${date.year}',
        jsonEncode(
          MonthlyAttendanceStats.empty(date.month, date.year).toJson(),
        ),
      );
      expect(
        await waliStorageService.getCachedMonthlyStats(
          a,
          date.month,
          date.year,
        ),
        isNull,
      );
    },
  );

  test('C06: yesterday cache cannot appear as today', () async {
    await waliStorageService.cacheTodayAttendance(
      a,
      TodayAttendance(
        id: 1,
        siswaId: a,
        tanggal: date.subtract(const Duration(days: 1)),
        status: AttendanceStatus.hadir,
      ),
    );
    expect(await waliStorageService.getCachedTodayAttendance(a), isNull);
  });

  test('C06: failed reads are errors instead of empty attendance', () async {
    backend.attendanceResponder = (r) async => response(r, {
      'code': 'PGRST000',
      'message': 'Synthetic unavailable',
    }, 503);
    await expectLater(WaliRepository().getTodayAttendance(a), throwsException);
    await expectLater(
      WaliRepository().getMonthlyAttendanceStats(
        siswaId: a,
        month: date.month,
        year: date.year,
      ),
      throwsException,
    );
  });

  Future<void> frames(WidgetTester tester) async {
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 60));
    }
  }

  void scenario(String name, Future<void> Function(WidgetTester) body) {
    testWidgets(name, (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(800, 1400);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      try {
        await body(tester);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        final clear = SecureUserPreferences.clearPrivateCache();
        await frames(tester);
        await clear;
      }
    });
  }

  scenario(
    'D02: recorded manual presence is displayed without invented scan time',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: LiveAttendanceCard(
              namaSiswa: 'Anak Uji',
              attendance: TodayAttendance(
                id: 1,
                siswaId: a,
                tanggal: date,
                status: AttendanceStatus.hadir,
              ),
            ),
          ),
        ),
      );
      await frames(tester);
      expect(find.textContaining('Menunggu Presensi'), findsNothing);
      expect(
        find.textContaining('divalidasi guru', findRichText: true),
        findsWidgets,
      );
    },
  );

  scenario(
    'C06: failed refresh retains last successful values and shows retry',
    (tester) async {
      var offline = false;
      backend.attendanceResponder = (r) async => offline
          ? response(r, {
              'code': 'PGRST000',
              'message': 'Synthetic offline',
            }, 503)
          : response(
              r,
              daily(r)
                  ? row(a, date: queryDay(r))
                  : [row(a, date: queryDay(r))],
            );
      await waliStorageService.replaceSavedChildren([
        ChildProfile.fromJson(TestBackend.child),
      ]);
      await tester.pumpWidget(const MaterialApp(home: WaliDashboardScreen()));
      await frames(tester);
      offline = true;
      tester
          .widget<LiveAttendanceCard>(find.byType(LiveAttendanceCard))
          .onRefresh!();
      await frames(tester);
      expect(find.textContaining(RegExp(r'^Data terakhir \d')), findsWidgets);
      expect(
        tester
            .widget<LiveAttendanceCard>(find.byType(LiveAttendanceCard))
            .attendance
            .status,
        AttendanceStatus.pulang,
      );
      expect(
        tester
            .widget<MonthlyStatsCard>(find.byType(MonthlyStatsCard))
            .stats
            .totalTerlambat,
        1,
      );
      expect(find.text('Coba lagi'), findsWidgets);
      offline = false;
      tester
          .widget<LiveAttendanceCard>(find.byType(LiveAttendanceCard))
          .onRefresh!();
      await frames(tester);
      expect(find.textContaining('Data terakhir'), findsNothing);
    },
  );

  scenario('C05: late response for old child cannot replace active child', (
    tester,
  ) async {
    final block = Completer<void>();
    var holdA = false;
    backend.attendanceResponder = (r) async {
      final id = childId(r);
      if (id == a && holdA) await block.future;
      final item = row(id, date: queryDay(r));
      return response(r, daily(r) ? item : [item]);
    };
    await waliStorageService.replaceSavedChildren(
      backend.linkedChildren!.map(ChildProfile.fromJson).toList(),
    );
    await tester.pumpWidget(const MaterialApp(home: WaliDashboardScreen()));
    await frames(tester);
    holdA = true;
    tester
        .widget<LiveAttendanceCard>(find.byType(LiveAttendanceCard))
        .onRefresh!();
    await frames(tester);
    final switcher = tester.widget<ChildSwitcherBar>(
      find.byType(ChildSwitcherBar),
    );
    switcher.onChildSelected(switcher.children.last);
    await frames(tester);
    block.complete();
    await frames(tester);
    expect(
      tester
          .widget<LiveAttendanceCard>(find.byType(LiveAttendanceCard))
          .attendance
          .siswaId,
      b,
    );
  });

  scenario('C05: late old-month response cannot replace new-month summary', (
    tester,
  ) async {
    final block = Completer<void>();
    var hold = false;
    backend.attendanceResponder = (r) async {
      if (!daily(r) && hold) await block.future;
      return response(
        r,
        daily(r) ? row(a, date: queryDay(r)) : [row(a, date: queryDay(r))],
      );
    };
    await waliStorageService.replaceSavedChildren([
      ChildProfile.fromJson(TestBackend.child),
    ]);
    await tester.pumpWidget(const MaterialApp(home: WaliDashboardScreen()));
    await frames(tester);
    hold = true;
    tester
        .widget<LiveAttendanceCard>(find.byType(LiveAttendanceCard))
        .onRefresh!();
    await frames(tester);
    hold = false;
    final card = tester.widget<MonthlyStatsCard>(find.byType(MonthlyStatsCard));
    final previous = DateTime(date.year, date.month - 1);
    card.onMonthChanged(previous);
    await frames(tester);
    block.complete();
    await frames(tester);
    final selected = tester.widget<MonthlyStatsCard>(
      find.byType(MonthlyStatsCard),
    );
    expect(selected.stats.bulan, previous.month);
    expect(selected.stats.tahun, previous.year);
  });
}
