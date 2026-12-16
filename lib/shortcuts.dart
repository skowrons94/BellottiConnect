/// Actions that start outside the window: the tray menu (desktop), the home
/// screen widget (Android) and the app icon's shortcuts (Android, iOS).
/// Each is a string, `page:HOST:BUTTON`, `files:HOST` or `terminal:HOST`,
/// so the platforms can store and pass it back.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:home_widget/home_widget.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quick_actions/quick_actions.dart';

import 'app.dart';
import 'model.dart';
import 'ui/files.dart';
import 'ui/home.dart';
import 'ui/terminal.dart';

String pageAction(Host h, Forward f) => 'page:${h.id}:${f.label}';
String filesAction(Host h) => 'files:${h.id}';
String terminalAction(Host h) => 'terminal:${h.id}';

/// Runs [action] in the window (which must be showing).
Future<void> runAction(String action) async {
  final i = action.indexOf(':');
  if (i < 0) return;
  final kind = action.substring(0, i);
  final rest = action.substring(i + 1);
  final hostId = kind == 'page' ? rest.split(':').first : rest;
  final host = App.i.store.byId[hostId];
  final context = await _context();
  if (host == null || context == null || !context.mounted) return;
  switch (kind) {
    case 'page':
      final label = rest.substring(hostId.length + 1);
      final f = host.forwards.where((f) => f.label == label).firstOrNull;
      if (f != null) await useForward(context, host, f);
    case 'files':
      await Navigator.push(context, MaterialPageRoute<void>(builder: (_) => FilesScreen(host: host)));
    case 'terminal':
      await Navigator.push(context, MaterialPageRoute<void>(builder: (_) => TerminalScreen(host: host)));
  }
}

/// The navigator's context, once the first frame is up.
Future<BuildContext?> _context() async {
  for (var n = 0; n < 50 && navigatorKey.currentContext == null; n++) {
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
  return navigatorKey.currentContext;
}

/// The page buttons, then Files of the computers with a data folder: what a
/// widget or a shortcut offers, at most [max].
List<({String title, String action})> favourites(int max) {
  final hosts = App.i.store.hosts;
  return [
    for (final h in hosts)
      for (final f in h.forwards) (title: '${f.label} · ${h.name}', action: pageAction(h, f)),
    for (final h in hosts)
      if (h.startPath.isNotEmpty) (title: 'Files · ${h.name}', action: filesAction(h)),
  ].take(max).toList();
}

/// Phones: the app icon's shortcuts and the Android home screen widget follow
/// the host list; a tap on either runs its action.
Future<void> startMobileShortcuts() async {
  if (!Platform.isAndroid && !Platform.isIOS) return;
  const qa = QuickActions();
  try {
    await qa.initialize((type) => runAction(type));
  } catch (_) {}
  if (Platform.isAndroid) {
    HomeWidget.widgetClicked.listen(_fromWidget);
    try {
      _fromWidget(await HomeWidget.initiallyLaunchedFromHomeWidget());
    } catch (_) {}
  }
  Future<void> publish() async {
    try {
      await qa.setShortcutItems([for (final f in favourites(4)) ShortcutItem(type: f.action, localizedTitle: f.title)]);
    } catch (_) {}
    if (!Platform.isAndroid) return;
    try {
      await HomeWidget.saveWidgetData<String>(
        'items',
        jsonEncode([
          for (final f in favourites(6)) {'t': f.title, 'a': f.action},
        ]),
      );
      await HomeWidget.updateWidget(qualifiedAndroidName: 'io.github.skowrons94.bellotti_connect.ShortcutsWidget');
    } catch (_) {}
  }

  await publish();
  App.i.store.changes.listen((_) => publish());
}

void _fromWidget(Uri? uri) {
  final a = uri?.queryParameters['a'];
  if (a != null) runAction(a);
}
