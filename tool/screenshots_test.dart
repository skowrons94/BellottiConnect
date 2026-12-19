// Screenshots of the real app screens, with the real fonts, real SSH
// connections and a real WebDAQ. Not part of the tests (it needs the network):
//   BC_KEY=... BC_PW_FILE=... BC_TOKEN=... BC_WEBDAQ=127.0.0.1:5099 BC_OUT=dir \
//   flutter test tool/screenshots_test.dart
// BC_SYNC_DST: a folder on bellotti-data for the sync screens.
// ignore_for_file: invalid_use_of_visible_for_testing_member, overridden_fields, use_super_parameters, prefer_is_empty
import 'dart:io';
import 'dart:ui' as ui;

import 'package:bellotti_connect/app.dart';
import 'package:bellotti_connect/defaults.dart';
import 'package:bellotti_connect/main.dart';
import 'package:bellotti_connect/model.dart';
import 'package:bellotti_connect/store.dart';
import 'package:bellotti_connect/syncs.dart';
import 'package:bellotti_connect/ui/sync_screen.dart';
import 'package:bellotti_connect/ui/webdaq_screen.dart';
import 'package:bellotti_connect/ui/write_entry.dart';
import 'package:bellotti_connect/webdaq.dart';
import 'package:dartssh2/dartssh2.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

final env = Platform.environment;

class DemoSecrets extends KeychainSecrets {
  @override
  Future<String?> password(String id) async => id == 'daq-12c12c-2' ? File(env['BC_PW_FILE']!).readAsStringSync().trim() : null;
  @override
  Future<void> setPassword(String id, String? v) async {}
  @override
  Future<String?> privateKey(String id) async => id == 'bellotti-data' ? File(env['BC_KEY']!).readAsStringSync() : null;
  @override
  Future<String?> passphrase(String id) async => null;
  @override
  Future<String?> webdaqToken(String id) async => id == 'my-sim-daq' ? env['BC_TOKEN'] : null;
  @override
  Future<void> setWebdaqToken(String id, String? v) async {}
}

class DemoStore extends AppStore {
  DemoStore(Directory dir, String keys, {List<Host>? hosts}) : super.at(dir, keys, hosts: hosts);
  @override
  final KeychainSecrets secrets = DemoSecrets();
}

Future<void> fonts() async {
  const base = '/data0/skowrons/tools/flutter/bin/cache/artifacts/material_fonts';
  final roboto = FontLoader('Roboto');
  for (final w in ['Regular', 'Medium', 'Bold', 'Light']) {
    roboto.addFont(File('$base/Roboto-$w.ttf').readAsBytes().then((b) => ByteData.view(b.buffer)));
  }
  await roboto.load();
  final icons = FontLoader('MaterialIcons')..addFont(File('$base/MaterialIcons-Regular.otf').readAsBytes().then((b) => ByteData.view(b.buffer)));
  await icons.load();
}

/// Lets real network work happen, pumping frames, until [done] or [max].
Future<void> settle(WidgetTester t, {bool Function()? done, Duration max = const Duration(seconds: 30)}) async {
  final end = DateTime.now().add(max);
  while (DateTime.now().isBefore(end)) {
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 150)));
    await t.pump(const Duration(milliseconds: 16));
    if (done != null && done()) break;
  }
  // Let page transitions finish.
  for (var i = 0; i < 30; i++) {
    await t.pump(const Duration(milliseconds: 20));
  }
}

int shot = 0;
Future<void> capture(WidgetTester t, String name) async {
  final boundary = t.renderObject<RenderRepaintBoundary>(find.byKey(rootKey));
  final out = env['BC_OUT']!;
  await t.runAsync(() async {
    final img = await boundary.toImage(pixelRatio: t.view.devicePixelRatio);
    final png = await img.toByteData(format: ui.ImageByteFormat.png);
    shot++;
    await File('$out/${shot.toString().padLeft(2, '0')}-$name.png').writeAsBytes(png!.buffer.asUint8List());
  });
}

final rootKey = GlobalKey();

void main() {
  testWidgets('screens', (t) async {
    debugDisableShadows = false; // real shadows, not the test's black outlines
    await t.runAsync(fonts);
    t.view.physicalSize = const Size(1080, 2340);
    t.view.devicePixelRatio = 2.625;
    final dir = await t.runAsync(() => Directory.systemTemp.createTemp('bcshots'));
    final hosts = bellottiHosts();
    hosts.firstWhere((h) => h.id == 'bellotti-data').username = env['BC_USER'] ?? '';
    hosts.add(
      Host(
        id: 'my-sim-daq',
        name: 'WebDAQ (simulation)',
        hostname: '127.0.0.1',
        username: 'demo',
        group: 'Demo',
        forwards: [Forward(label: 'WebDAQ', remotePort: 5099)],
      ),
    );
    final store = DemoStore(dir!, File('assets/known_hosts').readAsStringSync(), hosts: hosts);
    App.initWith(store);
    final w = env['BC_WEBDAQ']!.split(':');
    // Only the simulated DAQ is reached this way; the others as in the app.
    webdaqOverride = (h, token) => h.id == 'my-sim-daq' ? WebDaq(() => SSHSocket.connect(w[0], int.parse(w[1])), token) : null;

    await t.pumpWidget(RepaintBoundary(key: rootKey, child: const BellottiConnect()));
    await t.pump();
    final nav = navigatorKey.currentState!;
    final sim = store.byId['my-sim-daq']!;

    // Home before anything was read.
    await capture(t, 'home');

    // The status of the simulated DAQ (a run going).
    nav.push(MaterialPageRoute<void>(builder: (_) => WebDaqScreen(host: sim)));
    await settle(t, done: () => App.i.daq.containsKey(sim.id));
    await settle(t, max: const Duration(seconds: 2));
    await capture(t, 'status');
    await t.drag(find.byType(ListView).last, const Offset(0, -900));
    await t.pump();
    await capture(t, 'status-more');

    // Its logbook, and the entry with the spectrum.
    await t.tap(find.text('Logbook'));
    await settle(t, done: () => find.text('Target 3 in, beam on target').evaluate().isNotEmpty);
    await settle(t, max: const Duration(seconds: 1));
    await capture(t, 'logbook');
    await t.tap(find.text('Target 3 in, beam on target').first);
    await settle(t, done: () => find.byType(Image).evaluate().isNotEmpty, max: const Duration(seconds: 20));
    await settle(t, max: const Duration(seconds: 2));
    await capture(t, 'entry');
    nav.pop();
    await t.pump();

    // Writing an entry.
    nav.push(MaterialPageRoute<void>(builder: (_) => WriteEntryScreen(host: sim)));
    await settle(t, max: const Duration(seconds: 3));
    await t.enterText(find.widgetWithText(TextField, 'Subject'), 'Gauge 2 back to normal');
    await t.enterText(find.widgetWithText(TextField, 'Text'), 'After reseating the cable it reads 2.1e-6 mbar, stable for an hour.');
    await settle(t, max: const Duration(seconds: 1));
    await capture(t, 'write');
    nav.pop();
    nav.pop();
    await t.pump();

    // Home, with the DAQ line.
    await settle(t, max: const Duration(seconds: 1));
    await capture(t, 'home-daq');

    // Overview. The real DAQs need their owner's token, which this demo has
    // not: only the simulated one is listed here.
    final saved = {for (final h in store.hosts) h.id: List.of(h.forwards)};
    for (final h in store.hosts) {
      if (h.id != sim.id) h.forwards.removeWhere((f) => f.label == 'WebDAQ');
    }
    nav.push(MaterialPageRoute<void>(builder: (_) => const OverviewScreen()));
    await settle(t, done: () => find.textContaining('Run 1016').evaluate().isNotEmpty, max: const Duration(seconds: 30));
    await settle(t, max: const Duration(seconds: 2));
    await capture(t, 'overview');
    nav.pop();
    for (final h in store.hosts) {
      h.forwards
        ..clear()
        ..addAll(saved[h.id]!);
    }
    await t.pump();

    // A sync: the 12C+12C DAQ's runs to a folder (real SSH).
    final dst = env['BC_SYNC_DST'];
    if (dst != null) {
      final pair = SyncPair(
        id: 'demo',
        name: '12C+12C to luna04',
        srcHost: 'daq-12c12c-2',
        dstHost: 'bellotti-data',
        dstDir: dst,
        sources: [
          SyncSource(path: '/data/12C12C/data', kind: 'runs', into: 'data', label: 'Runs'),
          SyncSource(path: '/data/12C12C/app.db', kind: 'file', label: 'Database'),
        ],
      );
      await t.runAsync(() => App.i.syncs.put(pair));
      nav.push(MaterialPageRoute<void>(builder: (_) => const SyncsScreen()));
      await settle(t, max: const Duration(seconds: 1));
      await capture(t, 'syncs');
      nav.push(MaterialPageRoute<void>(builder: (_) => SyncRunsScreen(pair: pair)));
      await settle(t, done: () => find.textContaining('to copy').evaluate().isNotEmpty, max: const Duration(seconds: 120));
      await settle(t, max: const Duration(seconds: 1));
      await capture(t, 'sync-compare');
      // Copy only the newest run (held back: the DAQ's state is not known here).
      await t.tap(find.byType(PopupMenuButton<String>).last);
      await settle(t, max: const Duration(seconds: 1));
      await t.tap(find.text('Choose none'));
      await t.pump();
      await t.tap(find.text('run1'));
      await t.pump();
      await t.tap(find.textContaining('Copy 1 ·'));
      await settle(t, done: () => App.i.syncs.runningFor(pair) == null, max: const Duration(seconds: 120));
      await settle(t, done: () => find.textContaining('Copied').evaluate().isNotEmpty && find.textContaining('to copy').evaluate().isNotEmpty, max: const Duration(seconds: 60));
      await settle(t, max: const Duration(seconds: 2));
      await capture(t, 'sync-after');
      // The big file of run0 only (the database stays): progress, then stop.
      await t.tap(find.text('app.db'));
      await t.pump();
      await t.tap(find.textContaining('Copy 1 ·'));
      await settle(t, max: const Duration(seconds: 12));
      await capture(t, 'sync-progress');
      nav.pop();
      await settle(t, max: const Duration(seconds: 2));
      await capture(t, 'syncs-running');
      App.i.syncs.runningFor(pair)?.cancel();
      await settle(t, done: () => App.i.syncs.runningFor(pair) == null, max: const Duration(seconds: 30));
      nav.pop();
      await settle(t, max: const Duration(seconds: 1));
      await capture(t, 'home-end');
      nav.push(MaterialPageRoute<void>(builder: (_) => SyncEditScreen(pair: pair)));
      await settle(t, max: const Duration(seconds: 1));
      await capture(t, 'sync-edit');
      nav.pop();
      await t.pump();
    }

    // The 12C+12C computers, with the Windows PC's remote desktop.
    await t.scrollUntilVisible(find.text('12C+12C Windows'), 300, scrollable: find.byType(Scrollable).first);
    await t.drag(find.byType(Scrollable).first, const Offset(0, -250));
    await settle(t, max: const Duration(seconds: 1));
    await capture(t, 'home-12c12c');

    // Dark, and a wide desktop window.
    await t.runAsync(() => App.i.setThemeMode(ThemeMode.dark));
    nav.push(MaterialPageRoute<void>(builder: (_) => WebDaqScreen(host: sim)));
    await settle(t, max: const Duration(seconds: 4));
    await capture(t, 'status-dark');
    nav.pop();
    await t.runAsync(() => App.i.setThemeMode(ThemeMode.light));
    t.view.physicalSize = const Size(1400, 900);
    t.view.devicePixelRatio = 1.0;
    await t.pump();
    await settle(t, max: const Duration(seconds: 1));
    await capture(t, 'desktop-home');

    App.i.syncs.dispose();
    App.i.connections.disconnectAll();
    await settle(t, max: const Duration(seconds: 1));
  }, timeout: const Timeout(Duration(minutes: 10)));
}
