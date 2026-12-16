// Renders the main screens to PNG files (for looking at them, not a check).
// flutter test tool/screens_test.dart --update-goldens
import 'dart:io';

import 'package:bellotti_connect/app.dart';
import 'package:bellotti_connect/defaults.dart';
import 'package:bellotti_connect/main.dart';
import 'package:bellotti_connect/store.dart';
import 'package:bellotti_connect/ui/host_edit.dart';
import 'package:bellotti_connect/ui/shared_list.dart';
import 'package:flutter/rendering.dart';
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

  testWidgets('home, desktop', (t) => shot(t, const Size(900, 900), const BellottiConnect(), 'home-desktop'));
  testWidgets('home, phone', (t) => shot(t, const Size(390, 844), const BellottiConnect(), 'home-phone'));
  testWidgets('shared list, phone', (t) async {
    await shot(
      t,
      const Size(390, 844),
      MaterialApp(
        theme: ThemeData(fontFamily: 'Roboto'),
        debugShowCheckedModeBanner: false,
        home: const SharedListScreen(),
      ),
      'shared-phone',
    );
  });
  testWidgets('edit, phone', (t) async {
    final h = App.i.store.byId['shades-daq']!;
    await shot(
      t,
      const Size(390, 844),
      MaterialApp(
        theme: ThemeData(fontFamily: 'Roboto'),
        debugShowCheckedModeBanner: false,
        home: HostEditScreen(host: h),
      ),
      'edit-phone',
    );
  });
}
