/// System notifications (alarms). Quiet where the system has none.
library;

import 'dart:io';

import 'package:flutter_local_notifications/flutter_local_notifications.dart';

final _plugin = FlutterLocalNotificationsPlugin();
bool _ready = false;
var _id = 0;

const _android = AndroidNotificationDetails(
  'alarms',
  'DAQ alarms',
  channelDescription: 'New alarms of the DAQs this device watches.',
  importance: Importance.max,
  priority: Priority.high,
  category: AndroidNotificationCategory.alarm,
);

Future<void> initNotifications() async {
  try {
    _ready = await _plugin.initialize(
          settings: const InitializationSettings(
            android: AndroidInitializationSettings('@mipmap/ic_launcher'),
            iOS: DarwinInitializationSettings(),
            macOS: DarwinInitializationSettings(),
            linux: LinuxInitializationSettings(defaultActionName: 'Open'),
            windows: WindowsInitializationSettings(
              appName: 'Bellotti Connect',
              appUserModelId: 'io.github.skowrons94.bellotti_connect',
              guid: '6f0f5f3e-8c3b-4e5e-9d1a-2b7c4c1d9a61',
            ),
          ),
        ) ??
        false;
  } catch (_) {
    _ready = false;
  }
}

/// Asks to be allowed to notify (Android 13+, iOS, macOS); whether allowed.
Future<bool> allowNotifications() async {
  try {
    if (Platform.isAndroid) {
      return await _plugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()?.requestNotificationsPermission() ?? true;
    }
    if (Platform.isIOS) {
      return await _plugin.resolvePlatformSpecificImplementation<IOSFlutterLocalNotificationsPlugin>()?.requestPermissions(alert: true, sound: true) ?? true;
    }
    if (Platform.isMacOS) {
      return await _plugin.resolvePlatformSpecificImplementation<MacOSFlutterLocalNotificationsPlugin>()?.requestPermissions(alert: true, sound: true) ?? true;
    }
  } catch (_) {}
  return true;
}

void showNotification(String title, String body) {
  if (!_ready) return;
  _plugin
      .show(
        id: _id++ % 1000,
        title: title,
        body: body,
        notificationDetails: const NotificationDetails(
          android: _android,
          iOS: DarwinNotificationDetails(presentSound: true),
          macOS: DarwinNotificationDetails(presentSound: true),
        ),
      )
      .catchError((_) {});
}
