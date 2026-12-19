// Reads a WebDAQ with the app's own client and prints what the status and
// logbook pages would show. For a local or tunnelled server:
//   WEBDAQ_TOKEN=wdq_... dart run tool/webdaq_check.dart 127.0.0.1 5001
import 'dart:io';

import 'package:bellotti_connect/webdaq.dart';
import 'package:dartssh2/dartssh2.dart';

Future<void> main(List<String> args) async {
  final host = args.isNotEmpty ? args[0] : '127.0.0.1';
  final port = args.length > 1 ? int.parse(args[1]) : 5001;
  final token = Platform.environment['WEBDAQ_TOKEN'] ?? '';
  final d = WebDaq(() => SSHSocket.connect(host, port), token);
  final s = await d.status();
  stdout.writeln('experiment: ${s.experiment}');
  stdout.writeln('run: ${s.running ? 'running' : 'idle'} ${s.run} started ${s.started}');
  stdout.writeln('boards: ${s.boardCount} (${s.boardsFailed} failed); rates ${s.boards.map((b) => '${b.name} ${rate(b.rate)}').join(', ')}');
  stdout.writeln('current: ${s.currentModule} connected=${s.currentConnected} ${s.current} µA, charge ${s.charge} µC');
  stdout.writeln('alarms: ${s.alarms.map((a) => '${a.severity} ${a.title}').join('; ')} muted=${s.muted}');
  stdout.writeln('checks: ${s.checks} ${s.problems}');
  stdout.writeln('devices: ${s.devices.map((x) => '${x.label}=${x.state} ${x.readings}').join('; ')}');
  stdout.writeln('open: ${s.openEntries.map((e) => e.subject).join('; ')}');
  stdout.writeln('gaps: ${s.gaps}');
  final page = await d.timeline(limit: 5);
  for (final it in page.items) {
    stdout.writeln(it.entry != null
        ? 'entry ${it.at} ${it.entry!.type} "${it.entry!.subject}" by ${it.entry!.author}'
        : 'run ${it.run!.number} ${it.run!.start ? 'start' : 'stop'} ${it.at}');
  }
  stdout.writeln('next: ${page.next}');
  final first = page.items.where((i) => i.entry != null).firstOrNull?.entry;
  if (first != null) {
    final e = await d.entry(first.id);
    stdout.writeln('entry text: ${e.text.replaceAll('\n', ' | ')}');
  }
}
