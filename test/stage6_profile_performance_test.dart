import 'dart:async';
import 'dart:convert';

import 'package:app_absensi_mts/data/repositories/auth_repository.dart';
import 'package:app_absensi_mts/data/repositories/surat_repository.dart';
import 'package:app_absensi_mts/data/services/secure_storage_service.dart';
import 'package:app_absensi_mts/features/auth/dashboard_logic.dart';
import 'package:app_absensi_mts/features/auth/dashboard_screen.dart';
import 'package:app_absensi_mts/features/kelas/kelas_logic.dart';
import 'package:app_absensi_mts/features/kelas/kelas_screen.dart';
import 'package:app_absensi_mts/features/profil/profil_guru_screen.dart';
import 'package:app_absensi_mts/features/persetujuan_surat/persetujuan_surat_screen.dart';
import 'package:app_absensi_mts/core/ui/screen_activity.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'support/test_backend.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Stage6Backend backend;
  setUp(() async {
    await initializeDateFormatting('id_ID');
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    backend = _Stage6Backend();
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
      jsonEncode(TestBackend().session),
    );
  });
  tearDown(() async {
    await SecureUserPreferences.clearPrivateCache();
    await Supabase.instance.dispose();
    expect(backend.unexpected, isEmpty);
  });

  test(
    'C09: explicit empty phone and photo clear persisted profile fields',
    () async {
      final repo = AuthRepository();
      await repo.updateProfile(nama: 'Guru Uji', noHp: ' ', fotoUrl: '');
      expect(backend.profile['no_hp'], isNull);
      expect(backend.profile['foto_url'], isNull);
      expect(backend.profile['avatar_url'], isNull);
      final stored = await repo.getCurrentGuruProfile();
      expect(stored!.displayAvatarUrl, isNull);
    },
  );

  test(
    'C11: count 1250 pending letters without downloading the first 1000 rows',
    () async {
      final count = await SuratRepository().getPendingSuratCount();
      // The synthetic backend caps list reads at 1000, as a hosted project may.
      debugPrint(
        'Pending count: $count, downloaded rows: ${backend.downloadedLetters}',
      );
      expect(count, 1250);
      expect(backend.downloadedLetters, 0);
      expect(backend.requests, hasLength(1));
    },
  );

  test('C11: concurrent teacher refresh shares one request', () async {
    final logic = DashboardLogic();
    addTearDown(logic.dispose);
    backend.summaryGate = Completer<void>();
    final a = logic.loadDashboard();
    await backend.summaryStarted.future;
    final b = logic.loadDashboard(isBackground: true);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    backend.summaryGate!.complete();
    await Future.wait([a, b]);
    final summaryRequests = backend.count('/rest/v1/rpc/siab_guru_dashboard');
    debugPrint('Concurrent dashboard summary requests: $summaryRequests');
    expect(summaryRequests, 1);
    expect(backend.count('/rest/v1/guru'), 1);
  });

  test(
    'C11: class refresh completes safely after notifier is disposed',
    () async {
      final logic = KelasLogic();
      backend.classGate = Completer<void>();
      logic.currentClassName = '9A';
      final request = logic.fetchData();
      await backend.classStarted.future;
      logic.dispose();
      backend.classGate!.complete();
      await expectLater(request, completes);
    },
  );
  test(
    'C09: omitted fields retain values and legacy single photo column can clear',
    () async {
      final repo = AuthRepository();
      final unchanged = await repo.updateProfile(nama: 'Nama Baru');
      expect(unchanged.noHp, '081234567890');
      expect(unchanged.displayAvatarUrl, 'https://example.invalid/avatar.jpg');
      expect(jsonDecode(backend.requests.last.body), {'nama': 'Nama Baru'});
      backend.profile.remove('avatar_url');
      final cleared = await repo.updateProfile(
        nama: 'Nama Baru',
        changeNoHp: true,
        changeAvatar: true,
      );
      expect(cleared.noHp, isNull);
      expect(cleared.displayAvatarUrl, isNull);
      expect(jsonDecode(backend.requests.last.body), {
        'nama': 'Nama Baru',
        'no_hp': null,
        'foto_url': null,
      });
    },
  );

  test(
    'C09: denied or unconfirmed updates never fall back to a partial save',
    () async {
      final repo = AuthRepository();
      backend.rejectProfile = true;
      await expectLater(
        repo.updateProfile(
          nama: 'Guru Uji',
          changeNoHp: true,
          changeAvatar: true,
        ),
        throwsException,
      );
      expect(backend.requests.where((r) => r.method == 'PATCH'), hasLength(1));
      expect(backend.profile['no_hp'], '081234567890');
      backend.rejectProfile = false;
      backend.ignoreProfileWrite = true;
      await expectLater(
        repo.updateProfile(nama: 'Guru Uji', changeNoHp: true),
        throwsException,
      );
      expect(backend.profile['no_hp'], '081234567890');
    },
  );

  test(
    'C11: letter pages use date and ID cursor with bounded results',
    () async {
      final repo = SuratRepository();
      final first = await repo.getDaftarPengajuanGuru(
        kelasId: 1,
        statusFilter: 'menunggu',
        pageSize: 40,
      );
      expect(first, hasLength(41));
      final cursor = first[39];
      final second = await repo.getDaftarPengajuanGuru(
        kelasId: 1,
        statusFilter: 'menunggu',
        pageSize: 40,
        before: cursor,
      );
      expect(second.first.id, cursor.id - 1);
      expect(
        first
            .take(40)
            .map((item) => item.id)
            .toSet()
            .intersection(second.map((item) => item.id).toSet()),
        isEmpty,
      );
      final query = backend.requests.last.url.queryParameters;
      expect(query['limit'], '41');
      expect(query['siswa.kelas_id'], 'eq.1');
      expect(query['status'], 'eq.menunggu');
      expect(query['order'], 'tanggal.desc.nullslast,id.desc.nullslast');
      final history = await repo.getRiwayatSuratBySiswa(9001, pageSize: 40);
      expect(history, hasLength(41));
      expect(backend.requests.last.url.queryParameters['siswa_id'], 'eq.9001');
    },
  );

  test(
    'C11: a different class cannot be overwritten by an old response',
    () async {
      final logic = KelasLogic();
      addTearDown(logic.dispose);
      backend.classGate = Completer<void>();
      logic.currentClassName = '9A';
      final old = logic.fetchData();
      await backend.classStarted.future;
      final gate = backend.classGate!;
      backend.classGate = null;
      logic.currentClassName = '9B';
      await logic.fetchData();
      gate.complete();
      await old;
      expect(logic.filteredList.single.nama, 'Siswa 9B');
    },
  );

  Future<void> frames(WidgetTester tester) async {
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 60));
    }
  }

  testWidgets(
    'C09: profile form clears phone and removes both avatar references on save',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(800, 1600);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      try {
        await tester.pumpWidget(const MaterialApp(home: ProfilGuruScreen()));
        await frames(tester);
        await tester.tap(find.byIcon(Icons.camera_alt_rounded));
        await frames(tester);
        await tester.tap(find.text('Hapus Foto Profil'));
        await frames(tester);
        final phone = find.widgetWithText(TextFormField, 'Nomor WhatsApp / HP');
        await tester.enterText(phone, '');
        final save = find.text('Simpan Perubahan');
        await tester.ensureVisible(save);
        await tester.tap(save);
        await frames(tester);
        expect(backend.profile['no_hp'], isNull);
        expect(backend.profile['foto_url'], isNull);
        expect(backend.profile['avatar_url'], isNull);
        expect(find.text('Profil Anda berhasil diperbarui!'), findsOneWidget);
        await tester.pumpWidget(const SizedBox.shrink());
        await frames(tester);
        await tester.pumpWidget(const MaterialApp(home: ProfilGuruScreen()));
        await frames(tester);
        expect(tester.widget<TextFormField>(phone).controller!.text, isEmpty);
        expect(
          tester
              .widget<CircleAvatar>(find.byType(CircleAvatar).first)
              .foregroundImage,
          isNull,
        );
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        final clear = SecureUserPreferences.clearPrivateCache();
        await frames(tester);
        await clear;
      }
    },
  );

  testWidgets(
    'C11: teacher polls visible content and reduces profile/count requests',
    (tester) async {
      backend.profile['foto_url'] = null;
      backend.profile['avatar_url'] = null;
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(800, 1400);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      try {
        await tester.pumpWidget(
          MaterialApp(
            navigatorObservers: [screenRouteObserver],
            home: const DashboardScreen(),
          ),
        );
        await frames(tester);
        const summary = '/rest/v1/rpc/siab_guru_dashboard';
        const pending = '/rest/v1/rpc/siab_pending_surat_count';
        expect(backend.count(summary), 1);
        for (var i = 0; i < 6; i++) {
          await tester.pump(const Duration(seconds: 10));
          await frames(tester);
        }
        debugPrint(
          'Teacher initial + six polls: profile=${backend.count('/rest/v1/guru')}, summary=${backend.count(summary)}, count=${backend.count(pending)}',
        );
        expect(backend.count(summary), 7);
        expect(backend.count('/rest/v1/guru'), 2);
        expect(backend.count(pending), 3);
        final navigator = tester.state<NavigatorState>(find.byType(Navigator));
        navigator.push(
          MaterialPageRoute<void>(
            builder: (_) => const Scaffold(body: Text('Covered')),
          ),
        );
        await frames(tester);
        final before = backend.requests.length;
        await tester.pump(const Duration(seconds: 30));
        await frames(tester);
        expect(backend.requests.length, before);
        navigator.pop();
        await frames(tester);
        expect(backend.count(summary), 8);
        expect(backend.count('/rest/v1/guru'), 3);
        final classCard = find.text('9A').first;
        await tester.ensureVisible(classCard);
        await tester.tap(classCard);
        await frames(tester);
        expect(find.byType(KelasScreen), findsOneWidget);
        const kelas = '/rest/v1/rpc/siab_kelas_today';
        expect(backend.count(kelas), 1);
        await tester.pump(const Duration(seconds: 10));
        await frames(tester);
        expect(backend.count(kelas), 2);
        expect(backend.count(summary), 8);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        final clear = SecureUserPreferences.clearPrivateCache();
        await frames(tester);
        await clear;
      }
    },
  );

  testWidgets('C11: class polling stops in background and resumes once', (
    tester,
  ) async {
    try {
      await tester.pumpWidget(
        MaterialApp(
          navigatorObservers: [screenRouteObserver],
          home: const Scaffold(body: KelasScreen(namaKelas: '9A')),
        ),
      );
      await frames(tester);
      const path = '/rest/v1/rpc/siab_kelas_today';
      expect(backend.count(path), 1);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump(const Duration(seconds: 30));
      await frames(tester);
      expect(backend.count(path), 1);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await frames(tester);
      expect(backend.count(path), 2);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      final clear = SecureUserPreferences.clearPrivateCache();
      await frames(tester);
      await clear;
    }
  });

  testWidgets(
    'C11: approval loads more only on request and starts a fresh filtered tab',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(800, 1400);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      try {
        await tester.pumpWidget(
          const MaterialApp(home: PersetujuanSuratScreen(kelasId: 1)),
        );
        await frames(tester);
        const path = '/rest/v1/surat';
        expect(backend.count(path), 1);
        expect(
          backend.requests
              .where((r) => r.url.path == path)
              .single
              .url
              .queryParameters['status'],
          'eq.menunggu',
        );
        final more = find.text('Muat Surat Lainnya');
        final listScrollable = find
            .descendant(
              of: find.byType(ListView),
              matching: find.byType(Scrollable),
            )
            .first;
        await tester.scrollUntilVisible(
          more,
          1200,
          maxScrolls: 30,
          scrollable: listScrollable,
        );
        await tester.tap(more);
        await frames(tester);
        expect(backend.count(path), 2);
        final next = backend.requests.where((r) => r.url.path == path).last;
        expect(next.url.queryParameters['or'], contains('id.lt.1211'));
        await tester.tap(find.text('Disetujui').first);
        await frames(tester);
        expect(backend.count(path), 3);
        final filtered = backend.requests.where((r) => r.url.path == path).last;
        expect(filtered.url.queryParameters['status'], 'eq.disetujui');
        expect(filtered.url.queryParameters.containsKey('or'), isFalse);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        final clear = SecureUserPreferences.clearPrivateCache();
        await frames(tester);
        await clear;
      }
    },
  );
}

class _Stage6Backend {
  final requests = <http.Request>[];
  final unexpected = <String>[];
  final profile = <String, dynamic>{
    'id': TestBackend.userId,
    'nama': 'Guru Uji',
    'email': 'guru@example.test',
    'role': 'guru',
    'no_hp': '081234567890',
    'foto_url': 'https://example.invalid/old.jpg',
    'avatar_url': 'https://example.invalid/avatar.jpg',
    'kelas_diampu': {
      'IX': ['9A'],
    },
  };
  int downloadedLetters = 0;
  bool rejectProfile = false;
  bool ignoreProfileWrite = false;
  Completer<void>? summaryGate;
  Completer<void>? classGate;
  final summaryStarted = Completer<void>();
  final classStarted = Completer<void>();
  int count(String path) => requests.where((r) => r.url.path == path).length;
  late final client = MockClient(_respond);
  http.Response reply(
    http.Request request,
    Object? value, [
    int status = 200,
  ]) => http.Response(
    jsonEncode(value),
    status,
    headers: {'content-type': 'application/json'},
    request: request,
  );
  Future<http.Response> _respond(http.Request request) async {
    requests.add(request);
    final path = request.url.path;
    final method = request.method.toUpperCase();
    if (path == '/rest/v1/guru') {
      if (method == 'PATCH') {
        if (rejectProfile) {
          return reply(request, {'code': '42501', 'message': 'Denied'}, 403);
        }
        if (!ignoreProfileWrite) {
          profile.addAll(
            Map<String, dynamic>.from(jsonDecode(request.body) as Map),
          );
        }
        if (!request.url.queryParameters.containsKey('select')) {
          return http.Response('', 204, request: request);
        }
      }
      return reply(
        request,
        request.headers['Accept']?.contains('vnd.pgrst.object') == true
            ? profile
            : [profile],
      );
    }
    if (path == '/rest/v1/rpc/siab_guru_dashboard') {
      if (!summaryStarted.isCompleted) summaryStarted.complete();
      await summaryGate?.future;
      return reply(request, [
        {
          'nama_kelas': '9A',
          'total_siswa': 36,
          'hadir': 30,
          'terlambat': 2,
          'sakit': 1,
          'izin': 1,
          'alfa': 2,
        },
      ]);
    }
    if (path == '/rest/v1/rpc/siab_kelas_today') {
      final name = jsonDecode(request.body)['p_nama_kelas'];
      if (!classStarted.isCompleted) classStarted.complete();
      await classGate?.future;
      return reply(request, [
        {
          'id': 9001,
          'nis': 'SYNTHETIC-A',
          'nama': 'Siswa $name',
          'status_absensi': 'hadir',
        },
      ]);
    }
    if (path == '/rest/v1/rpc/siab_pending_surat_count') {
      return reply(request, 1250);
    }
    if (path == '/rest/v1/surat') {
      final query = request.url.queryParameters;
      final before = RegExp(r'id\.lt\.(\d+)').firstMatch(query['or'] ?? '');
      final first = before == null ? 1250 : int.parse(before.group(1)!) - 1;
      final limit = int.tryParse(query['limit'] ?? '') ?? 1000;
      final length = first < limit ? first : limit;
      downloadedLetters += length;
      return reply(
        request,
        List.generate(
          length,
          (i) => {
            'id': first - i,
            'siswa_id': 9001,
            'jenis': 'izin',
            'tanggal': '2026-12-21',
            'status': 'menunggu',
            'version': 1,
          },
        ),
      );
    }
    unexpected.add('$method $path');
    throw StateError('Unexpected synthetic request: $method $path');
  }
}
