/// Actions that start outside the window: the tray menu (desktop), the home
/// screen widget (Android) and the app icon's shortcuts (Android, iOS).
/// Each is a string, `page:HOST:BUTTON`, `files:HOST`, `terminal:HOST` or
/// `daq:HOST` (its WebDAQ status),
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
import 'ui/webdaq_screen.dart';
import 'webdaq.dart';

String pageAction(Host h, Forward f) => 'page:${h.id}:${f.label}';
String filesAction(Host h) => 'files:${h.id}';
String terminalAction(Host h) => 'terminal:${h.id}';
String daqAction(Host h) => 'daq:${h.id}';

/// The DAQs read last, one line each: "12C+12C DAQ: Run 1016 · 1 h 15 min".
List<({String text, String action})> daqLines() => [
  for (final e in App.i.daq.entries)
    if (App.i.store.byId[e.key] case final h?) (text: '${h.name}: ${shortLine(e.value)}', action: daqAction(h)),
];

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
    case 'daq':
      if (StatusView.shown.containsKey(host.id)) return; // already open: one reader per DAQ
      await Navigator.push(context, MaterialPageRoute<void>(builder: (_) => WebDaqScreen(host: host)));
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
  var last = '';
  Future<void> publish() async {
    final items = jsonEncode([
      for (final f in favourites(6)) {'t': f.title, 'a': f.action},
    ]);
    final lines = daqLines();
    // The time of the oldest reading: the widget is only as fresh as that.
    final at = App.i.daq.values.map((s) => s.at).fold<DateTime?>(null, (a, b) => a == null || b.isBefore(a) ? b : a);
    final now = DateTime.now();
    String two(int n) => n.toString().padLeft(2, '0');
    // The widget stays as it is when the app is closed: say when it was read,
    // with the date when not today.
    final when = at == null
        ? ''
        : '${at.year == now.year && at.month == now.month && at.day == now.day ? '' : '${at.year}-${two(at.month)}-${two(at.day)} '}'
              '${two(at.hour)}:${two(at.minute)}';
    final state = lines.isEmpty || at == null ? '' : '${lines.take(3).map((l) => l.text).join('\n')}\nRead $when';
    // Only when something shown changed (sync progress changes often).
    if ('$items$state' == last) return;
    final itemsChanged = !last.startsWith(items);
    last = '$items$state';
    if (itemsChanged) {
      try {
        await qa.setShortcutItems([for (final f in favourites(4)) ShortcutItem(type: f.action, localizedTitle: f.title)]);
      } catch (_) {}
    }
    if (!Platform.isAndroid) return;
    try {
      await HomeWidget.saveWidgetData<String>('items', items);
      await HomeWidget.saveWidgetData<String>('state', state);
      await HomeWidget.updateWidget(qualifiedAndroidName: 'io.github.skowrons94.bellotti_connect.ShortcutsWidget');
    } catch (_) {}
  }

  await publish();
  App.i.changes.listen((_) => publish());
}

void _fromWidget(Uri? uri) {
  final a = uri?.queryParameters['a'];
  if (a != null) runAction(a);
}
