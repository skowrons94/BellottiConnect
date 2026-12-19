import 'package:bellotti_connect/model.dart';
import 'package:bellotti_connect/ui/webdaq_screen.dart';
import 'package:bellotti_connect/webdaq.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets('the status page shows the run, rates, beam, alarms, devices and what was not read', (t) async {
    final s = Status(DateTime.now(), {'experiment': {'title': '12C+12C 2026'}})
      ..running = true
      ..run = 1016
      ..started = DateTime.now().subtract(const Duration(minutes: 75))
      ..boards = [BoardRates('V1724 0', 1500, 2, false), BoardRates('V1724 1', 0, 0, true)]
      ..boardCount = 2
      ..boardsFailed = 1
      ..currentModule = 'tetramm'
      ..currentConnected = true
      ..current = 1.5
      ..charge = 123.4
      ..alarms = [Alarm('critical', 'Beamline pressure high', ['2e-5 mbar'], false)]
      ..devices = [Device('Maxi Gauge', 'stale', '', [('Beamline', '2.1e-6 mbar', 'ok')])]
      ..checks = 'warn'
      ..problems = ['Disk'];
    s.gaps['slow control'] = 'older version';
    await t.pumpWidget(MaterialApp(
      home: Scaffold(body: StatusList(status: s, host: Host(id: 'x', name: 'DAQ', hostname: 'h'))),
    ));
    expect(find.text('Run 1016 · 1 h 15 min'), findsOneWidget);
    expect(find.textContaining('12C+12C 2026 · read '), findsOneWidget);
    expect(find.textContaining('not updated'), findsNothing);
    expect(find.text('Beamline pressure high'), findsOneWidget);
    expect(find.text('1.50 k/s · lost 2.0 /s'), findsOneWidget);
    expect(find.text('Error'), findsOneWidget);
    await t.scrollUntilVisible(find.text('No answer'), 200);
    expect(find.text('1.500 µA'), findsOneWidget);
    expect(find.text('123.40 µC'), findsOneWidget);
    await t.scrollUntilVisible(find.text('Not read: slow control (older version)'), 200);
    expect(find.text('Warnings'), findsOneWidget);
  });

  testWidgets('an old reading says so', (t) async {
    final s = Status(DateTime.now().subtract(const Duration(minutes: 3)), {})..run = 5;
    await t.pumpWidget(MaterialApp(home: Scaffold(body: StatusList(status: s, host: Host(id: 'x', name: 'DAQ', hostname: 'h')))));
    expect(find.textContaining('not updated'), findsOneWidget);
  });

  test('the run line while idle', () {
    final s = Status(DateTime.now(), {})..run = 1017;
    expect(runLine(s), 'Idle · next run 1017');
  });
}
