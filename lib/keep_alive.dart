/// Keeps a copy going when the app is not on the screen, as far as each
/// system allows:
/// - Android: a foreground service while a copy runs (a "Copying runs"
///   notification); the app then keeps running in the background.
/// - Phones: the screen stays on while a copy runs and the app is shown.
/// - iOS cannot run a long copy in the background: the app must stay open.
/// - Desktop: closing the window only hides it (desktop.dart).
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import 'app.dart';
import 'transfer.dart';

@pragma('vm:entry-point')
void _serviceStart() => FlutterForegroundTask.setTaskHandler(_Idle());

/// The service only keeps the app alive; the copy runs in the app itself.
class _Idle extends TaskHandler {
  @override
  Future<void> onStart(DateTime timestamp, TaskStarter starter) async {}
  @override
  void onRepeatEvent(DateTime timestamp) {}
  @override
  Future<void> onDestroy(DateTime timestamp, bool isTimeout) async {}
}

bool _on = false, _awake = false;
Future<void> _chain = Future.value();
void startKeepAlive() {
  if (!Platform.isAndroid && !Platform.isIOS) return;
  if (Platform.isAndroid) {
    FlutterForegroundTask.init(
      androidNotificationOptions: AndroidNotificationOptions(
        channelId: 'copies',
        channelName: 'Copies',
        channelDescription: 'Shown while copying or connected.',
        onlyAlertOnce: true,
      ),
      iosNotificationOptions: const IOSNotificationOptions(showNotification: false, playSound: false),
      foregroundTaskOptions: ForegroundTaskOptions(
        eventAction: ForegroundTaskEventAction.nothing(),
        allowWakeLock: true,
        allowWifiLock: true,
      ),
    );
  }
  App.i.syncs.changes.listen((_) => _follow());
  App.i.tunnels.changes.listen((_) => _follow());
  App.i.transfers.changes.listen((_) => _follow());
  App.i.changes.listen((_) => _follow()); // connections, the alarm watch
}

/// What must go on while the app is in the background (Android freezes it):
/// a copy, a download or upload, an open tunnel (its page is in the browser),
/// the alarm watch with a DAQ connected.
bool get _needed =>
    App.i.syncs.copying ||
    (App.i.alarms.on && App.i.store.hosts.any((h) => App.i.connections.isConnected(h.id))) ||
    App.i.tunnels.all.isNotEmpty ||
    App.i.transfers.list.any((t) => t.state == TransferState.running);

/// One change at a time, each until the state matches what copies need
/// now: a copy ending while the permission is asked never leaves the
/// notification behind.
void _follow() => _chain = _chain.then((_) => _apply()).catchError((_) {});

Future<void> _apply() async {
  while (_needed != _on || App.i.syncs.copying != _awake) {
    final copying = _needed;
    _on = copying;
    // The screen stays on only for a copy of runs.
    if (App.i.syncs.copying != _awake) {
      _awake = App.i.syncs.copying;
      try {
        await WakelockPlus.toggle(enable: _awake);
      } catch (_) {}
      try {
        if (Platform.isAndroid && await FlutterForegroundTask.isRunningService) {
          await FlutterForegroundTask.updateService(notificationTitle: _awake ? 'Copying runs' : 'Connected');
        }
      } catch (_) {}
    }
    if (!Platform.isAndroid) continue;
    try {
      if (copying) {
        if (await FlutterForegroundTask.checkNotificationPermission() != NotificationPermission.granted) {
          await FlutterForegroundTask.requestNotificationPermission();
        }
        if (!await FlutterForegroundTask.isRunningService) {
          await FlutterForegroundTask.startService(
            serviceId: 4242,
            serviceTypes: [ForegroundServiceTypes.dataSync],
            notificationTitle: App.i.syncs.copying ? 'Copying runs' : 'Connected',
            notificationText: 'Bellotti Connect',
            callback: _serviceStart,
          );
        }
      } else if (await FlutterForegroundTask.isRunningService) {
        await FlutterForegroundTask.stopService();
      }
    } catch (_) {
      // No service (an old Android, a refused permission): the copy goes on
      // while the app is shown.
    }
  }
}
