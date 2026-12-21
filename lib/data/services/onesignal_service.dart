import 'package:onesignal_flutter/onesignal_flutter.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show FunctionException;

import '../../core/constants.dart';
import '../../core/safe_log.dart';
import '../models/wali_murid_models.dart';
import 'supabase_service.dart';
import 'wali_storage_service.dart';

enum PushDispatchStatus {
  accepted('Notifikasi diterima layanan pengiriman.'),
  partial('Sebagian target notifikasi belum tersedia.'),
  noRecipients('Belum ada penerima notifikasi aktif.'),
  queued('Notifikasi masih diproses.'),
  failed('Pengiriman notifikasi gagal.'),
  unavailable('Status pengiriman belum dapat dipastikan.');

  const PushDispatchStatus(this.message);
  final String message;

  static PushDispatchStatus fromResponse(Object? body) {
    if (body is! Map) return unavailable;
    switch (body['status']) {
      case 'accepted':
      case 'already_accepted':
        return body['accepted'] == true ? accepted : unavailable;
      case 'partial':
        return partial;
      case 'no_recipients':
        return noRecipients;
      case 'in_progress':
      case 'retry_scheduled':
        return queued;
      case 'failed':
      case 'expired':
        return failed;
      default:
        return unavailable;
    }
  }
}

/// The SDK receives an opaque adult-account identity from the server.
/// Sending is event-based only; the client cannot choose recipients or content.
class OneSignalService {
  static bool _isInitialized = false;
  static String? _identifiedUserId;
  static String? _requestedUserId;
  static int _identityGeneration = 0;
  static Future<void> _identityQueue = Future.value();

  static Future<void> initialize({String? appId}) async {
    final configuredAppId = appId ?? AppConstants.onesignalAppId;
    if (_isInitialized || configuredAppId.isEmpty) return;
    try {
      await OneSignal.Debug.setLogLevel(OSLogLevel.none);
      await OneSignal.Debug.setAlertLevel(OSLogLevel.none);
      await OneSignal.initialize(configuredAppId);
      // Detach legacy student/NIS aliases and prevent delivery before login.
      await _detach();
      _isInitialized = true;
      OneSignal.Notifications.addForegroundWillDisplayListener((event) {
        if (!_hasCurrentIdentity) {
          event.preventDefault();
          return;
        }
        _handleIncomingPush(event.notification);
      });
      OneSignal.Notifications.addClickListener((event) {
        if (_hasCurrentIdentity) {
          _handleIncomingPush(event.notification);
        }
      });
    } catch (_) {
      SafeLog.debug('push.initialize_failed');
    }
  }

  static bool get _hasCurrentIdentity =>
      _identifiedUserId != null &&
      supabaseService.currentUserId == _identifiedUserId &&
      supabaseService.isAuthenticated;

  static void _handleIncomingPush(OSNotification notification) {
    final data = notification.additionalData ?? {};
    final type = data['type']?.toString() ?? 'pengumuman';
    // Transaction events are loaded from the authorized server inbox. A push
    // is only a generic reminder and must not create duplicate inbox entries.
    if ({
      'siab_event',
      'absensi',
      'absensi_status_update',
      'surat',
    }.contains(type)) {
      return;
    }
    final safeData = <String, dynamic>{
      for (final key in ['type', 'siswa_id', 'surat_id', 'event_id'])
        if (data.containsKey(key)) key: data[key],
    };
    waliStorageService.saveInAppNotification(
      WaliNotificationItem(
        id: notification.notificationId,
        title: notification.title ?? 'Pemberitahuan sekolah',
        message: notification.body ?? '',
        timestamp: DateTime.now(),
        type: type,
        isRead: false,
        author: 'Sekolah',
        data: safeData,
      ),
    );
  }

  static Future<void> loginUser(String userId) {
    if (!_isInitialized ||
        !supabaseService.isAuthenticated ||
        supabaseService.currentUserId != userId) {
      return Future.value();
    }
    if (_requestedUserId == userId) return _identityQueue;
    _requestedUserId = userId;
    _identifiedUserId = null;
    final generation = ++_identityGeneration;
    bool current() =>
        generation == _identityGeneration &&
        supabaseService.isAuthenticated &&
        supabaseService.currentUserId == userId;
    _identityQueue = _identityQueue.then((_) async {
      if (!current()) return;
      try {
        await _detach();
        if (!current()) return;
        // This private random identity is never the user/student ID or NIS.
        final identity = await supabaseService.client
            .rpc('siab_my_push_identity')
            .timeout(const Duration(seconds: 8));
        if (!current()) return;
        if (identity is! String ||
            !RegExp(r'^[a-f0-9]{64}$').hasMatch(identity)) {
          throw StateError('Push identity unavailable');
        }
        await OneSignal.login(identity);
        if (!current()) return;
        await OneSignal.User.pushSubscription.optIn();
        if (current()) _identifiedUserId = userId;
      } catch (_) {
        if (generation == _identityGeneration) _requestedUserId = null;
        SafeLog.debug('push.identity_unavailable');
      }
    });
    return _identityQueue;
  }

  static Future<void> logoutUser() {
    _identityGeneration++;
    _requestedUserId = null;
    _identifiedUserId = null;
    if (!_isInitialized) return Future.value();
    _identityQueue = _identityQueue.then((_) async {
      try {
        await _detach();
      } catch (_) {
        SafeLog.debug('push.logout_failed');
      }
    });
    return _identityQueue;
  }

  static Future<void> _detach() async {
    // Always try both operations, even if the first platform call fails.
    try {
      await OneSignal.User.pushSubscription.optOut();
    } finally {
      try {
        await OneSignal.logout();
      } finally {
        try {
          await OneSignal.User.pushSubscription.optOut();
        } finally {
          await OneSignal.Notifications.clearAll();
        }
      }
    }
  }

  static Future<bool> sendAbsensiStatusUpdateNotification({
    required int siswaId,
    String? nis,
    required String namaSiswa,
    required String status,
    required String tanggal,
    String? keterangan,
  }) async =>
      (await requestAttendanceDelivery(siswaId: siswaId, tanggal: tanggal)) ==
      PushDispatchStatus.accepted;

  static Future<PushDispatchStatus> requestAttendanceDelivery({
    required int siswaId,
    required String tanggal,
  }) async {
    if (!supabaseService.isAuthenticated) return PushDispatchStatus.unavailable;
    try {
      final record = await supabaseService.client
          .from(DbTables.absensi)
          .select('id')
          .eq('siswa_id', siswaId)
          .eq('tanggal', tanggal)
          .maybeSingle();
      final id = record?['id'];
      if (id is! int) return PushDispatchStatus.unavailable;
      return requestEventDelivery(eventType: 'attendance', recordId: id);
    } catch (_) {
      SafeLog.debug('push.attendance_event_unavailable');
      return PushDispatchStatus.unavailable;
    }
  }

  static Future<bool> sendSuratDecisionNotification({required int suratId}) =>
      sendEvent(eventType: 'letter_decision', recordId: suratId);

  static Future<bool> sendEvent({
    required String eventType,
    required int recordId,
  }) async =>
      (await requestEventDelivery(eventType: eventType, recordId: recordId)) ==
      PushDispatchStatus.accepted;

  static Future<PushDispatchStatus> requestEventDelivery({
    required String eventType,
    required int recordId,
  }) async {
    if (!supabaseService.isAuthenticated ||
        recordId <= 0 ||
        !{'attendance', 'letter_decision'}.contains(eventType)) {
      return PushDispatchStatus.unavailable;
    }
    try {
      final result = await supabaseService.client.functions.invoke(
        'send-push',
        body: {'event_type': eventType, 'record_id': recordId},
      );
      final status = PushDispatchStatus.fromResponse(result.data);
      if (status == PushDispatchStatus.accepted && result.status != 200) {
        return PushDispatchStatus.unavailable;
      }
      return status;
    } on FunctionException catch (error) {
      final status = PushDispatchStatus.fromResponse(error.details);
      return status == PushDispatchStatus.accepted
          ? PushDispatchStatus.unavailable
          : status;
    } catch (_) {
      SafeLog.debug('push.event_delivery_failed');
      return PushDispatchStatus.unavailable;
    }
  }

  static bool get isSubscribed =>
      _isInitialized && (OneSignal.User.pushSubscription.optedIn ?? false);
  static String? get subscriptionId =>
      _isInitialized ? OneSignal.User.pushSubscription.id : null;
  static String? get pushToken =>
      _isInitialized ? OneSignal.User.pushSubscription.token : null;
}
