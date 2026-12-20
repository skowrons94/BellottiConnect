import 'dart:io';
import 'dart:typed_data';

import 'package:bellotti_connect/sync.dart';
import 'package:bellotti_connect/syncs.dart';
import 'package:bellotti_connect/webdaq.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

RunInfo unit(String name, RunSync state, {int mtime = 1}) {
  final f = (rel: '$name/a', size: 1, mtime: mtime);
  return switch (state) {
    RunSync.missing => RunInfo(name, [f], [f]),
    RunSync.same => RunInfo(name, [f], []),
    RunSync.conflict => RunInfo(name, [f], [], conflicts: [f]),
    RunSync.partial => RunInfo(name, [f, f], [f]),
  };
}

/// Another computer: its own identity.
class Elsewhere extends LocalSide {
  Elsewhere(this.id);
  final String id;
  @override
  Stream<Uint8List> read(String path) =>
      path == '/etc/machine-id' ? Stream.value(Uint8List.fromList('$id\n'.codeUnits)) : super.read(path);
}

/// A drive where removing fails (a broken connection).
class Stuck extends LocalSide {
  @override
  Future<bool> removeTemp(String path) async => false;
}

Syncs syncs({({bool known, int? run}) taking = (known: false, run: null), bool daq = false, bool same = false, List<dynamic>? temps, List<dynamic>? machines}) => Syncs(
  loadMachines: () => machines,
  loadTemps: () => temps,
  saveTemps: (_) async {},
  route: (id) => id == 'b' ? ['jump', 'b'] : [id],
  sftp: (_) => throw UnimplementedError(),
  connected: (_) => false,
  load: () => null,
  save: (_) async {},
  takingRun: (_) => taking,
  isDaq: (_) => daq,
  sameMachine: (_, _) => same,
);

SyncPair pair(String src, String dst) => SyncPair(
  id: 'x',
  name: 'x',
  srcHost: 'a',
  dstHost: 'b',
  dstDir: dst,
  sources: [SyncSource(path: src, kind: 'runs', into: 'data')],
);

void main() {
  final runs = SyncSource(path: '/data/exp/data', kind: 'runs');
  final found = [
    SourceUnits(runs, [
      unit('run1', mtime: 1, RunSync.same),
      unit('run2', mtime: 2, RunSync.missing),
      unit('run3', mtime: 3, RunSync.conflict),
      unit('run4', mtime: 4, RunSync.partial),
      unit('run5', mtime: 5, RunSync.missing),
    ]),
  ];
  final pr = pair('/data/exp/data', '/disks/luna/x');

  test('copy all: missing and partial, never conflicts; the newest held back when the state is unknown', () {
    final s = syncs();
    expect(s.pending(pr, found).map((c) => c.$2.name), ['run2', 'run4']);
    expect(s.heldBack(pr, found, found.first.units.last), isTrue);
  });

  test('state unknown: the run changed last is held back too, whatever its number', () {
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final set = [SourceUnits(runs, [unit('run7', RunSync.missing, mtime: now - 3600), unit('run3', RunSync.missing, mtime: now - 1800)])];
    expect(syncs().holdReason(pr, set, set.first.units.last), startsWith('Changed last'));
    expect(syncs().holdReason(pr, set, set.first.units.first), startsWith('Newest'));
    expect(syncs(taking: (known: true, run: null)).pending(pr, set).length, 2);
  });

  test('a run known to be taken is held back; known idle, nothing is', () {
    expect(syncs(taking: (known: true, run: 4)).pending(pr, found).map((c) => c.$2.name), ['run2', 'run5']);
    expect(syncs(taking: (known: true, run: null)).pending(pr, found).map((c) => c.$2.name), ['run2', 'run4', 'run5']);
  });

  test('a DAQ is never a destination; folders that overlap on one machine are refused', () async {
    final root = Directory.systemTemp.createTempSync('ov');
    addTearDown(() => root.deleteSync(recursive: true));
    final data = Directory(p.join(root.path, 'data'))..createSync();
    final side = LocalSide();
    expect(await syncs(daq: true).refusal(pair(data.path, '/x'), side, side), contains('DAQ'));
    // The destination inside the source, reached through a link.
    final link = Link(p.join(root.path, 'alias'))..createSync(data.path);
    expect(await syncs(same: true).refusal(pair(data.path, p.join(link.path, 'copy')), side, side), contains('overlap'));
    expect(await syncs(same: true).refusal(pair(data.path, p.join(root.path, 'elsewhere')), side, side), isNull);
    final a = Elsewhere('0123456789abcdef0123456789abcdef'), b = Elsewhere('fedcba9876543210fedcba9876543210');
    expect(await syncs().refusal(pair(data.path, data.path), a, b), isNull); // two computers
    // Two entries, one computer (by its identity): the overlap is seen.
    expect(await syncs().refusal(pair(data.path, p.join(data.path, 'copy')), a, a), contains('overlap'));
    // Another entry for a DAQ seen before is refused as well.
    final seen = syncs(machines: [b.id])..start();
    addTearDown(seen.dispose);
    expect(await seen.refusal(pair(data.path, '/x'), a, b), contains('DAQ'));
    // Not a folder to copy: /.
    expect(await syncs().refusal(pair('/', '/x'), a, b), startsWith('Not a source'));
  });

  test('anything changed in the last minutes is held back, whatever the run state', () {
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final fresh = unit('run6', RunSync.missing, mtime: now - 60);
    final found2 = [SourceUnits(runs, [unit('run2', RunSync.missing), fresh])];
    final s = syncs(taking: (known: true, run: null));
    expect(s.holdReason(pr, found2, fresh), startsWith('Changed in the last'));
    expect(s.pending(pr, found2).map((c) => c.$2.name), ['run2']);
  });

  test('a recorded temporary file is forgotten only once it is gone', () async {
    final root = Directory.systemTemp.createTempSync('tmp');
    addTearDown(() => root.deleteSync(recursive: true));
    final f = File(p.join(root.path, '.bc-a.1.part'))..writeAsStringSync('half');
    final s = syncs(temps: [{'host': 'b', 'path': f.path}, {'host': 'c', 'path': '/elsewhere/.bc-x.1.part'}])..start();
    addTearDown(s.dispose);
    await s.cleanTemps('b', Stuck());
    expect(s.tempsOn('b'), [f.path]); // not removed: still recorded
    await s.cleanTemps('b', LocalSide());
    expect(s.tempsOn('b'), isEmpty);
    expect(f.existsSync(), isFalse);
    expect(s.tempsOn('c'), ['/elsewhere/.bc-x.1.part']); // another drive: untouched
  });

  test('a running copy uses the hosts on its way', () {
    final s = syncs()..start();
    addTearDown(s.dispose);
    final job = SyncJob(pair('/a', '/b'), auto: false)..state = JobState.copying;
    s.jobs.add(job);
    expect([s.uses('a'), s.uses('b'), s.uses('jump'), s.uses('other')], [true, true, true, false]);
  });

  test('a sync saved by an earlier version keeps its runs folder', () {
    final old = SyncPair.fromJson({'id': 's1', 'name': 'n', 'srcHost': 'a', 'srcDir': '/data/x', 'dstHost': 'b', 'dstDir': '/d'});
    expect(old.sources.single.path, '/data/x');
    expect(old.sources.single.kind, 'runs');
    final again = SyncPair.fromJson(pair('/data/y', '/d').toJson());
    expect((again.sources.single.into, again.dstFor(again.sources.single)), ('data', '/d/data'));
  });

  test('raw or ROOT only: a run counts only the files of that kind', () async {
    final d = Directory.systemTemp.createTempSync('bcf');
    for (final n in ['run1/data.bin', 'run1/run1.root', 'run2/data.bin']) {
      File(p.join(d.path, 'src', n))
        ..parent.createSync(recursive: true)
        ..writeAsStringSync(n);
    }
    Directory(p.join(d.path, 'dst')).createSync();
    final side = LocalSide();
    Future<RunInfo> cmp(String run, String files) => compareRun(side, p.join(d.path, 'src'), side, p.join(d.path, 'dst'), run,
        keep: SyncSource(path: '', kind: 'runs', files: files).keep);
    expect((await cmp('run1', 'raw')).toSend.map((f) => f.rel), ['run1/data.bin']);
    expect((await cmp('run1', 'root')).toSend.map((f) => f.rel), ['run1/run1.root']);
    expect((await cmp('run1', 'all')).toSend.length, 2);
    final none = await cmp('run2', 'root');
    expect(none.files, isEmpty);
    expect(none.makeDir, isFalse); // no empty run folder made for it
    expect(SyncSource.fromJson(SyncSource(path: '/x', kind: 'runs', files: 'root').toJson()).files, 'root');
    d.deleteSync(recursive: true);
  });

  test('runs chosen in the file browser: only those, kept as runs', () {
    final s = SyncSource.fromJson(SyncSource(path: '/d/data', kind: 'runs', only: ['run7', 'run8']).toJson());
    expect(s.kind, 'runs');
    expect(s.only, ['run7', 'run8']);
    expect(SyncSource.fromJson(SyncSource(path: '/d', kind: 'runs').toJson()).only, isEmpty);
  });

  test('a Windows WebDAQ folder as SFTP names it', () {
    expect(sftpPath(r'D:\WebDAQ\experiments\27Al'), '/D:/WebDAQ/experiments/27Al');
    expect(sftpPath('/home/luna/NUCLEAR/DAQ'), '/home/luna/NUCLEAR/DAQ');
  });

  test('a run chosen in the file browser is not "newest" when newer runs are left out', () {
    final only = SyncSource(path: '/data/exp/data', kind: 'runs', only: ['run100']);
    final set = [SourceUnits(only, [unit('run100', RunSync.missing, mtime: 1000)], others: [(run: 200, mtime: 5000)])];
    expect(syncs().holdReason(pr, set, set.first.units.single), isNull);
    final alone = [SourceUnits(only, [unit('run100', RunSync.missing, mtime: 1000)])];
    expect(syncs().holdReason(pr, alone, alone.first.units.single), startsWith('Newest'));
  });
}
