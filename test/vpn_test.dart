import 'dart:io';

import 'package:bellotti_connect/vpn.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('which computers need the LNGS VPN', () {
    expect(needsLngsVpn('172.18.9.84'), isTrue);
    expect(needsLngsVpn('172.17.5.149'), isTrue);
    expect(needsLngsVpn('luna-login.lngs.infn.it'), isTrue);
    expect(needsLngsVpn('192.168.100.14'), isFalse); // behind a jump host
    expect(needsLngsVpn('172.32.0.1'), isFalse);
  });

  test('the shipped profile has no key: only the servers and their CA', () {
    final t = File('assets/vpn/lngs.ovpn').readAsStringSync();
    expect(t, contains('auth-user-pass'));
    expect(t, contains('<ca>'));
    for (final s in ['<key>', '<cert>', '<tls-auth>', '<tls-crypt>', 'pkcs12', 'script-security', '\nup ']) {
      expect(t.contains(s), isFalse, reason: s);
    }
  });

  test('Linux: imported once, the password only through a file removed at once', () async {
    final dir = Directory.systemTemp.createTempSync('bcvpn');
    final calls = <List<String>>[];
    var imported = false;
    String? pwFile, pwText;
    final v = Vpn(
      profile: 'client\n',
      dir: dir.path,
      os: 'linux',
      run: (exe, args) async {
        calls.add([exe, ...args]);
        if (args.contains('show')) return (code: 0, out: imported ? '$vpnName\nWired\n' : 'Wired\n');
        if (args.contains('import')) imported = true;
        if (args.contains('passwd-file')) {
          pwFile = args.last;
          pwText = File(pwFile!).readAsStringSync();
        }
        return (code: 0, out: '');
      },
    );
    expect((await v.connect(user: 'jdoe', password: 's3cret')).ok, isTrue);
    expect(calls.where((c) => c.contains('import')).length, 1);
    expect(pwText, 'vpn.secrets.password:s3cret\n');
    expect(File(pwFile!).existsSync(), isFalse);
    expect(calls.any((c) => c.contains('s3cret')), isFalse); // never on a command line
    calls.clear();
    await v.connect(user: 'jdoe', password: 's3cret');
    expect(calls.where((c) => c.contains('import')), isEmpty);
    await v.disconnect();
    expect(calls.last, ['nmcli', 'connection', 'down', 'id', vpnName]);
    dir.deleteSync(recursive: true);
  });

  test('Windows: OpenVPN GUI is started without waiting for it', () async {
    final started = <List<String>>[];
    final dir = Directory.systemTemp.createTempSync('bcvpnw');
    final gui = File('${dir.path}/OpenVPN/bin/openvpn-gui.exe')..createSync(recursive: true);
    final v = Vpn(
      profile: 'client\n',
      dir: dir.path,
      os: 'windows',
      env: {'ProgramFiles': dir.path, 'USERPROFILE': dir.path},
      run: (exe, args) async => (code: 0, out: 'INFO: No tasks are running'),
      start: (exe, args) async => started.add([exe, ...args]),
    );
    expect((await v.connect()).ok, isTrue);
    expect(started.single.skip(1), ['--connect', 'bellotti-lngs.ovpn']);
    expect(gui.existsSync(), isTrue);
    dir.deleteSync(recursive: true);
  });
}
