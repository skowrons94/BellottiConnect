import 'dart:io';

import 'package:bellotti_connect/experiments.dart';
import 'package:bellotti_connect/sync.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

void main() {
  late Directory base;
  final side = LocalSide();

  void file(String rel, [String text = 'x']) {
    final f = File(p.join(base.path, rel));
    f.parent.createSync(recursive: true);
    f.writeAsStringSync(text);
  }

  setUp(() => base = Directory.systemTemp.createTempSync('bcexp'));
  tearDown(() => base.deleteSync(recursive: true));

  test('finds the experiments two levels down, with title, runs and ROOT folder', () async {
    file('27Al/app.db');
    file('27Al/conf/experiment.json', '{"title": "27Al(p,g)  resonance"}');
    file('27Al/conf/conversion.json', '{"root_dir": "/data/root/27Al"}');
    file('27Al/data/run1/a.bin');
    file('27Al/data/run12/a.bin');
    file('old/2024/14N/data/run3/a.bin'); // three levels: not reached
    file('group/first/conf/settings.json', '{}');
    file('codes/README', 'not an experiment');
    file('group/empty/data/notes.txt'); // a data folder without runs
    final s = await scanExperiments(side, [base.path]);
    expect(s.found.map((e) => p.relative(e.path, from: base.path)), ['27Al', 'group/first']);
    final al = s.found.first;
    expect(al.title, '27Al(p,g) resonance');
    expect(al.runs, [1, 12]);
    expect(al.hasDb, isTrue);
    expect(al.rootDir, '/data/root/27Al');
    expect(s.partial, isFalse);
  });

  test('a scan stops after its folder limit and says so', () async {
    for (var i = 0; i < 20; i++) {
      file('d$i/x/readme');
    }
    final s = await scanExperiments(side, [base.path], maxFolders: 5);
    expect(s.partial, isTrue);
  });

  test('a copy is matched by name, else by the runs it shares', () {
    final daq = Experiment(path: '/d/27Al', runs: [1, 2, 3, 4, 5]);
    final byName = Experiment(path: '/luna04/27Al', runs: [1]);
    final byRuns = Experiment(path: '/luna04/al27-2026', runs: [2, 3, 4]);
    final other = Experiment(path: '/luna04/14N', runs: [1]);
    expect(matchCopy(daq, [other, byName, byRuns])?.path, '/luna04/27Al');
    expect(matchCopy(daq, [other, byRuns])?.path, '/luna04/al27-2026');
    expect(matchCopy(daq, [other]), isNull); // run1 alone means nothing
  });

  test('run checks: missing on the copy, only on the copy, in the database without a folder', () {
    final daq = Experiment(path: '/d/x', runs: [1, 2, 3, 5]);
    final copy = Experiment(path: '/l/x', runs: [1, 2, 4]);
    final c = checkRuns(daq, copy, dbRuns: [1, 2, 3, 5, 6]);
    expect(c.missing, [3, 5]);
    expect(c.onlyCopy, [4]);
    expect(c.noFolder, [6]);
    expect(runRanges([1, 2, 3, 5, 8, 9]), '1-3, 5, 8-9');
    expect(runRanges([1, 2, 3, 5, 8, 9], max: 2), '1-3, 5, …');
  });

  test('stored and read back', () {
    final e = Experiment(path: '/d/x', title: 'T', runs: [1, 2], hasDb: true, rootDir: '/r');
    final back = Experiment.fromJson(e.toJson());
    expect(back.toJson(), e.toJson());
  });

  test('the run database is read from a copy; the original is unchanged', () async {
    file('x/data/run1/a.bin');
    final dbFile = p.join(base.path, 'x', 'app.db');
    final db = sqlite3.open(dbFile);
    db.execute('CREATE TABLE run_metadata (id INTEGER PRIMARY KEY, run_number INTEGER, start_time TEXT)');
    db.execute('INSERT INTO run_metadata (run_number) VALUES (1), (2), (7)');
    db.close();
    final before = File(dbFile).readAsBytesSync();
    final e = (await scanExperiments(side, [base.path])).found.single;
    final tmp = Directory.systemTemp.createTempSync('bcdb');
    expect(await databaseRuns(side, e, tmp), [1, 2, 7]);
    expect(tmp.listSync(), isEmpty);
    expect(File(dbFile).readAsBytesSync(), before);
    expect(checkRuns(e, null, dbRuns: [1, 2, 7]).noFolder, [2, 7]);
  });
}
