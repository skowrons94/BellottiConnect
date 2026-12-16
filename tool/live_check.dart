// ignore_for_file: avoid_print
// Live check of lib/ssh.dart and lib/transfer.dart against real hosts.
// dart run tool/live_check.dart <private key file> <known_hosts with aliases> <out dir>
import 'dart:io';

import 'package:bellotti_connect/defaults.dart';
import 'package:bellotti_connect/model.dart';
import 'package:bellotti_connect/ssh.dart';
import 'package:bellotti_connect/transfer.dart';

class KeySecrets implements Secrets {
  KeySecrets(this.pem);
  final String pem;
  @override
  Future<String?> password(String id) async => null;
  @override
  Future<void> setPassword(String id, String? pw) async {}
  @override
  Future<String?> privateKey(String id) async => pem;
  @override
  Future<String?> passphrase(String id) async => null;
}

class NoPrompt implements Prompter {
  @override
  Future<({String password, bool remember})?> askPassword(Host h, {required bool retry, String? prompt}) async {
    print('password asked for ${h.id}');
    return null;
  }

  @override
  Future<bool> trustNewHostKey(Host h, String type, String fp) async {
    print('unknown host key for ${h.id}: $type $fp');
    return false;
  }
}

Future<void> main(List<String> a) async {
  final hosts = {for (final h in bellottiHosts()) h.id: h};
  hosts['bellotti-data']!.username = Platform.environment['BD_USER'] ?? '';
  final known = KnownHosts(File('${a[2]}/known_hosts.own'), builtIn: File(a[1]).readAsStringSync());
  final c = Connections(
    hosts: () => hosts,
    secrets: KeySecrets(File(a[0]).readAsStringSync()),
    knownHosts: known,
    prompter: NoPrompt(),
  );
  print('start');
  await c.client(hosts['bellotti-data']!);
  print('bellotti-data ok');
  final sw = Stopwatch()..start();
  final daq = await c.client(hosts['shades-daq']!);
  print('shades-daq: ${String.fromCharCodes(await daq.run('hostname; uptime'))} (${sw.elapsedMilliseconds} ms)');
  print('connected: ${hosts.keys.where(c.isConnected).toList()}');
  final tunnels = Tunnels(c);
  final t = await tunnels.start(hosts['shades-daq']!, hosts['shades-daq']!.forwards.first);
  final http = HttpClient();
  final r = await (await http.getUrl(Uri.parse('http://127.0.0.1:${t.localPort}/healthz'))).close();
  print(
    'tunnel ${t.localPort} -> healthz ${r.statusCode} ${await r.transform(const SystemEncoding().decoder).join()} note=${t.note}',
  );
  final sftp = await daq.sftp();
  final home = await sftp.absolute('.');
  print('home $home');
  final tr = Transfers();
  final job = tr.download(sftp, '$home/DAQ/EASY/calib', a[2]);
  print('second tap gives the same transfer: ${identical(job, tr.download(sftp, '$home/DAQ/EASY/calib', a[2]))}');
  while (job.state == TransferState.running) {
    await Future.delayed(const Duration(milliseconds: 200));
  }
  print(
    'download ${job.state} files ${job.filesDone}/${job.filesTotal} skipped ${job.filesSkipped} ${humanBytes(job.bytesDone)} ${job.error ?? ''}',
  );
  final job2 = tr.download(sftp, '$home/DAQ/EASY/calib', a[2]);
  while (job2.state == TransferState.running) {
    await Future.delayed(const Duration(milliseconds: 200));
  }
  print('again: skipped ${job2.filesSkipped}/${job2.filesTotal}');
  final up = tr.upload(sftp, ['${a[2]}/calib'], '/tmp/bellotti-connect-check');
  while (up.state == TransferState.running) {
    await Future.delayed(const Duration(milliseconds: 200));
  }
  print('upload ${up.state} ${up.filesDone}/${up.filesTotal} ${up.error ?? ''}');
  final up2 = tr.upload(sftp, ['${a[2]}/calib'], '/tmp/bellotti-connect-check');
  while (up2.state == TransferState.running) {
    await Future.delayed(const Duration(milliseconds: 200));
  }
  print('upload over the old copy ${up2.state} ${up2.filesDone}/${up2.filesTotal} ${up2.error ?? ''}');
  print(
    'left-over temporary files here: ${Directory(a[2]).listSync(recursive: true).where((e) => e.path.endsWith('.part')).length}',
  );
  print(
    String.fromCharCodes(
      await daq.run('ls -laR /tmp/bellotti-connect-check | head -12; rm -rf /tmp/bellotti-connect-check'),
    ),
  );
  await tunnels.stopAll();
  c.disconnect('bellotti-data');
  print('after disconnect: ${hosts.keys.where(c.isConnected).toList()}');
  exit(0);
}
