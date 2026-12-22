import 'dart:convert';

import 'package:app_absensi_mts/core/ui/screen_activity.dart';
import 'package:app_absensi_mts/data/models/wali_murid_models.dart';
import 'package:app_absensi_mts/data/services/secure_storage_service.dart';
import 'package:app_absensi_mts/data/services/wali_storage_service.dart';
import 'package:app_absensi_mts/features/wali/wali_dashboard_screen.dart';
import 'package:app_absensi_mts/features/wali/pengajuan_surat_screen.dart';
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
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    await initializeDateFormatting('id_ID');
    backend = TestBackend()..role = 'wali_murid';
    await Supabase.initialize(
      url: TestBackend.url,
      anonKey: 'synthetic-key',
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

  testWidgets(
    'C11: parent monthly and inbox polls are selective and hidden routes stop requests',
    (tester) async {
      var checkedOut = false;
      backend.attendanceResponder = (request) async {
        final filters = request.url.queryParametersAll['tanggal']!;
        final daily = filters.any((v) => v.startsWith('eq.'));
        final date = filters
            .firstWhere((v) => v.startsWith(daily ? 'eq.' : 'gte.'))
            .split('.')
            .last;
        final row = {
          'id': 9001,
          'siswa_id': TestBackend.childId,
          'tanggal': date,
          'status': checkedOut ? 'pulang' : 'hadir',
          'waktu_masuk': '07:00:00',
          'waktu_pulang': checkedOut ? '14:00:00' : null,
          'source': 'scan',
          'is_late': false,
          'late_minutes': 0,
        };
        return http.Response(
          jsonEncode(daily ? row : [row]),
          200,
          request: request,
          headers: {'content-type': 'application/json'},
        );
      };
      int path(String value) =>
          backend.requests.where((r) => r.url.path == value).length;
      int attendance(bool daily) => backend.requests
          .where(
            (r) =>
                r.url.path == '/rest/v1/absensi' &&
                r.url.queryParametersAll['tanggal']!.any(
                  (v) => v.startsWith(daily ? 'eq.' : 'gte.'),
                ),
          )
          .length;
      Future<void> frames() async {
        for (var i = 0; i < 20; i++) {
          await tester.pump(const Duration(milliseconds: 60));
        }
      }

      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(800, 1400);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      try {
        await waliStorageService.replaceSavedChildren([
          ChildProfile.fromJson(TestBackend.child),
        ]);
        await tester.pumpWidget(
          MaterialApp(
            navigatorObservers: [screenRouteObserver],
            home: const WaliDashboardScreen(),
          ),
        );
        await frames();
        expect(attendance(true), 1);
        expect(attendance(false), 1);
        for (var i = 0; i < 6; i++) {
          await tester.pump(const Duration(seconds: 10));
          await frames();
        }
        debugPrint(
          'Parent initial + six polls: daily=${attendance(true)}, monthly=${attendance(false)}, inbox=${path('/rest/v1/rpc/siab_child_push_inbox')}, announcements=${path('/rest/v1/pengumuman')}, profile=${path('/rest/v1/rpc/siab_my_children')}',
        );
        expect(attendance(true), 7);
        expect(attendance(false), 2);
        expect(path('/rest/v1/rpc/siab_child_push_inbox'), 3);
        expect(path('/rest/v1/pengumuman'), 3);
        expect(path('/rest/v1/rpc/siab_my_children'), 2);
        // A changed daily classification refreshes this month's statistics early.
        checkedOut = true;
        await tester.pump(const Duration(seconds: 10));
        await frames();
        expect(attendance(false), 3);
        final navigator = tester.state<NavigatorState>(find.byType(Navigator));
        navigator.push(
          MaterialPageRoute<void>(
            builder: (_) => const Scaffold(body: Text('Covered')),
          ),
        );
        await frames();
        final before = backend.requests.length;
        await tester.pump(const Duration(seconds: 30));
        await frames();
        expect(backend.requests.length, before);
        navigator.pop();
        await frames();
        expect(attendance(true), 9);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        final clear = SecureUserPreferences.clearPrivateCache();
        await frames();
        await clear;
      }
    },
  );
  testWidgets(
    'C11: parent letter history is loaded only when the history tab opens',
    (tester) async {
      Future<void> frames() async {
        for (var i = 0; i < 20; i++) {
          await tester.pump(const Duration(milliseconds: 60));
        }
      }

      try {
        await tester.pumpWidget(
          MaterialApp(
            home: PengajuanSuratScreen(
              child: ChildProfile.fromJson(TestBackend.child),
            ),
          ),
        );
        await frames();
        const path = '/rest/v1/surat';
        expect(backend.requests.where((r) => r.url.path == path), isEmpty);
        await tester.tap(find.text('Riwayat Surat'));
        await frames();
        final history = backend.requests
            .where((r) => r.url.path == path)
            .toList();
        expect(history, hasLength(1));
        expect(history.single.url.queryParameters['limit'], '41');
        expect(
          history.single.url.queryParameters['siswa_id'],
          'eq.${TestBackend.childId}',
        );
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        final clear = SecureUserPreferences.clearPrivateCache();
        await frames();
        await clear;
      }
    },
  );
}
