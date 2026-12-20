/// The experiments on a DAQ and where their copies are on the LUNA drives,
/// found by looking at folders (read only). Pure Dart.
///
/// An experiment is a WebDAQ working folder: it has its run database
/// (app.db), its settings (conf/settings.json, conf/experiment.json) or run
/// folders (data/runN): the rule WebDAQ's own "discover" uses.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import 'sync.dart';

final _runName = RegExp(r'^run(\d+)$');

class Experiment {
  Experiment({
    required this.path,
    this.title = '',
    this.runs = const [],
    this.hasDb = false,
    this.rootDir = '',
  });

  /// Its folder.
  final String path;
  String get name => p.posix.basename(path);

  /// The title its people gave it (conf/experiment.json), or ''.
  final String title;

  /// The run numbers with a folder in data/.
  final List<int> runs;
  final bool hasDb;

  /// Where its ROOT files go ('' = in the run folders), from conf/conversion.json.
  final String rootDir;

  String get dataDir => p.posix.join(path, 'data');
  String get dbPath => p.posix.join(path, 'app.db');
  String get shown => title.isNotEmpty ? title : name;

  Map<String, dynamic> toJson() => {
    'path': path,
    if (title.isNotEmpty) 'title': title,
    'runs': runs,
    if (hasDb) 'hasDb': true,
    if (rootDir.isNotEmpty) 'rootDir': rootDir,
  };

  factory Experiment.fromJson(Map<String, dynamic> j) => Experiment(
    path: '${j['path']}',
    title: '${j['title'] ?? ''}',
    runs: [for (final r in (j['runs'] as List? ?? const [])) if (r is num) r.toInt()],
    hasDb: j['hasDb'] == true,
    rootDir: '${j['rootDir'] ?? ''}',
  );
}

/// What a scan found, and whether it stopped early (too many folders, too slow).
class Scan {
  Scan(this.found, {this.partial = false});
  final List<Experiment> found;
  final bool partial;
}

/// Small JSON files only (settings, description): never a data file.
const _maxJson = 256 * 1024;

Future<Map<String, dynamic>?> _json(Side side, String path) async {
  try {
    final st = await side.stat(path);
    if (st == null || st.dir || st.size > _maxJson) return null;
    final bytes = await side.read(path).expand((b) => b).toList();
    final j = jsonDecode(utf8.decode(bytes, allowMalformed: true));
    return j is Map<String, dynamic> ? j : null;
  } catch (_) {
    return null;
  }
}

/// [dir] as an experiment, or null when it is not one. [entries]: its listing.
Future<Experiment?> experimentAt(Side side, String dir, List<Item> entries) async {
  final names = {for (final e in entries) e.name: e};
  final hasDb = names['app.db'] != null && !names['app.db']!.dir;
  var runs = <int>[];
  final data = names['data'];
  if (data != null && data.dir) {
    try {
      runs = [
        for (final e in await side.list(p.posix.join(dir, 'data')))
          if (e.dir && _runName.hasMatch(e.name)) int.parse(_runName.firstMatch(e.name)!.group(1)!),
      ]..sort();
    } catch (_) {}
  }
  Map<String, dynamic>? info, conversion;
  final conf = names['conf'];
  if (conf != null && conf.dir) {
    info = await _json(side, p.posix.join(dir, 'conf', 'experiment.json'));
    conversion = await _json(side, p.posix.join(dir, 'conf', 'conversion.json'));
    if (info == null && !hasDb && runs.isEmpty && await side.stat(p.posix.join(dir, 'conf', 'settings.json')) == null) {
      return null;
    }
  } else if (!hasDb && runs.isEmpty) {
    return null;
  }
  final title = info?['title'];
  final root = conversion?['root_dir'];
  return Experiment(
    path: dir,
    title: title is String ? title.split(RegExp(r'\s+')).join(' ').trim() : '',
    runs: runs,
    hasDb: hasDb,
    rootDir: root is String ? root.trim() : '',
  );
}

/// The experiments under [roots] (each root itself and folders up to [depth]
/// below it). Hidden folders, run folders and an experiment's own folders
/// are not entered. Stops after [maxFolders] folders or [budget].
Future<Scan> scanExperiments(
  Side side,
  List<String> roots, {
  int depth = 2,
  int maxFolders = 500,
  Duration budget = const Duration(seconds: 20),
}) async {
  final end = DateTime.now().add(budget);
  final found = <String, Experiment>{};
  var opened = 0;
  var partial = false;
  Future<void> visit(String dir, int left) async {
    if (partial) return;
    if (opened >= maxFolders || DateTime.now().isAfter(end)) {
      partial = true;
      return;
    }
    opened++;
    final List<Item> entries;
    try {
      entries = await side.list(dir);
    } catch (_) {
      return; // not readable: not ours to look at
    }
    final e = await experimentAt(side, dir, entries);
    if (e != null) {
      found[p.posix.normalize(dir)] = e;
      return; // its sub-folders are its own (data, conf, calib…)
    }
    if (left <= 0) return;
    for (final c in entries) {
      if (!c.dir || c.name.startsWith('.') || _runName.hasMatch(c.name)) continue;
      await visit(p.posix.join(dir, c.name), left - 1);
    }
  }

  for (final r in roots) {
    if (r.trim().isEmpty) continue;
    await visit(r.trim(), depth);
  }
  final list = found.values.toList()..sort((a, b) => a.path.compareTo(b.path));
  return Scan(list, partial: partial);
}

/// Where [e]'s copy is among [copies] (experiments found on a drive): the
/// folder with the same name, else the one with the most of its runs.
Experiment? matchCopy(Experiment e, List<Experiment> copies) {
  final named = copies.where((c) => c.name == e.name).toList();
  if (named.length == 1) return named.single;
  final pool = named.isNotEmpty ? named : copies;
  Experiment? best;
  var most = 0;
  final mine = e.runs.toSet();
  for (final c in pool) {
    final n = c.runs.where(mine.contains).length;
    if (n > most) {
      most = n;
      best = c;
    }
  }
  // A few run numbers in common mean nothing (every experiment has run1).
  return most >= 3 || (best != null && named.isNotEmpty) ? best : null;
}

/// What differs between an experiment and its copy, by run folder.
class RunCheck {
  RunCheck({required this.missing, required this.onlyCopy, required this.noFolder});

  /// On the DAQ, not on the copy.
  final List<int> missing;

  /// On the copy, not on the DAQ.
  final List<int> onlyCopy;

  /// In the run database, with no folder on the DAQ.
  final List<int> noFolder;
}

RunCheck checkRuns(Experiment daq, Experiment? copy, {List<int> dbRuns = const []}) {
  final here = daq.runs.toSet();
  final there = (copy?.runs ?? const <int>[]).toSet();
  return RunCheck(
    missing: [for (final r in daq.runs) if (!there.contains(r)) r],
    onlyCopy: [for (final r in copy?.runs ?? const <int>[]) if (!here.contains(r)) r],
    noFolder: [for (final r in dbRuns) if (!here.contains(r)) r],
  );
}

/// Compact run lists: 1-5, 8, 10-12; with [max], the first [max] ranges and "…".
String runRanges(List<int> runs, {int? max}) {
  if (runs.isEmpty) return '';
  final s = [...runs]..sort();
  final out = <String>[];
  var a = s.first, b = s.first;
  for (final r in s.skip(1)) {
    if (r == b + 1) {
      b = r;
    } else {
      out.add(a == b ? '$a' : '$a-$b');
      a = b = r;
    }
  }
  out.add(a == b ? '$a' : '$a-$b');
  if (max != null && out.length > max) return '${out.take(max).join(', ')}, …';
  return out.join(', ');
}

/// A run database larger than this is not fetched (they are a few MB).
const maxDbBytes = 200 * 1024 * 1024;

/// The run numbers in [e]'s run database, read from a copy fetched into
/// [tmpDir] (the DAQ's file is only read) and removed after. Null when it
/// has none, is too large, or cannot be read (written at that moment).
Future<List<int>?> databaseRuns(Side side, Experiment e, Directory tmpDir) async {
  if (!e.hasDb) return null;
  final st = await side.stat(e.dbPath);
  if (st == null || st.dir || st.size > maxDbBytes) return null;
  final local = File(p.join(tmpDir.path, 'bc-db-${DateTime.now().microsecondsSinceEpoch}.db'));
  try {
    final sink = local.openWrite();
    await sink.addStream(side.read(e.dbPath));
    await sink.close();
    final db = sqlite3.open(local.path, mode: OpenMode.readOnly);
    try {
      return [for (final r in db.select('SELECT run_number FROM run_metadata WHERE run_number IS NOT NULL ORDER BY run_number')) r['run_number'] as int];
    } finally {
      db.close();
    }
  } catch (_) {
    return null;
  } finally {
    try {
      await local.delete();
    } catch (_) {}
  }
}
