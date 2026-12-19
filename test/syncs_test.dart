import 'dart:io';

import 'package:bellotti_connect/sync.dart';
import 'package:bellotti_connect/syncs.dart';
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

/// A drive where removing fails (a broken connection).
class Stuck extends LocalSide {
  @override
  Future<bool> removeTemp(String path) async => false;
}

Syncs syncs({({bool known, int? run}) taking = (known: false, run: null), bool daq = false, bool same = false, List<dynamic>? temps}) => Syncs(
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
      unit('run1', RunSync.same),
      unit('run2', RunSync.missing),
      unit('run3', RunSync.conflict),
      unit('run4', RunSync.partial),
      unit('run5', RunSync.missing),
    ]),
  ];
  final pr = pair('/data/exp/data', '/disks/luna/x');

  test('copy all: missing and partial, never conflicts; the newest held back when the state is unknown', () {
    final s = syncs();
    expect(s.pending(pr, found).map((c) => c.$2.name), ['run2', 'run4']);
    expect(s.heldBack(pr, found, found.first.units.last), isTrue);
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
    expect(await syncs().refusal(pair(data.path, data.path), side, side), isNull); // two computers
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
}
