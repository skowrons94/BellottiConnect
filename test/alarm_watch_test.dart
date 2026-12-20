import 'package:bellotti_connect/alarm_watch.dart';
import 'package:bellotti_connect/webdaq.dart';
import 'package:flutter_test/flutter_test.dart';

Status st(List<Alarm> alarms, {int failed = 0}) => Status(DateTime.now(), {})
  ..alarms = alarms
  ..boardsFailed = failed;

void main() {
  test('each new alarm once; again after it ended; nothing while off', () {
    final said = <String>[];
    final w = AlarmWatch((t, b) => said.add(t));
    final high = Alarm('critical', 'Pressure high', ['2e-5 mbar'], false);
    w.update('d', 'DAQ', st([high]));
    expect(said, isEmpty); // off
    w.on = true;
    w.update('d', 'DAQ', st([high]));
    w.update('d', 'DAQ', st([high]));
    expect(said, ['DAQ: Pressure high']);
    w.update('d', 'DAQ', st([Alarm('critical', 'Pressure high', [], true)])); // acknowledged
    w.update('d', 'DAQ', st([high]));
    expect(said.length, 2);
    w.update('d', 'DAQ', st([high], failed: 1));
    expect(said.last, 'DAQ: board error');
  });

  test('a watched DAQ that disconnects is said once', () {
    final said = <String>[];
    final w = AlarmWatch((t, b) => said.add(t))..on = true;
    w.lost('d', 'DAQ');
    expect(said, isEmpty); // never watched
    w.update('d', 'DAQ', st([]));
    w.lost('d', 'DAQ');
    w.lost('d', 'DAQ');
    expect(said, ['DAQ: not watched']);
  });
}
