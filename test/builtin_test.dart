import 'dart:convert';
import 'dart:io';

import 'package:bellotti_connect/defaults.dart';
import 'package:bellotti_connect/model.dart';
import 'package:bellotti_connect/ssh.dart';
import 'package:dartssh2/dartssh2.dart';
import 'package:flutter_test/flutter_test.dart';

Host h(String id, {String user = '', bool builtIn = true, String? jump, String host = 'x'}) =>
    Host(id: id, name: id, hostname: host, username: user, builtIn: builtIn, jump: jump);

void main() {
  test('a new version adds, changes and removes built-in hosts and keeps the ones added here', () {
    final local = [h('a'), h('b'), h('mine', builtIn: false)];
    final changed = syncBuiltIn(local, [h('a', host: 'new-address'), h('c')]);
    expect(changed, isTrue);
    expect(local.map((x) => x.id), ['a', 'c', 'mine']);
    expect(local.first.hostname, 'new-address');
  });

  test('a personal user name typed here stays; a built-in one (shades, luna) wins', () {
    final local = [h('gate', user: 'alice'), h('daq', user: 'old')];
    syncBuiltIn(local, [h('gate'), h('daq', user: 'luna')]);
    expect(local[0].username, 'alice');
    expect(local[1].username, 'luna');
  });

  test('a built-in user name changed on the login screen stays over the shipped one', () {
    final local = [h('daq', user: 'skowronski')..ownUser = true];
    expect(syncBuiltIn(local, [h('daq', user: 'luna')]), isFalse);
    expect(local[0].username, 'skowronski');
    expect(local[0].ownUser, isTrue);
    final back = [Host.fromJson(local[0].toJson())];
    syncBuiltIn(back, [h('daq', user: 'luna')]);
    expect(back[0].username, 'skowronski');
  });

  test('edits of a built-in host are reset to the shipped definition', () {
    final local = [h('gate', host: 'edited')];
    syncBuiltIn(local, [h('gate', host: 'shipped')]);
    expect(local.single.hostname, 'shipped');
  });

  test('a host reached through a built-in host that is gone stays, and says its jump is missing', () {
    final local = [h('gate'), h('daq', jump: 'gate', builtIn: false)];
    syncBuiltIn(local, []);
    expect(local.single.id, 'daq');
    expect(() => route(local.single, {'daq': local.single}), throwsStateError);
  });

  test('the same version changes nothing; a first start gets every Bellotti host', () {
    final local = bellottiHosts();
    expect(syncBuiltIn(local, bellottiHosts()), isFalse);
    final empty = <Host>[];
    expect(syncBuiltIn(empty, bellottiHosts()), isTrue);
    expect(empty.length, bellottiHosts().length);
  });

  test('every built-in host that skips the first-connection question has its key shipped', () {
    final keys = File('assets/known_hosts').readAsStringSync();
    final known = KnownHosts(File('${Directory.systemTemp.createTempSync('bc').path}/kh'), builtIn: keys);
    for (final id in ['bellotti-data', 'shades-control', 'shades-daq', 'daq-12c12c', 'daq-12c12c-2', 'luna-login', 'lunaserver', 'luna400-daq', 'luna400-win']) {
      expect(known.isBuiltIn(id), isTrue, reason: id);
    }
    expect(known.isBuiltIn('lngs-linux'), isFalse);
  });

  test('a built-in host key can be set aside (reinstalled computer); its new one is then asked', () async {
    final keys = File('assets/known_hosts').readAsStringSync();
    final line = keys.split('\n').firstWhere((l) => l.startsWith('lunaserver '));
    final blob = base64Decode(line.split(' ')[2]);
    final known = KnownHosts(File('${Directory.systemTemp.createTempSync('bc').path}/kh'), builtIn: keys);
    expect((await known.load()).verify('lunaserver', blob), SSHKnownHostStatus.known);
    await known.forget('lunaserver');
    expect((await known.load()).verify('lunaserver', blob), SSHKnownHostStatus.unknown);
    expect((await known.load()).verify('bellotti-data', base64Decode(keys.split('\n').first.split(' ')[2])), SSHKnownHostStatus.known);
    await known.add('lunaserver', blob);
    expect((await known.load()).verify('lunaserver', blob), SSHKnownHostStatus.known);
  });
}
