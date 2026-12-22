import 'dart:convert';

import 'package:app_absensi_mts/core/constants.dart';
import 'package:app_absensi_mts/core/ui/bouncing_widget.dart';
import 'package:app_absensi_mts/data/models/wali_murid_models.dart';
import 'package:app_absensi_mts/data/services/secure_storage_service.dart';
import 'package:app_absensi_mts/data/services/wali_storage_service.dart';
import 'package:app_absensi_mts/features/auth/form_login.dart';
import 'package:app_absensi_mts/features/auth/dashboard_screen.dart';
import 'package:app_absensi_mts/features/kelas/kelas_screen.dart';
import 'package:app_absensi_mts/features/scanner/scan_dashboard_screen.dart';
import 'package:app_absensi_mts/features/wali/wali_dashboard_screen.dart';
import 'package:app_absensi_mts/features/wali/widgets/live_attendance_card.dart';
import 'package:app_absensi_mts/features/wali/widgets/monthly_stats_card.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'support/test_backend.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late TestBackend backend;

  setUp(() async {
    await initializeDateFormatting('id_ID');
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    backend = TestBackend();
    await Supabase.initialize(
      url: TestBackend.url,
      anonKey: 'synthetic-key',
      httpClient: backend.client,
      authOptions: const FlutterAuthClientOptions(
        autoRefreshToken: false,
        authFlowType: AuthFlowType.implicit,
        localStorage: SecureSessionStorage(),
      ),
    );
  });

  tearDown(() async {
    await SecureUserPreferences.clearPrivateCache();
    await Supabase.instance.dispose();
    expect(backend.unexpectedRequests, isEmpty);
  });

  for (final scale in [1.0, 1.5, 2.0]) {
    testWidgets('U01/U04: both login modes fit 360px at $scale text', (
      tester,
    ) async {
      configureDisplay(tester, scale);
      await tester.pumpWidget(const MaterialApp(home: LoginScreen()));
      await tester.pumpAndSettle();
      final visibility = find.byTooltip('Tampilkan kata sandi');
      await tester.ensureVisible(visibility);
      await tester.tap(visibility);
      await tester.pumpAndSettle();
      expect(find.byTooltip('Sembunyikan kata sandi'), findsOneWidget);
      final submit = find.text('MASUK');
      await tester.ensureVisible(submit);
      await tester.tap(submit);
      await tester.pumpAndSettle();
      expect(find.text('Kata sandi tidak boleh kosong'), findsOneWidget);
      await tester.ensureVisible(find.text('Wali Murid'));
      await tester.tap(find.text('Wali Murid'));
      await tester.pumpAndSettle();
      final field = find.widgetWithText(TextFormField, 'Kontak');
      await tester.ensureVisible(field);
      await tester.enterText(field, 'wali@example.test');
      tester.view.viewInsets = const FakeViewPadding(bottom: 260);
      addTearDown(tester.view.resetViewInsets);
      await frames(tester);
      final send = find.text('KIRIM KODE OTP');
      await tester.ensureVisible(send);
      expect(send.hitTestable(), findsOneWidget);
      await tester.tap(send);
      await frames(tester);
      expect(backend.requests.map((request) => request.url.path), [
        '/auth/v1/otp',
      ]);
      expect(find.text('Kode OTP'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('U02: long date and attendance times fit at 200%', (
    tester,
  ) async {
    configureDisplay(tester, 2);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: LiveAttendanceCard(
              attendance: TodayAttendance(
                id: 1,
                siswaId: 1,
                tanggal: DateTime(2026, 11, 22),
                status: AttendanceStatus.terlambat,
                waktuMasuk: '07:30:00',
                waktuPulang: '14:00:00',
                hasScannedMasuk: true,
                hasScannedPulang: true,
                isLate: true,
                lateMinutes: 30,
              ),
              namaSiswa: 'Anak Uji',
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(seconds: 2));
    expect(tester.takeException(), isNull);
  });

  testWidgets('U03: bouncing action exposes button semantics', (tester) async {
    final semantics = tester.ensureSemantics();
    var taps = 0;
    try {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Column(
              children: [
                BouncingWidget(
                  selected: true,
                  onTap: () => taps++,
                  child: const Text('Buka'),
                ),
                const BouncingWidget(child: Text('Nonaktif')),
              ],
            ),
          ),
        ),
      );
      final node = tester.getSemantics(find.text('Buka'));
      expect(node.flagsCollection.isButton, isTrue);
      expect(node.flagsCollection.isSelected, isTrue);
      expect(node.flagsCollection.isEnabled, isTrue);
      final disabled = tester.getSemantics(find.text('Nonaktif'));
      expect(disabled.flagsCollection.hasEnabledState, isTrue);
      expect(disabled.flagsCollection.isEnabled, isFalse);
      expect(
        disabled.getSemanticsData().hasAction(SemanticsAction.tap),
        isFalse,
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(taps, 1);
      await tester.tap(find.text('Nonaktif'));
      expect(taps, 1);
    } finally {
      semantics.dispose();
    }
  });

  testWidgets(
    'U02: parent dashboard exposes add child and monthly overview at 200%',
    (tester) async {
      configureDisplay(tester, 2);
      backend.role = 'wali_murid';
      backend.linkedChildren = [
        {...TestBackend.child, 'nama': 'Siswa Uji Dengan Nama Panjang'},
        {
          ...TestBackend.child,
          'id': TestBackend.childId + 1,
          'nama': 'Anak Kedua',
        },
      ];
      await Supabase.instance.client.auth.recoverSession(
        jsonEncode(backend.session),
      );
      try {
        await waliStorageService.replaceSavedChildren(
          backend.linkedChildren!.map(ChildProfile.fromJson).toList(),
        );
        await tester.pumpWidget(const MaterialApp(home: WaliDashboardScreen()));
        await frames(tester);
        expect(find.text('Tambah Anak'), findsOneWidget);
        await tester.ensureVisible(find.text('Tambah Anak'));
        expect(find.text('Tambah Anak').hitTestable(), findsOneWidget);
        expect(find.byType(MonthlyStatsCard), findsOneWidget);
        await tester.ensureVisible(find.text('Rekap & Tren Kehadiran'));
        await frames(tester);
        final chart = find.text('Grafik Garis');
        await tester.ensureVisible(chart);
        await tester.tap(chart);
        await frames(tester);
        expect(find.text('Tren Mingguan'), findsOneWidget);
        final week = find.widgetWithText(ChoiceChip, 'Mgg 1');
        await tester.ensureVisible(week);
        await tester.tap(week);
        await frames(tester);
        expect(find.text('Mgg 1: Belum ada data'), findsOneWidget);
        expect(tester.takeException(), isNull);
      } finally {
        await disposeScreen(tester);
      }
    },
  );

  testWidgets('U05: teacher summary and class list remain readable at 200%', (
    tester,
  ) async {
    configureDisplay(tester, 2);
    backend.classStudents = [
      {
        'id': 1,
        'nis': 'UJI-1',
        'nama': 'Siswa Uji Nama Panjang',
        'status_absensi': 'terlambat',
        'jam_masuk': '07:30:00',
        'keterangan': 'Catatan absensi siswa uji',
      },
      {
        'id': 2,
        'nis': 'UJI-2',
        'nama': 'Siswa Uji Kedua',
        'status_absensi': 'sakit',
      },
    ];
    await Supabase.instance.client.auth.recoverSession(
      jsonEncode(backend.session),
    );
    try {
      await tester.pumpWidget(const MaterialApp(home: DashboardScreen()));
      await frames(tester);
      await tester.scrollUntilVisible(
        find.text('Ringkasan Kelas Hari Ini'),
        220,
      );
      expect(find.text('Ringkasan Kelas Hari Ini'), findsOneWidget);
      await tester.scrollUntilVisible(find.text('Kelas Uji'), 140);
      await tester.tap(find.text('Kelas Uji'));
      await frames(tester);
      expect(find.byType(KelasScreen), findsOneWidget);
      expect(find.text('Siswa Uji Nama Panjang'), findsOneWidget);
      expect(
        find.byTooltip('Edit absensi Siswa Uji Nama Panjang'),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    } finally {
      await disposeScreen(tester);
    }
  });

  testWidgets('Admin dashboard shows ready state and scrollable scan control', (
    tester,
  ) async {
    configureDisplay(tester, 2);
    await tester.pumpWidget(const MaterialApp(home: ScanDashboardScreen()));
    await tester.pumpAndSettle();
    expect(find.text('Siap memindai QR siswa'), findsOneWidget);
    final scan = find.text('MULAI SCAN');
    await tester.ensureVisible(scan);
    expect(scan.hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  test('U05: status foregrounds meet 4.5:1 on white and tinted surfaces', () {
    for (final entry in StatusColors.attendanceTextColors.entries) {
      final accent = StatusColors.getAttendanceColor(entry.key);
      final tint = Color.alphaBlend(
        accent.withValues(alpha: 0.12),
        Colors.white,
      );
      final foreground = entry.value;
      expect(
        contrast(foreground, Colors.white),
        greaterThanOrEqualTo(4.5),
        reason: entry.key,
      );
      expect(
        contrast(foreground, tint),
        greaterThanOrEqualTo(4.5),
        reason: entry.key,
      );
      final summaryTint = Color.alphaBlend(
        foreground.withValues(alpha: 0.08),
        Colors.white,
      );
      expect(
        contrast(foreground, summaryTint),
        greaterThanOrEqualTo(4.5),
        reason: entry.key,
      );
    }
  });
}

double contrast(Color foreground, Color background) =>
    (background.computeLuminance() + 0.05) /
    (foreground.computeLuminance() + 0.05);

Future<void> frames(WidgetTester tester) async {
  for (var i = 0; i < 20; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> disposeScreen(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  final clear = SecureUserPreferences.clearPrivateCache();
  await frames(tester);
  await clear;
}

void configureDisplay(WidgetTester tester, double scale) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(360, 720);
  tester.platformDispatcher.textScaleFactorTestValue = scale;
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
}
