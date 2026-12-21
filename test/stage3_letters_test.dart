import 'dart:convert';
import 'dart:async';
import 'dart:io';

import 'package:app_absensi_mts/core/exceptions.dart';
import 'package:app_absensi_mts/data/models/surat.dart';
import 'package:app_absensi_mts/data/repositories/surat_repository.dart';
import 'package:app_absensi_mts/data/services/secure_storage_service.dart';
import 'package:app_absensi_mts/data/services/private_document_service.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'support/test_backend.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _LetterBackend backend;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    backend = _LetterBackend();
    await Supabase.initialize(
      url: _LetterBackend.url,
      anonKey: 'synthetic-test-key',
      debug: false,
      httpClient: backend.client,
      authOptions: const FlutterAuthClientOptions(
        autoRefreshToken: false,
        detectSessionInUri: false,
        localStorage: SecureSessionStorage(),
      ),
    );
    final identity = TestBackend()..role = 'wali_murid';
    await Supabase.instance.client.auth.recoverSession(
      jsonEncode(identity.session),
    );
  });

  tearDown(() async {
    await Supabase.instance.dispose();
    expect(backend.unexpected, isEmpty);
  });

  test('Pending letter remains pending when attendance is alfa', () async {
    backend.attendance = 'alfa';
    final result = await SuratRepository().getRiwayatSuratBySiswa(9001);
    expect(result.single.status, SuratStatus.menunggu);
    expect(result.single.catatanGuru, isNull);
    expect(
      backend.requests.where((r) => r.url.path == '/rest/v1/absensi'),
      isEmpty,
    );
  });

  test(
    'Read failure is reported instead of an empty or fallback history',
    () async {
      backend.rejectRead = true;
      await expectLater(
        SuratRepository().getRiwayatSuratBySiswa(9001),
        throwsA(isA<RepositoryException>()),
      );
      expect(backend.requests, hasLength(1));
      expect(backend.requests.single.url.path, '/rest/v1/surat');
    },
  );

  test(
    'Pending letter remains pending when attendance already says izin',
    () async {
      backend.attendance = 'izin';
      final result = await SuratRepository().getDaftarPengajuanGuru(
        kelasId: 901,
      );
      expect(result.single.status, SuratStatus.menunggu);
      expect(
        backend.requests.single.url.queryParameters['siswa.kelas_id'],
        'eq.901',
      );
      expect(
        backend.requests.where((r) => r.url.path == '/rest/v1/absensi'),
        isEmpty,
      );
    },
  );

  test(
    'Rejected full submission never reports a minimal fallback as success',
    () async {
      backend.rejectFullInsert = true;
      await expectLater(
        SuratRepository().submitPengajuanSurat(
          siswaId: 9001,
          jenis: 'izin',
          tanggalMulai: DateTime(2026, 6, 1),
          tanggalSelesai: DateTime(2026, 6, 3),
          keterangan: 'Synthetic complete reason',
        ),
        throwsA(isA<RepositoryException>()),
      );
      expect(
        backend.requests.where(
          (r) => r.method == 'POST' && r.url.path == '/rest/v1/surat',
        ),
        hasLength(0),
      );
    },
  );

  test(
    'Denied rejection never returns success or mutates attendance',
    () async {
      backend.rejectWrites = true;
      await expectLater(
        SuratRepository().rejectPengajuan(
          surat: SuratPengajuan.fromJson(_LetterBackend.letter),
          alasan: 'Synthetic rejection reason',
        ),
        throwsA(isA<RepositoryException>()),
      );
      expect(
        backend.requests.where((r) => r.url.path == '/rest/v1/absensi'),
        isEmpty,
      );
    },
  );

  test('Submit uses one complete RPC and returns stored fields', () async {
    final result = await _submit(SuratRepository());
    final request = backend.requests.single;
    expect(request.url.path, '/rest/v1/rpc/siab_submit_letter');
    final payload = jsonDecode(request.body) as Map;
    expect(payload.keys.toSet(), {
      'p_siswa_id',
      'p_jenis',
      'p_tanggal_mulai',
      'p_tanggal_selesai',
      'p_keterangan',
      'p_file_path',
      'p_request_id',
    });
    expect(payload['p_tanggal_selesai'], '2026-06-03');
    expect(payload['p_keterangan'], 'Synthetic complete reason');
    expect(result.id, 901);
    expect(result.keterangan, 'Synthetic complete reason');
    expect(result.tanggalSelesai, '2026-06-03');
    expect(result.version, 1);
  });

  test(
    'Incomplete stored response is an uncertain result, never form data merged as success',
    () async {
      backend.omitStoredFields = true;
      await expectLater(
        _submit(SuratRepository()),
        throwsA(isA<RepositoryException>()),
      );
      expect(backend.requests, hasLength(1));
    },
  );

  test('Upload error stops before submitting a letter', () async {
    final documents = _Documents()..rejectUpload = true;
    await expectLater(
      _submit(
        SuratRepository(documents: documents),
        file: File('synthetic.jpg'),
      ),
      throwsA(isA<RepositoryException>()),
    );
    expect(backend.requests, isEmpty);
  });

  test(
    'Definite SQL rejection cleans up only the newly uploaded unreferenced path',
    () async {
      backend.rejectFullInsert = true;
      final documents = _Documents();
      await expectLater(
        _submit(
          SuratRepository(documents: documents),
          file: File('synthetic.jpg'),
        ),
        throwsA(isA<RepositoryException>()),
      );
      expect(documents.uploads, 1);
      expect(documents.deleted, [documents.path]);
      expect(backend.requests, hasLength(1));
    },
  );

  test(
    'Unknown 503 result retains request ID and uploaded path for a safe retry',
    () async {
      backend.temporarySubmitFailures = 1;
      final documents = _Documents();
      final repository = SuratRepository(documents: documents);
      await expectLater(
        _submit(repository, file: File('synthetic.jpg')),
        throwsA(isA<RepositoryException>()),
      );
      final result = await _submit(repository, file: File('synthetic.jpg'));
      expect(result.id, 901);
      expect(documents.uploads, 1);
      expect(documents.deleted, isEmpty);
      final payloads = backend.requests
          .map((r) => jsonDecode(r.body) as Map)
          .toList();
      expect(payloads[0]['p_request_id'], payloads[1]['p_request_id']);
      expect(payloads[0]['p_file_path'], payloads[1]['p_file_path']);
    },
  );

  test(
    'Concurrent identical submission shares its in-flight transaction',
    () async {
      backend.submitGate = Completer<void>();
      final repository = SuratRepository();
      final first = _submit(repository);
      final second = _submit(repository);
      await backend.submitStarted.future;
      expect(backend.requests, hasLength(1));
      backend.submitGate!.complete();
      final stored = await Future.wait([first, second]);
      expect(stored.map((row) => row.id), [901, 901]);
    },
  );

  test(
    'Approval sends optimistic version to one RPC and trusts server reviewer metadata',
    () async {
      final result = await SuratRepository().approvePengajuan(
        surat: SuratPengajuan.fromJson(_LetterBackend.letter),
        catatanGuru: ' Reviewed ',
      );
      expect(result, isTrue);
      final decisions = backend.requests
          .where((r) => r.url.path.endsWith('/siab_decide_letter'))
          .toList();
      expect(decisions, hasLength(1));
      final request = decisions.single;
      expect(request.url.path, '/rest/v1/rpc/siab_decide_letter');
      final payload = jsonDecode(request.body) as Map;
      expect(payload.keys.toSet(), {
        'p_surat_id',
        'p_decision',
        'p_catatan',
        'p_expected_version',
        'p_request_id',
      });
      expect(payload['p_expected_version'], 1);
      expect(payload['p_decision'], 'disetujui');
      expect(payload['p_catatan'], 'Reviewed');
      expect(backend.requests.last.url.path, '/functions/v1/send-push');
      expect(jsonDecode(backend.requests.last.body), {
        'event_type': 'letter_decision',
        'record_id': 901,
      });
    },
  );

  test('Version conflict propagates without an attendance write', () async {
    backend.versionConflict = true;
    await expectLater(
      SuratRepository().approvePengajuan(
        surat: SuratPengajuan.fromJson(_LetterBackend.letter),
      ),
      throwsA(
        isA<RepositoryException>().having(
          (e) => e.message,
          'message',
          contains('berubah'),
        ),
      ),
    );
    expect(backend.requests, hasLength(1));
    expect(backend.requests.single.url.path, '/rest/v1/rpc/siab_decide_letter');
  });

  test(
    'Missing reviewer metadata never reports a confirmed decision',
    () async {
      backend.omitReviewer = true;
      await expectLater(
        SuratRepository().rejectPengajuan(
          surat: SuratPengajuan.fromJson(_LetterBackend.letter),
          alasan: 'Synthetic rejection',
        ),
        throwsA(isA<RepositoryException>()),
      );
      expect(backend.requests, hasLength(1));
    },
  );

  test(
    'Unversioned legacy letter cannot be decided before it is refreshed',
    () async {
      final legacy = Map<String, dynamic>.from(_LetterBackend.letter)
        ..remove('version');
      await expectLater(
        SuratRepository().approvePengajuan(
          surat: SuratPengajuan.fromJson(legacy),
        ),
        throwsA(isA<RepositoryException>()),
      );
      expect(backend.requests, isEmpty);
    },
  );

  test('Reviewer and server timestamp survive model serialization', () {
    final row = {
      ..._LetterBackend.letter,
      'version': 2,
      'status': 'disetujui',
      'reviewed_by': _LetterBackend.reviewer,
      'reviewed_at': '2026-06-01T05:04:03Z',
    };
    final result = SuratPengajuan.fromJson(row);
    final restored = SuratPengajuan.fromJson(result.toJson());
    expect(restored.version, 2);
    expect(restored.reviewedBy, _LetterBackend.reviewer);
    expect(restored.reviewedAt, DateTime.utc(2026, 6, 1, 5, 4, 3));
  });
}

Future<SuratPengajuan> _submit(SuratRepository repository, {File? file}) =>
    repository.submitPengajuanSurat(
      siswaId: 9001,
      jenis: 'izin',
      tanggalMulai: DateTime(2026, 6, 1),
      tanggalSelesai: DateTime(2026, 6, 3),
      keterangan: 'Synthetic complete reason',
      file: file,
    );

class _Documents extends PrivateDocumentService {
  int uploads = 0;
  bool rejectUpload = false;
  final deleted = <String>[];
  final path = '9001/1_${List.filled(32, 'a').join()}.jpg';

  @override
  Future<String> upload({required File file, required int siswaId}) async {
    uploads++;
    if (rejectUpload) {
      throw RepositoryException(message: 'Synthetic upload rejection');
    }
    return path;
  }

  @override
  Future<void> removeUnreferenced(String reference) async {
    deleted.add(reference);
  }
}

class _LetterBackend {
  static const url = 'https://letter-test.invalid';
  static const reviewer = '11111111-1111-4111-8111-111111111111';
  static const letter = <String, dynamic>{
    'id': 901,
    'siswa_id': 9001,
    'jenis': 'izin',
    'tanggal': '2026-06-01',
    'tanggal_selesai': '2026-06-03',
    'keterangan': 'Synthetic complete reason',
    'status': 'menunggu',
    'version': 1,
    'created_at': '2026-06-01T00:00:00Z',
  };
  final requests = <http.Request>[];
  final unexpected = <String>[];
  String attendance = 'alfa';
  bool rejectFullInsert = false;
  bool rejectRead = false;
  bool rejectWrites = false;
  bool omitStoredFields = false;
  bool omitReviewer = false;
  bool versionConflict = false;
  int temporarySubmitFailures = 0;
  Completer<void>? submitGate;
  final submitStarted = Completer<void>();
  late final http.Client client = MockClient(_respond);

  Future<http.Response> _respond(http.Request request) async {
    requests.add(request);
    final path = request.url.path;
    if (request.url.origin != url) return _unexpected(request);
    if (request.method.toUpperCase() == 'POST' &&
        path == '/functions/v1/send-push') {
      return _json(request, {'accepted': true, 'status': 'accepted'});
    }
    if (request.method == 'GET' && path == '/rest/v1/surat') {
      if (rejectRead) return _denied(request);
      return _json(request, [letter]);
    }
    if (request.method == 'GET' && path == '/rest/v1/absensi') {
      return _json(request, {
        'status': attendance,
        'keterangan': 'Synthetic attendance only',
      });
    }
    if (rejectWrites &&
        {'POST', 'PATCH'}.contains(request.method) &&
        {'/rest/v1/surat', '/rest/v1/absensi'}.contains(path)) {
      return _denied(request);
    }
    if (request.method == 'POST' && path == '/rest/v1/surat') {
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      if (rejectFullInsert && body.containsKey('keterangan')) {
        return _denied(request);
      }
      return _json(request, {'id': 901, ...body});
    }
    if (request.method == 'POST' && path == '/rest/v1/rpc/siab_submit_letter') {
      if (!submitStarted.isCompleted) submitStarted.complete();
      if (submitGate != null) await submitGate!.future;
      if (rejectFullInsert) return _denied(request);
      if (temporarySubmitFailures-- > 0) {
        return _json(request, {
          'code': 'UNKNOWN',
          'message': 'Synthetic proxy unavailable',
        }, status: 503);
      }
      final payload = jsonDecode(request.body) as Map;
      final stored = {
        ...letter,
        'siswa_id': payload['p_siswa_id'],
        'jenis': payload['p_jenis'],
        'tanggal': payload['p_tanggal_mulai'],
        'tanggal_selesai': payload['p_tanggal_selesai'],
        'keterangan': payload['p_keterangan'],
        'file_url': payload['p_file_path'],
      };
      if (omitStoredFields) {
        stored.remove('keterangan');
        stored.remove('tanggal_selesai');
      }
      return _json(request, stored);
    }
    if (request.method == 'POST' && path == '/rest/v1/rpc/siab_decide_letter') {
      if (rejectWrites) return _denied(request);
      if (versionConflict) {
        return _json(request, {
          'code': 'P0001',
          'message': 'VERSION_CONFLICT',
        }, status: 409);
      }
      final payload = jsonDecode(request.body) as Map;
      return _json(request, {
        ...letter,
        'status': payload['p_decision'],
        'version': 2,
        if (!omitReviewer) 'reviewed_by': reviewer,
        if (!omitReviewer) 'reviewed_at': '2026-06-01T05:04:03Z',
      });
    }
    return _unexpected(request);
  }

  http.Response _denied(http.Request request) => _json(request, {
    'code': '42501',
    'message': 'Synthetic permission denied',
  }, status: 403);

  http.Response _json(http.Request request, Object? body, {int status = 200}) =>
      http.Response(
        jsonEncode(body),
        status,
        headers: {'content-type': 'application/json'},
        request: request,
      );

  Never _unexpected(http.Request request) {
    unexpected.add('${request.method} ${request.url.path}');
    throw StateError('Unexpected synthetic request');
  }
}
