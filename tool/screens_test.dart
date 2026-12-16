// Renders the main screens to PNG files (for looking at them, not a check).
// flutter test tool/screens_test.dart --update-goldens
import 'dart:io';

import 'package:bellotti_connect/app.dart';
import 'package:bellotti_connect/defaults.dart';
import 'package:bellotti_connect/main.dart';
import 'package:bellotti_connect/store.dart';
import 'package:bellotti_connect/ui/host_edit.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

Future<void> _fonts() async {
  final dir = '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts';
  final roboto = FontLoader('Roboto');
  for (final w in ['Regular', 'Medium', 'Bold']) {
    roboto.addFont(Future.value(ByteData.sublistView(File('$dir/Roboto-$w.ttf').readAsBytesSync())));
  }
  await roboto.load();
  final icons = FontLoader('MaterialIcons')
    ..addFont(Future.value(ByteData.sublistView(File('$dir/MaterialIcons-Regular.otf').readAsBytesSync())));
  await icons.load();
}

void main() {
  setUpAll(() async {
    await _fonts();
    // As on a touch screen: no keyboard-focus rings in the pictures.
    FocusManager.instance.highlightStrategy = FocusHighlightStrategy.alwaysTouch;
    App.initWith(AppStore.at(Directory.systemTemp.createTempSync('bc'), '', hosts: bellottiHosts()));
  });

  Future<void> shot(WidgetTester t, Size size, Widget home, String name) async {
    // flutter_test draws shadows as black outlines; draw them as the app does.
    debugDisableShadows = false;
    t.view.physicalSize = size * 2;
    t.view.devicePixelRatio = 2;
    await t.pumpWidget(home);
    await t.pump(const Duration(milliseconds: 300));
    await expectLater(find.byType(MaterialApp), matchesGoldenFile('out/$name.png'));
    debugDisableShadows = true;
  }

  for (final dark in [false, true]) {
    final m = dark ? 'dark' : 'light';
    Widget app(Widget home) => MaterialApp(
      theme: appTheme(ColorScheme.fromSeed(seedColor: seed)),
      darkTheme: appTheme(ColorScheme.fromSeed(seedColor: seed, brightness: Brightness.dark)),
      themeMode: dark ? ThemeMode.dark : ThemeMode.light,
      debugShowCheckedModeBanner: false,
      home: home,
    );
    testWidgets('home $m', (t) async {
      App.i.themeMode.value = dark ? ThemeMode.dark : ThemeMode.light;
      await shot(t, const Size(1000, 800), const BellottiConnect(), 'home-desktop-$m');
      await shot(t, const Size(390, 844), const BellottiConnect(), 'home-phone-$m');
    });
    testWidgets('edit $m', (t) async {
      await shot(t, const Size(390, 844), app(HostEditScreen(host: App.i.store.byId['shades-daq']!)), 'login-phone-$m');
      await shot(t, const Size(390, 844), app(const HostEditScreen()), 'new-phone-$m');
    });
  }
}
