import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:bellotti_connect/sync.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

/// A source whose one file grows while it is read (the run being taken).
/// A source that stops sending after its first chunk (a network gone silent).
class Silent extends LocalSide {
  @override
  Stream<Uint8List> read(String path) async* {
    yield Uint8List.fromList([1]);
    await Completer<void>().future; // never more
  }
}

class Growing extends LocalSide {
  Growing(this.file);
  final String file;
  @override
  Stream<Uint8List> read(String path) async* {
    yield* super.read(path);
    if (path == file) yield Uint8List.fromList([1, 2, 3]);
  }
}

void main() {
  late Directory root;
  late String src, dst;
  final side = LocalSide();

  void put(String path, String text, {DateTime? at}) {
    final f = File(p.join(src, path))..createSync(recursive: true);
    f.writeAsStringSync(text);
    f.setLastModifiedSync(at ?? DateTime(2026, 12, 1, 10));
  }

  setUp(() {
    root = Directory.systemTemp.createTempSync('sync');
    src = p.join(root.path, 'daq');
    dst = p.join(root.path, 'luna04');
    Directory(dst).createSync();
    put('run2/data.bin', 'aaaa');
    put('run2/settings/board0.json', '{}');
    put('run10/data.bin', 'bbbbbbbb');
    put('run3/data.bin', 'cc');
    put('run3/.bc-data.bin.123.part', 'half'); // a copy in progress: not a run file
    File(p.join(src, 'notes.txt')).writeAsStringSync('not a run');
  });
  tearDown(() => root.deleteSync(recursive: true));

  Future<List<RunInfo>> compareAll() async => [
    for (final r in await runFolders(side, src)) await compareRun(side, src, side, dst, r),
  ];

  test('runs in natural order, all missing at first', () async {
    expect(await runFolders(side, src), ['run2', 'run3', 'run10']);
    final runs = await compareAll();
    expect(runs.map((r) => r.state), everyElement(RunSync.missing));
    expect(runs.first.files.map((f) => f.rel), unorderedEquals(['run2/data.bin', 'run2/settings/board0.json']));
    expect(runs[1].files.map((f) => f.rel), ['run3/data.bin']);
  });

  test('a batch is copied with times kept; a second compare finds them the same', () async {
    final runs = await compareAll();
    final pr = SyncProgress();
    await sendRuns(side, src, side, dst, [runs[0], runs[2]], pr);
    expect((pr.runsDone, pr.filesDone, pr.bytesDone), (2, 3, 4 + 2 + 8));
    expect(File(p.join(dst, 'run2/settings/board0.json')).readAsStringSync(), '{}');
    expect(File(p.join(dst, 'run10/data.bin')).lastModifiedSync(), DateTime(2026, 12, 1, 10));
    final again = await compareAll();
    expect(again.map((r) => r.state), [RunSync.same, RunSync.missing, RunSync.same]);
    // No temporary files left.
    expect(Directory(dst).listSync(recursive: true).where((e) => isTemp(p.basename(e.path))), isEmpty);
  });

  test('a file that differs on the destination is a conflict and is never replaced', () async {
    await sendRuns(side, src, side, dst, await compareAll(), SyncProgress());
    File(p.join(dst, 'run2/mine.txt')).writeAsStringSync('kept');
    put('run2/data.bin', 'aaaaaa', at: DateTime(2026, 12, 2)); // changed at the source
    final runs = await compareAll();
    expect(runs[0].state, RunSync.conflict);
    expect(runs[0].conflicts.single.rel, 'run2/data.bin');
    expect(runs[0].toSend, isEmpty);
    await sendRuns(side, src, side, dst, [runs[0]], SyncProgress());
    expect(File(p.join(dst, 'run2/data.bin')).readAsStringSync(), 'aaaa');
    expect(File(p.join(dst, 'run2/mine.txt')).readAsStringSync(), 'kept');
  });

  test('an old compare cannot replace a file that appeared meanwhile', () async {
    final runs = await compareAll(); // run3/data.bin missing here
    Directory(p.join(dst, 'run3')).createSync(recursive: true);
    File(p.join(dst, 'run3/data.bin')).writeAsStringSync('someone else');
    final pr = SyncProgress();
    await sendRuns(side, src, side, dst, [runs[1]], pr);
    expect(File(p.join(dst, 'run3/data.bin')).readAsStringSync(), 'someone else');
    expect(pr.failed.single, contains('appeared'));
  });

  test('an empty run is made; links are counted, not copied', () async {
    Directory(p.join(src, 'run4')).createSync();
    Link(p.join(src, 'run2', 'big')).createSync('/etc');
    final run4 = await compareRun(side, src, side, dst, 'run4');
    expect(run4.state, RunSync.missing);
    await sendRuns(side, src, side, dst, [run4], SyncProgress());
    expect(Directory(p.join(dst, 'run4')).existsSync(), isTrue);
    expect((await compareRun(side, src, side, dst, 'run4')).state, RunSync.same);
    final run2 = await compareRun(side, src, side, dst, 'run2');
    expect(run2.links, 1);
    expect(run2.files.any((f) => f.rel.contains('big')), isFalse);
  });

  test('a file that changes during the copy is not kept; the others go on', () async {
    final runs = await compareAll();
    final grower = Growing(p.join(src, 'run3', 'data.bin'));
    final pr = SyncProgress();
    await sendRuns(grower, src, side, dst, [runs[1], runs[2]], pr);
    expect(File(p.join(dst, 'run3/data.bin')).existsSync(), isFalse);
    expect(Directory(p.join(dst, 'run3')).listSync(), isEmpty); // no temporary file left
    expect(pr.failed.single, startsWith('run3/data.bin'));
    expect(File(p.join(dst, 'run10/data.bin')).readAsStringSync(), 'bbbbbbbb');
  });

  test('a silent source fails the file after the stall limit; Stop ends the wait at once', () async {
    final runs = await compareAll();
    final pr = SyncProgress();
    final temps = <String>{};
    await sendRuns(Silent(), src, side, dst, [runs[1]], pr, stall: const Duration(milliseconds: 400), onTemp: (t, open) => open ? temps.add(t) : temps.remove(t));
    expect(pr.failed.single, contains('no data'));
    expect(File(p.join(dst, 'run3/data.bin')).existsSync(), isFalse);
    // The given-up write still ends (the test source never does): its
    // temporary file is known until it is gone.
    expect(temps.length, lessThanOrEqualTo(1));
    expect(temps.every((t) => isTemp(p.basename(t))), isTrue);
    final stop = SyncProgress();
    final going = sendRuns(Silent(), src, side, dst, [runs[2]], stop, stall: const Duration(minutes: 5));
    await Future<void>.delayed(const Duration(milliseconds: 200));
    stop.cancelled = true;
    await going.timeout(const Duration(seconds: 2)); // not five minutes
  });

  test('only a recorded temporary file of this app is ever removed', () async {
    final mine = File(p.join(dst, '.bc-x.1.part'))..writeAsStringSync('half');
    final other = File(p.join(dst, 'x.part'))..writeAsStringSync('someone else');
    await side.removeTemp(other.path);
    await side.removeTemp(mine.path);
    expect((mine.existsSync(), other.existsSync()), (false, true));
  });

  test('cancel stops between chunks without leaving a file', () async {
    final runs = await compareAll();
    final pr = SyncProgress()..cancelled = true;
    await sendRuns(side, src, side, dst, runs, pr);
    expect(Directory(dst).listSync(recursive: true).whereType<File>(), isEmpty);
  });

  test('single files are units too (ROOT files, a database)', () async {
    put('run2.root', 'rootdata');
    put('app.db', 'db');
    final all = await units(side, src);
    expect(all.map((u) => u.name), ['app.db', 'notes.txt', 'run2', 'run2.root', 'run3', 'run10']);
    final r = await compareRun(side, src, side, dst, 'run2.root');
    expect((r.isFile, r.state, r.files.single.rel), (true, RunSync.missing, 'run2.root'));
    await sendRuns(side, src, side, dst, [r], SyncProgress());
    expect(File(p.join(dst, 'run2.root')).readAsStringSync(), 'rootdata');
    expect((await compareRun(side, src, side, dst, 'run2.root')).state, RunSync.same);
  });

  test('checksums: the same file, a changed one, one that cannot be read', () async {
    final d = Directory.systemTemp.createTempSync('bcsum');
    for (final side in ['a', 'b']) {
      File(p.join(d.path, side, 'run1', 'x.bin'))
        ..parent.createSync(recursive: true)
        ..writeAsStringSync('same');
      File(p.join(d.path, side, 'run1', 'y.bin')).writeAsStringSync(side);
    }
    final s = LocalSide();
    final r = await verifyFiles(s, p.join(d.path, 'a'), s, p.join(d.path, 'b'), ['run1/x.bin', 'run1/y.bin', 'run1/z.bin'], SyncProgress());
    expect(r, {'run1/x.bin': Check.same, 'run1/y.bin': Check.differs, 'run1/z.bin': Check.unknown});
    expect(windowsPath('/D:/WebDAQ/experiments/27Al'), r'D:\WebDAQ\experiments\27Al');
    expect(windowsPath('/home/luna'), isNull);
    d.deleteSync(recursive: true);
  });

  test('shell quoting keeps a name one word', () {
    expect(shellQuote("it's -n \$(x).bin"), "'it'\\''s -n \$(x).bin'");
  });

  test('natural order and run numbers', () {
    final l = ['run10', 'run9', 'run100', 'Run2', 'calib'];
    l.sort(naturalCompare);
    expect(l, ['Run2', 'calib', 'run9', 'run10', 'run100']);
    expect(runNumber('run1016'), 1016);
    expect(runNumber('run1016.overwritten-2026'), isNull);
    expect(runNumber('run1016.root'), 1016);
    expect(runNumber('run1016_coinc.root'), 1016);
    expect(runNumber('run10x'), isNull);
  });
}
