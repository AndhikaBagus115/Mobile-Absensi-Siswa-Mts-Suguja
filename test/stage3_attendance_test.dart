import 'dart:convert';
import 'dart:io';

import 'package:app_absensi_mts/core/constants.dart';
import 'package:app_absensi_mts/core/exceptions.dart';
import 'package:app_absensi_mts/data/repositories/absensi_repository.dart';
import 'package:app_absensi_mts/data/repositories/siswa_repository.dart';
import 'package:app_absensi_mts/data/services/onesignal_service.dart';
import 'package:app_absensi_mts/features/edit_siswa/edit_siswa_logic.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'support/test_backend.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _AttendanceBackend backend;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    backend = _AttendanceBackend();
    await Supabase.initialize(
      url: TestBackend.url,
      anonKey: 'synthetic-test-key',
      httpClient: backend.client,
      authOptions: FlutterAuthClientOptions(
        autoRefreshToken: false,
        localStorage: _MemorySessionStorage(),
        authFlowType: AuthFlowType.implicit,
        detectSessionInUri: false,
      ),
    );
    await Supabase.instance.client.auth.recoverSession(
      jsonEncode(TestBackend().session),
    );
  });
  tearDown(() async {
    await Supabase.instance.dispose();
  });

  Future<dynamic> scan([AbsensiRepository? repository]) =>
      (repository ?? AbsensiRepository()).processCheckIn(
        siswaId: 9001,
        nis: 'SYNTHETIC-9001',
        namaSiswa: 'Siswa Sintetis',
        kelasId: 91,
      );

  test('Scanner mengikuti penolakan siswa nonaktif dari server', () async {
    backend.scanResponse = {
      ...backend.scanResponse,
      'success': false,
      'message': 'Siswa tidak aktif.',
      'status': null,
      'is_check_in': false,
      'attendance_id': null,
    };
    final result = await scan();
    expect(result.success, isFalse);
    expect(result.message, 'Siswa tidak aktif.');
    expect(backend.requests, hasLength(1));
    expect(
      backend.requests.single.url.path,
      '/rest/v1/rpc/siab_scan_attendance',
    );
  });

  test('Keputusan dan waktu scan berasal dari satu RPC server', () async {
    final result = await scan();
    expect(result.success, isTrue);
    expect(result.status, AttendanceStatus.pulang);
    expect(result.isCheckIn, isFalse);
    expect(backend.requests, hasLength(1));
    final request = backend.requests.single;
    expect(request.url.path, '/rest/v1/rpc/siab_scan_attendance');
    final body = jsonDecode(request.body) as Map;
    expect(body.keys.toSet(), {'p_siswa_id', 'p_request_id'});
    expect(body['p_siswa_id'], 9001);
    expect(body['p_request_id'], matches(_uuid));
  });

  test('Scanner tidak menulis langsung ketika RPC belum diterapkan', () async {
    backend.rpcUnavailable = true;
    await expectLater(scan(), throwsA(isA<AttendanceException>()));
    expect(backend.requests, hasLength(1));
    expect(
      backend.requests.single.url.path,
      '/rest/v1/rpc/siab_scan_attendance',
    );
  });

  test(
    'Absensi manual tidak mengirim aktor atau timestamp buatan klien',
    () async {
      final result = await AbsensiRepository().upsertAbsensi(
        siswaId: 9001,
        tanggal: DateTime(2026, 11, 27),
        status: AttendanceStatus.hadir,
        keterangan: 'Catatan sintetis',
        updatedBy: 'forged-user-id',
      );
      expect(result, isTrue);
      expect(backend.requests, hasLength(1));
      final request = backend.requests.single;
      expect(request.url.path, '/rest/v1/rpc/siab_record_attendance');
      final body = jsonDecode(request.body) as Map;
      expect(body.keys.toSet(), {
        'p_siswa_id',
        'p_tanggal',
        'p_status',
        'p_keterangan',
        'p_file_path',
        'p_request_id',
      });
      expect(body['p_tanggal'], '2026-11-27');
      expect(body['p_status'], 'hadir');
      expect(body['p_request_id'], matches(_uuid));
      expect(request.body, isNot(contains('forged-user-id')));
      expect(request.body, isNot(contains('updated_at')));
      expect(request.body, isNot(contains('created_at')));
    },
  );

  test('Absensi manual gagal tertutup tanpa fallback tulis tabel', () async {
    backend.rpcUnavailable = true;
    final result = await AbsensiRepository().upsertAbsensi(
      siswaId: 9001,
      tanggal: DateTime(2026, 11, 27),
      status: AttendanceStatus.izin,
    );
    expect(result, isFalse);
    expect(backend.requests, hasLength(1));
    expect(
      backend.requests.single.url.path,
      '/rest/v1/rpc/siab_record_attendance',
    );
  });

  Future<File> document() async {
    final directory = await Directory.systemTemp.createTemp(
      'siab-attendance-test-',
    );
    final file = File('${directory.path}/synthetic.png');
    await file.writeAsBytes([137, 80, 78, 71, 13, 10, 26, 10]);
    addTearDown(() async {
      await file.delete();
      await directory.delete();
    });
    return file;
  }

  Future<bool> record(AbsensiRepository repository, {File? file}) =>
      repository.upsertAbsensi(
        siswaId: 9001,
        tanggal: DateTime(2026, 11, 27),
        status: file == null ? AttendanceStatus.hadir : AttendanceStatus.izin,
        keterangan: 'Catatan sintetis',
        file: file,
      );

  test(
    'Cache lookup hangat tidak melewati penolakan siswa nonaktif di server',
    () async {
      final lookup = SiswaRepository();
      await lookup.findForScan('SYNTHETIC-9001');
      backend.scanResponse = {
        ...backend.scanResponse,
        'success': false,
        'message': 'Siswa tidak aktif.',
        'attendance_id': null,
        'status': null,
      };
      final cached = await lookup.findForScan('SYNTHETIC-9001');
      final result = await AbsensiRepository().processCheckIn(
        siswaId: cached!.id,
        namaSiswa: cached.nama,
        kelasId: cached.kelasId,
      );
      expect(result.success, isFalse);
      expect(
        backend.requests.where((r) => r.url.path == '/rest/v1/siswa'),
        hasLength(1),
      );
      expect(
        backend.requests.last.url.path,
        '/rest/v1/rpc/siab_scan_attendance',
      );
    },
  );

  test(
    'Scan yang responsnya hilang memakai request ID sama saat diulang',
    () async {
      final repository = AbsensiRepository();
      backend.transientFailures = 1;
      await expectLater(scan(repository), throwsA(isA<AttendanceException>()));
      final result = await scan(repository);
      expect(result.success, isTrue);
      final bodies = backend.requests
          .map((r) => jsonDecode(r.body) as Map)
          .toList();
      expect(bodies, hasLength(2));
      expect(bodies[0]['p_request_id'], bodies[1]['p_request_id']);
    },
  );

  test(
    'Status terlambat server tetap terlambat meskipun belum satu menit',
    () async {
      backend.scanResponse = {
        ...backend.scanResponse,
        'status': 'terlambat',
        'late_minutes': 0,
        'is_check_in': true,
      };
      final result = await scan();
      expect(result.isLate, isTrue);
      expect(result.schoolTime, '14:05:30');
      expect(result.recordedAt, DateTime.utc(2026, 11, 27, 7, 5, 30));
    },
  );

  test(
    'Respons scan tidak lengkap tidak menjadi sukses dan mempertahankan ID retry',
    () async {
      final repository = AbsensiRepository();
      final valid = backend.scanResponse;
      backend.scanResponse = {'success': true};
      await expectLater(scan(repository), throwsA(isA<AttendanceException>()));
      backend.scanResponse = valid;
      await scan(repository);
      expect(
        jsonDecode(backend.requests[0].body)['p_request_id'],
        jsonDecode(backend.requests[1].body)['p_request_id'],
      );
    },
  );

  test(
    'Lampiran manual dan presensi dikirim lewat satu transaksi server',
    () async {
      final logic = EditSiswaLogic();
      addTearDown(logic.dispose);
      logic.selectedFile = await document();
      final result = await logic.submitAbsensi(
        siswaId: 9001,
        tanggal: DateTime(2026, 11, 27),
        status: 'izin',
        keterangan: 'Catatan sintetis',
        oldSuratUrl: '9001/old-history.png',
      );
      expect(result, isTrue);
      expect(backend.requests, hasLength(3));
      expect(
        backend.requests.first.url.path,
        startsWith('/storage/v1/object/surat_keterangan/9001/'),
      );
      final body = jsonDecode(backend.requests[1].body) as Map;
      expect(
        backend.requests[1].url.path,
        '/rest/v1/rpc/siab_record_attendance',
      );
      expect(backend.requests.last.url.path, '/functions/v1/send-push');
      expect(jsonDecode(backend.requests.last.body), {
        'event_type': 'attendance',
        'record_id': 9901,
      });
      expect(logic.lastPushStatus, PushDispatchStatus.queued);
      expect(body['p_file_path'], matches(r'^9001/[0-9]+_[a-f0-9]{32}\.png$'));
      expect(
        backend.requests.where((r) => r.url.path == '/rest/v1/surat'),
        isEmpty,
      );
    },
  );

  test(
    'Retry manual setelah gangguan jaringan mempertahankan ID dan lampiran',
    () async {
      final repository = AbsensiRepository();
      final file = await document();
      backend.transientFailures = 1;
      expect(await record(repository, file: file), isFalse);
      expect(repository.lastError, contains('belum dapat dipastikan'));
      expect(await record(repository, file: file), isTrue);
      final writes = backend.requests
          .where((r) => r.url.path.endsWith('/siab_record_attendance'))
          .toList();
      final first = jsonDecode(writes[0].body) as Map;
      final second = jsonDecode(writes[1].body) as Map;
      expect(first['p_request_id'], second['p_request_id']);
      expect(first['p_file_path'], second['p_file_path']);
      expect(
        backend.requests.where(
          (r) => r.url.path.startsWith('/storage/') && r.method == 'POST',
        ),
        hasLength(1),
      );
      expect(backend.requests.where((r) => r.method == 'DELETE'), isEmpty);
    },
  );

  test(
    'Dua pemanggil manual bersamaan berbagi satu upload dan satu mutasi',
    () async {
      final repository = AbsensiRepository();
      final file = await document();
      final results = await Future.wait([
        record(repository, file: file),
        record(repository, file: file),
      ]);
      expect(results, [true, true]);
      expect(
        backend.requests.where(
          (r) => r.url.path.startsWith('/storage/') && r.method == 'POST',
        ),
        hasLength(1),
      );
      expect(
        backend.requests.where(
          (r) => r.url.path.endsWith('/siab_record_attendance'),
        ),
        hasLength(1),
      );
    },
  );

  test(
    'Penolakan SQL manual membersihkan upload yang belum direferensikan',
    () async {
      backend.definiteFailure = true;
      final repository = AbsensiRepository();
      expect(await record(repository, file: await document()), isFalse);
      expect(repository.lastError, contains('Siswa tidak aktif'));
      final removals = backend.requests
          .where((r) => r.method == 'DELETE')
          .toList();
      expect(removals, hasLength(1));
      expect(removals.single.url.path, '/storage/v1/object/surat_keterangan');
    },
  );
}

final _uuid = RegExp(
  r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
);

class _AttendanceBackend {
  final requests = <http.Request>[];
  bool rpcUnavailable = false;
  int transientFailures = 0;
  bool definiteFailure = false;
  Map<String, dynamic> scanResponse = {
    'success': true,
    'message': 'Presensi pulang tersimpan.',
    'status': 'pulang',
    'is_check_in': false,
    'late_minutes': null,
    'attendance_id': 9901,
    'recorded_at': '2026-11-27T07:05:30Z',
    'school_date': '2026-11-27',
    'school_time': '14:05:30',
    'duplicate': false,
  };
  late final client = MockClient((request) async {
    requests.add(request);
    final path = request.url.path;
    if (path.startsWith('/rest/v1/rpc/')) {
      if (transientFailures > 0) {
        transientFailures--;
        throw http.ClientException('Synthetic transport failure');
      }
      if (definiteFailure) {
        return _json(request, {
          'code': 'P0001',
          'message': 'STUDENT_INACTIVE',
        }, 400);
      }
      if (rpcUnavailable) {
        return _json(request, {
          'code': 'PGRST202',
          'message': 'Function not found',
        }, 404);
      }
      if (path.endsWith('siab_scan_attendance')) {
        return _json(request, scanResponse);
      }
      if (path.endsWith('siab_record_attendance')) {
        return _json(request, {
          'success': true,
          'attendance_id': 9901,
          'status': jsonDecode(request.body)['p_status'],
          'recorded_at': '2026-11-27T07:05:30Z',
        });
      }
    }
    if (request.method == 'GET' && path == '/rest/v1/siswa') {
      return _json(request, {
        'id': 9001,
        'nama': 'Siswa Sintetis',
        'kelas_id': 91,
      });
    }
    if (request.method == 'POST' &&
        path.startsWith('/storage/v1/object/surat_keterangan/')) {
      return _json(request, {
        'Key': path.replaceFirst('/storage/v1/object/', ''),
      });
    }
    if (request.method == 'DELETE' &&
        path == '/storage/v1/object/surat_keterangan') {
      return _json(request, []);
    }
    if (request.method.toUpperCase() == 'POST' &&
        path == '/functions/v1/send-push') {
      return _json(request, {
        'accepted': false,
        'status': 'retry_scheduled',
      }, 202);
    }
    // Deliberately support the old buggy path so baseline assertions reach the
    // wrong success/state instead of failing due to an incomplete HTTP mock.
    if (request.method == 'GET' && path == '/rest/v1/kelas') {
      return _json(request, {
        'jam_masuk': '07:00:00',
        'jam_pulang': '14:00:00',
      });
    }
    if (request.method == 'GET' && path == '/rest/v1/absensi') {
      return _json(request, null);
    }
    if (['POST', 'PATCH'].contains(request.method) &&
        path == '/rest/v1/absensi') {
      return http.Response('', 204, request: request);
    }
    throw StateError('Unexpected synthetic attendance request: $path');
  });

  http.Response _json(
    http.Request request,
    Object? value, [
    int status = 200,
  ]) => http.Response(
    jsonEncode(value),
    status,
    headers: {'content-type': 'application/json'},
    request: request,
  );
}

class _MemorySessionStorage extends LocalStorage {
  String? value;
  @override
  Future<void> initialize() async {}
  @override
  Future<String?> accessToken() async => value;
  @override
  Future<bool> hasAccessToken() async => value != null;
  @override
  Future<void> persistSession(String persistSessionString) async {
    value = persistSessionString;
  }

  @override
  Future<void> removePersistedSession() async {
    value = null;
  }
}
