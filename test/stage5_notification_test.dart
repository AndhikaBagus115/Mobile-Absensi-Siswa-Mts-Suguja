import 'dart:async';
import 'dart:convert';

import 'package:app_absensi_mts/data/models/wali_murid_models.dart';
import 'package:app_absensi_mts/data/repositories/wali_repository.dart';
import 'package:app_absensi_mts/data/services/onesignal_service.dart';
import 'package:app_absensi_mts/data/services/secure_storage_service.dart';
import 'package:app_absensi_mts/data/services/wali_storage_service.dart';
import 'package:app_absensi_mts/features/wali/wali_notifications_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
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
  final childA = ChildProfile.fromJson(TestBackend.child);
  final childB = childA.copyWith(id: childA.id + 1, nama: 'Anak Uji B');
  const eventA = '11111111-1111-4111-8111-111111111111';
  const eventB = '22222222-2222-4222-8222-222222222222';
  http.Response reply(http.Request request, Object body, [int status = 200]) =>
      http.Response(
        jsonEncode(body),
        status,
        headers: {'content-type': 'application/json'},
        request: request,
      );

  setUp(() async {
    await initializeDateFormatting('id_ID');
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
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

  test(
    'C07: inbox scopes events to each child and deduplicates read IDs',
    () async {
      backend.inboxResponder = (request) async {
        final childId = jsonDecode(request.body)['p_siswa_id'];
        final event = {
          'event_id': childId == childA.id ? eventA : eventB,
          'event_type': childId == childA.id ? 'attendance' : 'letter_decision',
          'siswa_id': childId,
          'created_at': '2026-12-21T00:15:00Z',
        };
        return reply(request, [event, event]);
      };
      final repo = WaliRepository();
      final a = await repo.getNotificationsForChild(childA);
      final b = await repo.getNotificationsForChild(childB);
      expect(a.single.id, 'event_$eventA');
      expect(a.single.type, 'absensi');
      expect(b.single.type, 'surat');
      expect(b.single.id, 'event_$eventB');
      await waliStorageService.markNotificationAsRead(a.single.id);
      expect(
        (await repo.getNotificationsForChild(childA)).single.isRead,
        isTrue,
      );
      expect(
        (await repo.getNotificationsForChild(childB)).single.isRead,
        isFalse,
      );
    },
  );

  test(
    'D05: revoked or unavailable inbox cannot masquerade as empty data',
    () async {
      backend.inboxResponder = (request) async =>
          reply(request, {'code': '42501', 'message': 'Denied'}, 403);
      await expectLater(
        WaliRepository().getNotificationsForChild(childA),
        throwsException,
      );
      backend.inboxResponder = (request) async => reply(request, [
        {
          'event_id': eventB,
          'event_type': 'attendance',
          'siswa_id': childB.id,
          'created_at': '2026-12-21T00:15:00Z',
        },
      ]);
      await expectLater(
        WaliRepository().getNotificationsForChild(childA),
        throwsException,
      );
    },
  );

  test(
    'C08: client distinguishes provider acceptance, partial, missing recipients and retry',
    () async {
      for (final (wire, expected) in [
        ('accepted', PushDispatchStatus.accepted),
        ('partial', PushDispatchStatus.partial),
        ('no_recipients', PushDispatchStatus.noRecipients),
        ('retry_scheduled', PushDispatchStatus.queued),
      ]) {
        backend.pushStatus = wire;
        expect(
          await OneSignalService.requestEventDelivery(
            eventType: 'attendance',
            recordId: 12,
          ),
          expected,
        );
      }
      expect(
        PushDispatchStatus.fromResponse({'accepted': true}),
        PushDispatchStatus.unavailable,
      );
      backend.rejectPush = true;
      expect(
        await OneSignalService.sendEvent(eventType: 'attendance', recordId: 12),
        isFalse,
      );
    },
  );

  testWidgets('D05: notification screen indicates read failure and recovers', (
    tester,
  ) async {
    Future<void> frames() async {
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 60));
      }
    }

    try {
      backend.inboxResponder = (request) async =>
          reply(request, {'code': 'PGRST000', 'message': 'Offline'}, 503);
      await tester.pumpWidget(
        MaterialApp(home: WaliNotificationsScreen(child: childA)),
      );
      await frames();
      expect(find.text('Notifikasi belum dapat dimuat.'), findsOneWidget);
      backend.inboxResponder = (request) async => reply(request, [
        {
          'event_id': eventA,
          'event_type': 'attendance',
          'siswa_id': childA.id,
          'created_at': '2026-12-21T00:15:00Z',
        },
      ]);
      await tester.tap(find.text('Coba lagi'));
      await frames();
      expect(find.text('Presensi diperbarui'), findsOneWidget);
      expect(find.textContaining('07:15 WIB'), findsOneWidget);
      expect(find.text('Notifikasi belum dapat dimuat.'), findsNothing);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      final clear = SecureUserPreferences.clearPrivateCache();
      await frames();
      await clear;
    }
  });

  test(
    'C07: one adult identity for two children and logout fences a delayed SDK login',
    () async {
      final calls = <MethodCall>[];
      final loginStarted = Completer<void>();
      final releaseLogin = Completer<void>();
      var delayLogin = true;
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      for (final name in [
        'OneSignal',
        'OneSignal#debug',
        'OneSignal#inappmessages',
        'OneSignal#user',
        'OneSignal#pushsubscription',
        'OneSignal#notifications',
      ]) {
        final channel = MethodChannel(name);
        messenger.setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          if (call.method == 'OneSignal#login' && delayLogin) {
            loginStarted.complete();
            await releaseLogin.future;
          }
          if (call.method == 'OneSignal#permission' ||
              call.method == 'OneSignal#pushSubscriptionOptedIn') {
            return false;
          }
          return null;
        });
        addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      }
      await OneSignalService.initialize(appId: 'synthetic-app-id');
      calls.clear();
      final login = OneSignalService.loginUser(TestBackend.userId);
      await loginStarted.future.timeout(const Duration(seconds: 3));
      final logout = OneSignalService.logoutUser();
      releaseLogin.complete();
      await Future.wait([login, logout]);
      expect(calls.where((call) => call.method == 'OneSignal#optIn'), isEmpty);
      expect(calls.last.method, 'OneSignal#clearAll');

      delayLogin = false;
      calls.clear();
      backend.requests.clear();
      await Future.wait([
        waliStorageService.syncOneSignalTags([childA, childB]),
        waliStorageService.syncOneSignalTags([childB, childA]),
      ]);
      final logins = calls
          .where((call) => call.method == 'OneSignal#login')
          .toList();
      expect(logins, hasLength(1));
      expect(logins.single.arguments, {'externalId': 'a' * 64});
      expect(
        backend.requests.where(
          (request) => request.url.path.endsWith('siab_my_push_identity'),
        ),
        hasLength(1),
      );
      await OneSignalService.logoutUser();
    },
  );
}
