import 'dart:io';

import 'package:bellotti_connect/experiment_book.dart';
import 'package:bellotti_connect/sync.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory base;
  void file(String rel) {
    final f = File(p.join(base.path, rel));
    f.parent.createSync(recursive: true);
    f.writeAsStringSync('x');
  }

  setUp(() => base = Directory.systemTemp.createTempSync('bcbook'));
  tearDown(() => base.deleteSync(recursive: true));

  test('scan roots: an experiment\'s data folder means its experiment and the ones next to it', () {
    expect(scanRoots('/home/luna/NUCLEAR/DAQ/data', '/home/luna'), ['/home/luna/NUCLEAR']);
    expect(scanRoots('/D:/WebDAQ/experiments', '/C:/Users/NUC'), ['/D:/WebDAQ/experiments']);
    expect(scanRoots('DAQ/EASY/data', '/home/shades'), ['/home/shades/DAQ']);
    expect(scanRoots('', '/home/x'), ['/home/x']);
  });

  test('first connection scans a DAQ once; copies are found on the drive and kept', () async {
    file('daq/exps/27Al/app.db');
    for (final r in [1, 2, 3, 4]) {
      file('daq/exps/27Al/data/run$r/a.bin');
      file('daq/exps/14N/data/run$r/a.bin');
    }
    for (final r in [1, 2]) {
      file('drive/luna04/27Al/data/run$r/a.bin');
    }
    file('drive/luna04/27Al/app.db');
    Map<String, dynamic>? stored;
    final book = ExperimentBook(
      load: () => stored,
      save: (j) async => stored = j,
      side: (_) async => LocalSide(),
      isDaq: (h) => h == 'daq',
      startPath: (_) => p.join(base.path, 'daq/exps/27Al/data'),
    )..start();
    book.connected('drive'); // not a DAQ: nothing
    book.connected('daq');
    while (book.scanning('daq')) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(book.scans.keys, ['daq']);
    expect(book.scans['daq']!.found.map((e) => e.name), ['14N', '27Al']);
    expect(await book.findCopies('daq', 'drive', [p.join(base.path, 'drive/luna04')]), 1);
    final al = book.scans['daq']!.found.last;
    final copy = book.copies[ExperimentBook.key('daq', al.path)]!;
    expect(copy.runs, [1, 2]);

    final again = ExperimentBook(load: () => stored, save: (j) async => stored = j, side: (_) async => LocalSide(), isDaq: (_) => true, startPath: (_) => '')..start();
    expect(again.scans['daq']!.found.length, 2);
    expect(again.copies.length, 1);

    final pair = ExperimentBook.pairFor('daq', al, copy, 'root');
    expect(pair.sources.map((s) => '${s.kind}:${s.files}'), ['runs:root', 'file:all']);
    expect(pair.dstDir, copy.path);
  });
}
