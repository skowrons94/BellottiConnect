import 'package:bellotti_connect/defaults.dart';
import 'package:bellotti_connect/model.dart';
import 'package:bellotti_connect/transfer.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('the current DAQ has one LunaDAQ entry and remains a recognized DAQ', () {
    final host = bellottiHosts().singleWhere((h) => h.id == 'daq-12c12c-2');
    final daqs = host.forwards.where((f) => f.isWebDaq).toList();
    expect(daqs, hasLength(1));
    expect(daqs.single.label, 'LunaDAQ');
    expect(daqs.single.remotePort, 5001);
    expect(Forward(label: 'WebDAQ', remotePort: 3001).isWebDaq, isTrue);
    expect(Forward(label: 'LUNADAQ', remotePort: 5001).isWebDaq, isTrue);
    expect(Forward(label: 'Graphite', remotePort: 8080).isWebDaq, isFalse);
  });

  Map<String, Host> byId(List<Host> hs) => {for (final h in hs) h.id: h};

  test('the route to shades-daq goes through its two jump hosts', () {
    final hosts = byId(bellottiHosts());
    expect(route(hosts['shades-daq']!, hosts).map((h) => h.id), ['bellotti-data', 'shades-control', 'shades-daq']);
    expect(route(hosts['bellotti-data']!, hosts).map((h) => h.id), ['bellotti-data']);
  });

  test('a jump loop or a missing jump host is an error, not a hang', () {
    final a = Host(id: 'a', name: 'A', hostname: 'a', jump: 'b');
    final b = Host(id: 'b', name: 'B', hostname: 'b', jump: 'a');
    expect(() => route(a, byId([a, b])), throwsStateError);
    final c = Host(id: 'c', name: 'C', hostname: 'c', jump: 'gone');
    expect(() => route(c, byId([c])), throwsStateError);
  });

  test('hosts survive a JSON round trip', () {
    for (final h in bellottiHosts()) {
      expect(Host.fromJson(h.toJson()).toJson(), h.toJson());
    }
    expect(Host.fromJson({'id': 'x', 'jump': ''}).jump, isNull);
  });

  test('the default hosts are consistent', () {
    final hosts = byId(bellottiHosts());
    expect(hosts.length, bellottiHosts().length, reason: 'ids are unique');
    for (final h in hosts.values) {
      expect(slug(h.id), h.id);
      route(h, hosts);
    }
  });

  test('forward URLs take the local port', () {
    final f = Forward(label: 'WebDAQ', remotePort: 3001, url: 'http://localhost:{port}/');
    expect(f.urlFor(4123), 'http://localhost:4123/');
  });

  test('sizes read well', () {
    expect(humanBytes(512), '512 B');
    expect(humanBytes(5100), '5.1 kB');
    expect(humanBytes(116985240), '117 MB');
  });

  test('slugs are host-key aliases', () {
    expect(slug('12C+12C DAQ'), '12c-12c-daq');
    expect(slug('  '), 'host');
  });

  test('remote names that Windows forbids become valid there, others stay', () {
    expect(localName('run_12:00.dat', windows: true), 'run_12_00.dat');
    expect(localName(r'a\..\b', windows: true), 'a_.._b');
    expect(localName('end. ', windows: true), 'end_');
    expect(localName('..', windows: true), '_');
    expect(localName('nul.txt', windows: true), '_nul.txt');
    expect(localName('console.log', windows: true), 'console.log');
    expect(localName('run_12:00.dat', windows: false), 'run_12:00.dat');
  });
}
