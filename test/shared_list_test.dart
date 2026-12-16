import 'dart:convert';
import 'dart:io';

import 'package:bellotti_connect/defaults.dart';
import 'package:bellotti_connect/model.dart';
import 'package:bellotti_connect/shared_list.dart';
import 'package:bellotti_connect/ssh.dart';
import 'package:flutter_test/flutter_test.dart';

Host h(String id, {String user = '', bool shared = true, bool account = false, String? jump, String host = 'x'}) =>
    Host(id: id, name: id, hostname: host, username: user, shared: shared, sharedAccount: account, jump: jump);

void main() {
  test('the list adds, changes and removes its own hosts, and keeps the ones added here', () {
    final local = [h('a'), h('b'), h('mine', shared: false)];
    final r = mergeShared(local, [h('a', host: 'new-address'), h('c')]);
    expect(local.map((x) => x.id), ['a', 'mine', 'c']);
    expect(local.first.hostname, 'new-address');
    expect((r.added, r.changed, r.removed), (1, 1, 1));
    expect(local.where((x) => x.id != 'mine').every((x) => x.shared), isTrue);
  });

  test('a personal user name typed here stays; a shared account follows the list', () {
    final local = [h('gate', user: 'alice'), h('daq', user: 'old', account: true)];
    mergeShared(local, [h('gate'), h('daq', user: 'luna', account: true)]);
    expect(local[0].username, 'alice');
    expect(local[1].username, 'luna');
  });

  test('a host reached through one the list dropped is reached directly, not lost', () {
    final local = [h('gate'), h('daq', jump: 'gate', shared: false)];
    mergeShared(local, []);
    expect(local.single.id, 'daq');
    expect(local.single.jump, isNull);
  });

  test('an unchanged list changes nothing', () {
    final local = bellottiHosts();
    final r = mergeShared(local, bellottiHosts());
    expect(r.nothing, isTrue);
  });

  test('a published list carries host keys and only shared-account user names', () async {
    final dir = Directory.systemTemp.createTempSync('bc');
    final known = KnownHosts(File('${dir.path}/kh'), builtIn: 'gate ssh-ed25519 AAAAKEY');
    final text = await buildList([h('gate', user: 'alice'), h('daq', user: 'luna', account: true)], known);
    final hosts = parseList(text);
    expect(hosts[0].username, '');
    expect(hosts[0].hostKeys, ['ssh-ed25519 AAAAKEY']);
    expect(hosts[1].username, 'luna');
    expect((jsonDecode(text) as Map)['hosts'][0].containsKey('shared'), isFalse);
  });

  test('keys in the list are trusted for their host only', () async {
    final dir = Directory.systemTemp.createTempSync('bc');
    final hosts = [
      h('new-pc')..hostKeys = ['ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl'],
    ];
    final known = KnownHosts(
      File('${dir.path}/kh'),
      fromList: () => [
        for (final x in hosts)
          for (final k in x.hostKeys) '${x.id} $k',
      ].join('\n'),
    );
    expect(await known.keysOf('new-pc'), hasLength(1));
    expect(await known.keysOf('other'), isEmpty);
  });

  test('a broken file is refused', () {
    expect(() => parseList('{"nope": 1}'), throwsFormatException);
    expect(() => parseList('not json'), throwsFormatException);
  });
}
