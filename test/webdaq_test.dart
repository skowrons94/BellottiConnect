import 'dart:convert';
import 'dart:io';

import 'package:bellotti_connect/webdaq.dart';
import 'package:dartssh2/dartssh2.dart';
import 'package:flutter_test/flutter_test.dart';

/// A WebDAQ with the answers of the real one (shapes from its routes).
Future<HttpServer> fakeWebDaq({bool running = true}) async {
  final s = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  final methods = <String>[];
  final paths = <String>[];
  s.listen((r) async {
    methods.add(r.method);
    paths.add(r.uri.path);
    Object? body;
    var status = 200;
    if (r.headers.value('authorization') != 'Bearer wdq_good') {
      status = 401;
      body = {'message': 'This is not an API token of this installation.', 'code': 'token_invalid'};
    } else {
      body = switch (r.uri.path) {
        '/me' => {'username': 'shift', 'experiment': {'title': '12C+12C 2026'}, 'token': {'read_only': true}},
        '/experiment/get_run_status' => running,
        '/experiment/get_run_number' => 1016,
        '/experiment/get_start_time' => running ? DateTime.now().subtract(const Duration(minutes: 75)).toIso8601String() : null,
        '/experiment/stats' => [
          {'board_id': '0', 'name': 'V1724', 'failed': false, 'board_failures': 0,
           'channels': [{'channel': 0, 'event_rate': 1000.0, 'lost_rate': 2.0}, {'channel': 1, 'event_rate': 500.0, 'lost_rate': 0.0}]},
          {'board_id': '1', 'name': 'V1724', 'failed': true, 'board_failures': 1, 'channels': []},
        ],
        '/experiment/get_board_status' => {'0': {'failed': false, 'failures': 0}, '1': {'failed': true, 'failures': 2}},
        '/current/status' => {'module_type': 'tetramm', 'connected': true, 'latest_measurement': 1.5},
        '/notifications/alarms/summary' => {
          'active': [{'severity': 'critical', 'title': 'Beamline pressure high', 'lines': ['2e-5 mbar'], 'state': 'active'}],
          'counts': {'critical': 1}, 'mute': null,
        },
        '/diagnostics/summary' => {'overall': 'warn', 'problems': [{'title': 'Disk', 'summary': '5% free'}]},
        '/logbook/open' => {'entries': [{'id': 'a', 'subject': 'Gauge 2 noisy', 'type': 'problem', 'trackable': true}]},
        '/logbook/timeline' => {
          'items': [
            {'kind': 'entry', 'at': '2026-12-19T08:00:00Z', 'entry': {'id': 'e1', 'created': '2026-12-19T08:00:00Z',
              'author': 'shift', 'type_label': 'Note', 'color': 'blue', 'subject': 'Target changed', 'text': 'New **target**',
              'run_number': 1015, 'tags': ['target'], 'resolved': null,
              'attachments': [{'name': 'photo.jpg', 'size': 2048, 'image': true}]}},
            {'kind': 'run_stop', 'at': '2026-12-19T07:00:00Z', 'run': {'run_number': 1015, 'stopped_by': 'shift', 'duration_s': 3600, 'flag': 'good'}},
          ],
          'next': r.uri.queryParameters['before'] == null ? 'cursor-2' : null,
        },
        '/logbook/entries/e1' => {'id': 'e1', 'subject': 'Target changed', 'text': 'x',
          'thread': [{'id': 'e1', 'subject': 'Target changed'}, {'id': 'e2', 'subject': 'Re: target'}]},
        _ => null,
      };
      if (body == null && r.uri.path != '/experiment/get_start_time') {
        status = 404;
        body = {'message': 'Not found'};
      }
    }
    r.response.statusCode = status;
    r.response.headers.contentType = ContentType.json;
    r.response.write(jsonEncode(body));
    await r.response.close();
  });
  fakeMethods[s] = methods;
  fakePaths[s] = paths;
  return s;
}

final fakeMethods = Expando<List<String>>();
final fakePaths = Expando<List<String>>();

void main() {
  late HttpServer server;
  WebDaq daq(String token) => WebDaq(() => SSHSocket.connect('127.0.0.1', server.port), token);

  tearDown(() => server.close(force: true));

  test('the whole status, from the parts, with GET only', () async {
    server = await fakeWebDaq();
    final s = await daq('wdq_good').status();
    expect(s.experiment, '12C+12C 2026');
    expect(s.running, isTrue);
    expect(s.run, 1016);
    expect(DateTime.now().difference(s.started!).inMinutes, 75);
    expect(s.totalRate, 1500);
    expect(s.boards.where((b) => b.failed).length, 1);
    expect((s.boardCount, s.boardsFailed), (2, 1));
    expect((s.current, s.currentConnected), (1.5, true));
    expect(s.alarms.single.title, 'Beamline pressure high');
    expect((s.checks, s.problems.single), ('warn', 'Disk'));
    expect(s.openEntries.single.subject, 'Gauge 2 noisy');
    // An older WebDAQ without slow control: only that part is missing.
    expect(s.gaps.keys, ['slow control']);
    expect(fakeMethods[server]!.toSet(), {'GET'});
    // Only pages that only read: /current/accumulated resets the current
    // module when its thread has stopped.
    expect(fakePaths[server]!.toSet(), {
      '/me', '/experiment/get_run_status', '/experiment/get_run_number', '/experiment/get_start_time',
      '/experiment/stats', '/experiment/get_board_status', '/current/status', '/notifications/alarms/summary',
      '/diagnostics/summary', '/slow_control/devices', '/logbook/open',
    });
  });

  test('idle: the next run number and no rates', () async {
    server = await fakeWebDaq(running: false);
    final s = await daq('wdq_good').status();
    expect((s.running, s.run, s.started), (false, 1016, null));
    expect(s.boards, isEmpty);
  });

  test('a wrong token is a bad token, not a gap', () async {
    server = await fakeWebDaq();
    await expectLater(
      daq('wdq_wrong').status(),
      throwsA(isA<WebDaqError>().having((e) => e.badToken, 'badToken', isTrue)),
    );
  });

  test('logbook pages, runs among the entries, one entry with its thread', () async {
    server = await fakeWebDaq();
    final d = daq('wdq_good');
    final p1 = await d.timeline();
    expect(p1.next, 'cursor-2');
    expect(p1.items.first.entry!.subject, 'Target changed');
    expect(p1.items.first.entry!.attachments.single.image, isTrue);
    expect(p1.items.last.run!.number, 1015);
    expect(p1.items.last.run!.start, isFalse);
    expect((await d.timeline(before: p1.next)).next, isNull);
    final e = await d.entry('e1');
    expect(e.thread.map((t) => t.id), ['e2']);
  });

  test('readings with their unit, or their words', () {
    expect(readingText({'value': 998.2, 'unit': 'mbar'}), '998.2 mbar');
    expect(readingText({'value': 2.1e-6, 'unit': 'mbar'}), '2.10e-6 mbar');
    expect(readingText({'value': 295.0, 'unit': 'K'}), '295 K');
    expect(readingText({'value': 0.01, 'unit': 'mbar', 'text': 'above the range'}), 'above the range');
    expect(readingText({'value': 'Closed', 'unit': ''}), 'Closed');
    expect(readingText({'value': 12.25, 'unit': 'Hz'}), '12.25 Hz');
  });

  test('numbers read well', () {
    expect(span(const Duration(minutes: 125)), '2 h 05 min');
    expect(span(const Duration(seconds: 35)), '35 s');
    expect(rate(1500), '1.50 k/s');
    expect(rate(3.25), '3.3 /s');
  });

  test('a refused write was certainly not done; a lost answer may have been', () async {
    server = await fakeWebDaq();
    final refused = await daq('wdq_bad').write(type: 'note', subject: 's', text: 't').then<Object?>((_) => null, onError: (Object e) => e);
    expect((refused as WebDaqError).maybeDone, isFalse);
    // A server that reads the request and closes without an answer.
    final mute = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(mute.close);
    mute.listen((c) => c.listen((_) => c.destroy()));
    final lost = await WebDaq(() => SSHSocket.connect('127.0.0.1', mute.port), 'wdq_good')
        .write(type: 'note', subject: 's', text: 't')
        .then<Object?>((_) => null, onError: (Object e) => e);
    expect((lost as WebDaqError).maybeDone, isTrue);
  });
}
