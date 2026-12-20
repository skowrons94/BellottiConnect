/// The LNGS VPN (OpenVPN), which the computers at LNGS need. The profile
/// ships with the app (assets/vpn/lngs.ovpn: the servers and their CA, no
/// key); each person logs in with their own LNGS account.
///
/// The app does not carry an OpenVPN engine; it drives the one each system
/// has: NetworkManager (Linux), OpenVPN GUI (Windows), Tunnelblick (macOS).
/// On a phone the profile is handed to an OpenVPN app once, and connected
/// there.
library;

import 'dart:io';

import 'package:path/path.dart' as p;

/// What runs a program: (exit code, output). Replaced in tests.
typedef Run = Future<({int code, String out})> Function(String exe, List<String> args);

Future<({int code, String out})> _run(String exe, List<String> args) async {
  try {
    final r = await Process.run(exe, args);
    return (code: r.exitCode, out: '${r.stdout}${r.stderr}');
  } on ProcessException catch (e) {
    return (code: 127, out: e.message);
  }
}

Future<void> _detached(String exe, List<String> args) async {
  try {
    await Process.start(exe, args, mode: ProcessStartMode.detached);
  } on ProcessException {
    // Reported by the reachability wait that follows.
  }
}

/// The name of the profile everywhere (a connection, a config file).
const vpnName = 'LNGS (Bellotti Connect)';
const _file = 'bellotti-lngs';

/// What a computer at LNGS needs: private addresses of the LNGS network.
bool needsLngsVpn(String hostname) {
  final m = RegExp(r'^172\.(\d+)\.').firstMatch(hostname);
  if (m != null) {
    final b = int.parse(m.group(1)!);
    return b >= 16 && b <= 31;
  }
  return hostname.endsWith('.lngs.infn.it');
}

/// Whether [host]:[port] answers now (the LNGS network is reachable).
Future<bool> reachable(String host, {int port = 22, Duration timeout = const Duration(seconds: 3)}) async {
  try {
    final s = await Socket.connect(host, port, timeout: timeout);
    s.destroy();
    return true;
  } catch (_) {
    return false;
  }
}

class VpnResult {
  VpnResult(this.ok, this.message);
  final bool ok;

  /// What to tell the person ('' when nothing).
  final String message;
}

class Vpn {
  Vpn({required this.profile, required this.dir, Run? run, Future<void> Function(String, List<String>)? start, String? os, this.env = const {}})
    : _runner = run ?? _run,
      _start = start ?? _detached,
      _os = os ?? Platform.operatingSystem;

  /// Starts a program that stays (OpenVPN GUI in the tray) without waiting for it.
  final Future<void> Function(String exe, List<String> args) _start;

  /// The profile's text.
  final String profile;

  /// A folder of this app's own (the profile is written there).
  final String dir;
  final Run _runner;
  final String _os;
  final Map<String, String> env;

  Future<String> _profileFile() async {
    final f = File(p.join(dir, '$_file.ovpn'));
    if (!await f.exists() || await f.readAsString() != profile) {
      await f.parent.create(recursive: true);
      await f.writeAsString(profile);
    }
    return f.path;
  }

  /// Starts the VPN. [user]/[password]: the LNGS account (Linux only; the
  /// other systems ask for it in their own window and may keep it).
  Future<VpnResult> connect({String? user, String? password}) => switch (_os) {
    'linux' => _linuxUp(user, password),
    'windows' => _windows('connect'),
    'macos' => _mac(true),
    _ => Future.value(VpnResult(false, 'phone')),
  };

  Future<VpnResult> disconnect() => switch (_os) {
    'linux' => _nm(['connection', 'down', 'id', vpnName]),
    'windows' => _windows('disconnect'),
    'macos' => _mac(false),
    _ => Future.value(VpnResult(false, 'phone')),
  };

  Future<VpnResult> _nm(List<String> args) async {
    final r = await _runner('nmcli', args);
    return VpnResult(r.code == 0, r.code == 0 ? '' : r.out.trim());
  }

  Future<VpnResult> _linuxUp(String? user, String? password) async {
    final list = await _runner('nmcli', ['-t', '-f', 'NAME', 'connection', 'show']);
    if (list.code == 127) return VpnResult(false, 'NetworkManager (nmcli) is not installed.');
    if (!list.out.split('\n').map((l) => l.trim()).contains(vpnName)) {
      final file = await _profileFile();
      final imp = await _runner('nmcli', ['connection', 'import', 'type', 'openvpn', 'file', file]);
      if (imp.code != 0) {
        return VpnResult(false, 'Could not add the profile: ${imp.out.trim()} (is NetworkManager-openvpn installed?)');
      }
      // The import names it after the file: give it its own name.
      await _runner('nmcli', ['connection', 'modify', 'id', _file, 'connection.id', vpnName]);
    }
    if (user != null && user.isNotEmpty) {
      await _runner('nmcli', ['connection', 'modify', 'id', vpnName, 'vpn.user-name', user, '+vpn.data', 'password-flags=2']);
    }
    if (password == null || password.isEmpty) return _nm(['connection', 'up', 'id', vpnName]);
    // The password goes through a file only this user can read, removed at once.
    final tmp = File(p.join(dir, '.vpn-${DateTime.now().microsecondsSinceEpoch}'));
    try {
      await tmp.create(recursive: true);
      if (!Platform.isWindows) await _runner('chmod', ['600', tmp.path]);
      await tmp.writeAsString('vpn.secrets.password:$password\n');
      return await _nm(['connection', 'up', 'id', vpnName, 'passwd-file', tmp.path]);
    } finally {
      try {
        await tmp.delete();
      } catch (_) {}
    }
  }

  String get _gui {
    for (final base in [env['ProgramFiles'], env['ProgramW6432'], r'C:\Program Files']) {
      if (base == null) continue;
      final f = p.join(base, 'OpenVPN', 'bin', 'openvpn-gui.exe');
      if (File(f).existsSync()) return f;
    }
    return '';
  }

  Future<VpnResult> _windows(String what) async {
    final gui = _gui;
    if (gui.isEmpty) return VpnResult(false, 'install');
    // OpenVPN GUI reads profiles from the user's OpenVPN\config folder.
    final home = env['USERPROFILE'] ?? '';
    final target = File(p.join(home, 'OpenVPN', 'config', _file, '$_file.ovpn'));
    if (!await target.exists() || await target.readAsString() != profile) {
      await target.parent.create(recursive: true);
      await target.writeAsString(profile);
    }
    // The GUI stays in the tray: never waited for. Running: it takes a
    // command; not running: it starts on this profile.
    final running = await _runner('tasklist', ['/FI', 'IMAGENAME eq openvpn-gui.exe', '/NH']);
    if (running.out.toLowerCase().contains('openvpn-gui.exe')) {
      await _start(gui, ['--command', what, '$_file.ovpn']);
    } else if (what == 'connect') {
      await _start(gui, ['--connect', '$_file.ovpn']);
    }
    return VpnResult(true, what == 'connect' ? 'OpenVPN asks for your LNGS user name and password.' : '');
  }

  Future<VpnResult> _mac(bool up) async {
    if (!Directory('/Applications/Tunnelblick.app').existsSync()) return VpnResult(false, 'install');
    final have = await _runner('osascript', ['-e', 'tell application "Tunnelblick" to get name of configurations']);
    if (up && !have.out.contains(_file)) {
      // Tunnelblick installs it (it asks once).
      await _runner('open', ['-a', 'Tunnelblick', await _profileFile()]);
      return VpnResult(true, 'Tunnelblick adds the profile; connect again after.');
    }
    final r = await _runner('osascript', ['-e', 'tell application "Tunnelblick" to ${up ? 'connect' : 'disconnect'} "$_file"']);
    return VpnResult(r.code == 0, r.code == 0 ? '' : r.out.trim());
  }

  /// The profile as a file, to hand to an OpenVPN app (phones).
  Future<String> profileFile() => _profileFile();
}

/// Where to get the program a system needs.
String installUrl(String os) => switch (os) {
  'windows' => 'https://openvpn.net/community-downloads/',
  'macos' => 'https://tunnelblick.net/downloads.html',
  _ => 'https://openvpn.net/client/',
};
