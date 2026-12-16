/// The hosts a new installation starts with: the Bellotti (IBF) network.
/// They count as coming from the shared list, which replaces them once set.
library;

import 'model.dart';

List<Host> bellottiHosts() => [for (final h in _hosts()) h..shared = true];

List<Host> _hosts() => [
  Host(
    id: 'bellotti-data',
    name: 'Bellotti data',
    hostname: '172.18.3.59',
    group: 'Bellotti',
    notes: 'Entry point. Needs the INFN VPN or the IBF network.',
  ),
  Host(
    id: 'collector',
    name: 'Collector',
    hostname: '192.168.11.5',
    jump: 'bellotti-data',
    group: 'Bellotti',
    forwards: [
      Forward(label: 'Grafana', remotePort: 3000, localPort: 3000, url: 'http://localhost:{port}/'),
      Forward(label: 'Graphite', remotePort: 8000, localPort: 8000, url: 'http://localhost:{port}/'),
    ],
  ),
  Host(
    id: 'shades-control',
    name: 'SHADES control',
    hostname: '192.168.11.200',
    username: 'shades',
    sharedAccount: true,
    jump: 'bellotti-data',
    group: 'SHADES',
  ),
  Host(
    id: 'shades-daq',
    name: 'SHADES DAQ',
    hostname: '192.168.200.3',
    username: 'shades',
    sharedAccount: true,
    jump: 'shades-control',
    group: 'SHADES',
    startPath: 'DAQ/EASY/data',
    forwards: [Forward(label: 'WebDAQ', remotePort: 3001, localPort: 3001, url: 'http://localhost:{port}/')],
  ),
  Host(
    id: 'daq-12c12c',
    name: '12C+12C DAQ',
    hostname: '192.168.100.13',
    username: 'luna',
    sharedAccount: true,
    jump: 'bellotti-data',
    group: '12C+12C',
    forwards: [Forward(label: 'WebDAQ', remotePort: 3000, localPort: 3000, url: 'http://localhost:{port}/')],
  ),
  Host(id: 'lngs-linux', name: 'LNGS Linux', hostname: 'linux.lngs.infn.it', jump: 'collector', group: 'LNGS'),
];
