import 'dart:async';
import 'safe_log.dart';

/// Schedules the next poll after the preceding refresh completes.
class RefreshScheduler {
  RefreshScheduler(this.refresh, this.interval);

  final Future<void> Function() refresh;
  final Duration interval;
  Timer? _timer;
  bool _running = false;
  bool _active = false;

  bool get isActive => _active;

  void start() {
    _active = true;
    _schedule();
  }

  void stop() {
    _active = false;
    _timer?.cancel();
    _timer = null;
  }

  void _schedule() {
    if (!_active || _running || _timer != null) return;
    _timer = Timer(interval, () async {
      _timer = null;
      if (!_active) return;
      _running = true;
      try {
        await refresh();
      } catch (_) {
        SafeLog.debug('refresh_scheduler.refresh_failed');
      } finally {
        _running = false;
        _schedule();
      }
    });
  }
}
