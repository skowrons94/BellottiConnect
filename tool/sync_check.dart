// Syncs run folders between two built-in hosts with the app's own code
// (connections through the jump hosts, compare, copy, compare again).
//   dart run tool/sync_check.dart <key file> <src host> <src dir> <dst host> <dst dir> [user=NAME ...]
// The password of a host without a key is read from stdin (one line).
import 'dart:io';

import 'package:bellotti_connect/defaults.dart';
import 'package:bellotti_connect/model.dart';
import 'package:bellotti_connect/ssh.dart';
import 'package:bellotti_connect/sync.dart';

class _Secrets implements Secrets {
  _Secrets(this.key, this.pw);
  final String key;
  final String? pw;
  @override
  Future<String?> password(String id) async => pw;
  @override
  Future<void> setPassword(String id, String? v) async {}
  @override
  Future<String?> privateKey(String id) async => id == 'bellotti-data' ? key : null;
  @override
  Future<String?> passphrase(String id) async => null;
}

class _Never implements Prompter {
  @override
  Future<({String password, bool remember})?> askPassword(Host host, {required bool retry, String? prompt}) async => null;
  @override
  Future<bool> trustNewHostKey(Host host, String type, String fingerprint) async => false;
}

Future<void> main(List<String> a) async {
  final users = {for (final u in a.skip(5)) u.split('=')[0]: u.split('=')[1]};
  final hosts = {for (final h in bellottiHosts()) h.id: h};
  for (final e in users.entries) {
    hosts[e.key]?.username = e.value;
  }
  final pw = stdin.hasTerminal ? null : stdin.readLineSync();
  final c = Connections(
    hosts: () => hosts,
    secrets: _Secrets(File(a[0]).readAsStringSync(), pw),
    knownHosts: KnownHosts(File('${Directory.systemTemp.createTempSync('kh').path}/kh'), builtIn: File('assets/known_hosts').readAsStringSync()),
    prompter: _Never(),
  );
  final src = SftpSide(await c.sftp(hosts[a[1]]!));
  final dst = SftpSide(await c.sftp(hosts[a[3]]!));
  Future<List<RunInfo>> compare() async => [for (final r in await runFolders(src, a[2])) await compareRun(src, a[2], dst, a[4], r)];

  var runs = await compare();
  for (final r in runs) {
    stdout.writeln('before: ${r.name} ${r.state.name} ${r.files.length} files ${r.bytes} B, to send ${r.toSend.length}');
  }
  final pr = SyncProgress();
  final t0 = DateTime.now();
  await sendRuns(src, a[2], dst, a[4], runs.where((r) => r.state != RunSync.same).toList(), pr);
  final secs = DateTime.now().difference(t0).inMilliseconds / 1000;
  stdout.writeln('sent ${pr.runsDone} runs, ${pr.filesDone} files, ${pr.bytesDone} B in ${secs.toStringAsFixed(1)} s');
  runs = await compare();
  for (final r in runs) {
    stdout.writeln('after: ${r.name} ${r.state.name}');
  }
  c.disconnectAll();
}
