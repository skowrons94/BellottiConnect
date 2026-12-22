/// The Bellotti (IBF) computers, built into the app. To add or change one,
/// edit this list (and assets/known_hosts) and release a new version: every
/// installation follows it on its next start.
library;

import 'model.dart';

List<Host> bellottiHosts() => [for (final h in _hosts()) h..builtIn = true];

/// Brings [local] (changed in place) in line with the built-in hosts of this
/// version: they replace the saved ones (a user name typed here stays when
/// the built-in host has none or the user changed it), built-in hosts no longer shipped go, and the
/// computers added on this device stay, after the built-in ones. One reached
/// through a host that went keeps its jump: connecting says so, instead of
/// trying its private address directly.
/// Returns true when something changed.
bool syncBuiltIn(List<Host> local, List<Host> shipped) {
  final before = jsonList(local);
  final old = {for (final h in local) h.id: h};
  final ids = {for (final h in shipped) h.id};
  for (final h in shipped) {
    final o = old[h.id];
    final typed = o?.username ?? '';
    if (h.username.isEmpty) {
      h.username = typed;
    } else if (o != null && o.ownUser && typed.isNotEmpty) {
      h
        ..username = typed
        ..ownUser = true;
    }
  }
  final own = local.where((h) => !h.builtIn && !ids.contains(h.id)).toList();
  local
    ..clear()
    ..addAll(shipped)
    ..addAll(own);
  return jsonList(local) != before;
}

String jsonList(List<Host> hosts) => [for (final h in hosts) h.toJson()].toString();

/// Remote desktops, through a tunnel to the computer: [local] is the port
/// on this device (fixed, so the desktop program can remember it).
Forward rdp(int local) => Forward(
  label: 'Remote Desktop',
  remotePort: 3389,
  localPort: local,
  url: 'rdp://full%20address=s:127.0.0.1:{port}',
);
Forward nx(int local) => Forward(label: 'NoMachine', remotePort: 4000, localPort: local, url: 'nx://127.0.0.1:{port}');
Forward vnc(int local) => Forward(label: 'VNC', remotePort: 5900, localPort: local, url: 'vnc://127.0.0.1:{port}');

List<Host> _hosts() => [
  Host(
    id: 'bellotti-data',
    name: 'Bellotti data',
    hostname: '172.18.3.59',
    group: 'Bellotti',
    notes: 'Entry point. Needs the INFN VPN or the IBF network.',
    forwards: [nx(14000), vnc(15900)],
  ),
  Host(
    id: 'collector',
    name: 'Collector',
    hostname: '192.168.11.5',
    jump: 'bellotti-data',
    group: 'Bellotti',
    forwards: [
      Forward(label: 'Grafana', remotePort: 3000, localPort: 3000, url: 'http://127.0.0.1:{port}/'),
      Forward(label: 'Graphite', remotePort: 8000, localPort: 8000, url: 'http://127.0.0.1:{port}/'),
    ],
  ),
  Host(
    id: 'shades-control',
    name: 'SHADES control',
    hostname: '192.168.11.200',
    username: 'shades',
    jump: 'bellotti-data',
    group: 'SHADES',
    forwards: [nx(14001)],
  ),
  Host(
    id: 'shades-daq',
    name: 'SHADES DAQ',
    hostname: '192.168.200.3',
    username: 'shades',
    jump: 'shades-control',
    group: 'SHADES',
    startPath: 'DAQ/EASY/data',
    forwards: [Forward(label: 'WebDAQ', remotePort: 3001, localPort: 3001, url: 'http://127.0.0.1:{port}/')],
  ),
  Host(
    id: 'daq-12c12c-2',
    name: '12C+12C DAQ',
    hostname: '192.168.100.14',
    username: 'luna',
    jump: 'bellotti-data',
    group: '12C+12C',
    startPath: '/data/12C12C/data',
    forwards: [
      Forward(label: 'WebDAQ', remotePort: 5001, localPort: 5001, url: 'http://127.0.0.1:{port}/'),
      Forward(label: 'Graphite', remotePort: 8080, localPort: 8080, url: 'http://127.0.0.1:{port}/'),
      Forward(label: 'LunaDAQ', remotePort: 5001, localPort: 3001, url: 'http://127.0.0.1:{port}/'),
    ],
  ),
  Host(
    id: 'daq-12c12c',
    name: '12C+12C DAQ (old NUC)',
    hostname: '192.168.100.13',
    username: 'luna',
    jump: 'bellotti-data',
    group: '12C+12C',
    forwards: [
      Forward(label: 'WebDAQ', remotePort: 3000, localPort: 3000, url: 'http://127.0.0.1:{port}/'),
      nx(14002),
    ],
  ),
  Host(
    id: 'win-12c12c',
    name: '12C+12C Windows',
    hostname: '192.168.100.2',
    jump: 'bellotti-data',
    group: '12C+12C',
    notes: 'The LabVIEW PC. Its desktop only.',
    shell: false,
    forwards: [rdp(13389), nx(14003), vnc(15901)],
  ),
  Host(
    id: 'luna-login',
    name: 'LUNA login',
    hostname: 'luna-login.lngs.infn.it',
    jump: 'bellotti-data',
    group: 'LNGS',
    notes: 'Your LNGS account. The LUNA drives (/disks/luna) are here.',
    folders: [
      Folder(label: 'luna03', path: '/disks/luna/luna03'),
      Folder(label: 'luna04', path: '/disks/luna'),
    ],
  ),
  Host(
    id: 'lunaserver',
    name: 'LUNA server',
    hostname: '172.18.9.54',
    username: 'luna',
    group: 'LUNA 400kV',
    folders: [
      Folder(label: 'luna03', path: '/mnt/nfs/luna03'),
      Folder(label: 'luna04', path: '/mnt/nfs/luna04'),
      Folder(label: 'luna-napoli', path: '/mnt/luna-napoli'),
    ],
  ),
  Host(
    id: 'luna400-daq',
    name: '400kV DAQ (NUCLEAR)',
    hostname: '172.18.9.84',
    username: 'luna',
    group: 'LUNA 400kV',
    startPath: '/home/luna/NUCLEAR/DAQ/data',
    forwards: [Forward(label: 'WebDAQ', remotePort: 3000, localPort: 3010, url: 'http://127.0.0.1:{port}/')],
  ),
  Host(
    id: 'luna400-win',
    name: '400kV DAQ (Windows)',
    hostname: '172.17.5.149',
    username: 'NUC',
    group: 'LUNA 400kV',
    startPath: '/D:/WebDAQ/experiments',
    forwards: [Forward(label: 'WebDAQ', remotePort: 5001, localPort: 5011, url: 'http://127.0.0.1:{port}/')],
  ),
  Host(id: 'lngs-linux', name: 'LNGS Linux', hostname: 'linux.lngs.infn.it', jump: 'collector', group: 'LNGS'),
];
