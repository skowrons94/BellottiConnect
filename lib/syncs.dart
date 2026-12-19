/// The syncs this device keeps (a DAQ's run folder → a folder on a drive),
/// the copies running now, and the repeats while the app is open. Pure Dart.
library;

import 'dart:async';

import 'package:dartssh2/dartssh2.dart';
import 'package:path/path.dart' as p;

import 'sync.dart';

/// What a sync copies from the source computer.
class SyncSource {
  SyncSource({required this.path, required this.kind, this.into = '', this.label = ''});

  /// A folder or a file on the source computer.
  String path;

  /// "runs": a folder of run folders; "folder": a folder whose entries are
  /// copied one by one (ROOT files); "file": one file (a database).
  String kind;

  /// The folder for it in the destination folder ("" = the destination itself).
  String into;
  String label;

  bool get isFile => kind == 'file';
  String get shown => label.isNotEmpty ? label : (kind == 'runs' ? 'Runs' : kind == 'file' ? 'File' : 'Folder');

  Map<String, dynamic> toJson() => {'path': path, 'kind': kind, 'into': into, if (label.isNotEmpty) 'label': label};
  factory SyncSource.fromJson(Map<String, dynamic> j) => SyncSource(
    path: '${j['path'] ?? ''}',
    kind: const {'runs', 'folder', 'file'}.contains(j['kind']) ? '${j['kind']}' : 'folder',
    into: '${j['into'] ?? ''}',
    label: '${j['label'] ?? ''}',
  );
}

class SyncPair {
  SyncPair({
    required this.id,
    required this.name,
    required this.srcHost,
    required this.dstHost,
    required this.dstDir,
    required this.sources,
    this.repeatMinutes = 0,
  });
  final String id;
  String name, srcHost, dstHost, dstDir;
  List<SyncSource> sources;

  /// 0: only by hand. Otherwise every so many minutes while the app is open
  /// and both computers are connected (it never asks for a password).
  int repeatMinutes;

  /// The last finished copy (by hand or repeated): when, and what happened.
  DateTime? lastAt;
  String lastResult = '';

  String dstFor(SyncSource s) => s.into.isEmpty ? dstDir : p.posix.join(dstDir, s.into);

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'srcHost': srcHost,
    'dstHost': dstHost,
    'dstDir': dstDir,
    'sources': [for (final s in sources) s.toJson()],
    'repeatMinutes': repeatMinutes,
    if (lastAt != null) 'lastAt': lastAt!.toIso8601String(),
    'lastResult': lastResult,
  };

  factory SyncPair.fromJson(Map<String, dynamic> j) => SyncPair(
    id: '${j['id']}',
    name: '${j['name'] ?? ''}',
    srcHost: '${j['srcHost'] ?? ''}',
    dstHost: '${j['dstHost'] ?? ''}',
    dstDir: '${j['dstDir'] ?? ''}',
    sources: [
      for (final s in (j['sources'] as List? ?? const [])) SyncSource.fromJson(Map<String, dynamic>.from(s as Map)),
      // An earlier version: one folder of runs.
      if (j['sources'] == null && j['srcDir'] != null) SyncSource(path: '${j['srcDir']}', kind: 'runs'),
    ],
    repeatMinutes: (j['repeatMinutes'] as num?)?.toInt() ?? 0,
  )
    ..lastAt = DateTime.tryParse('${j['lastAt']}')
    ..lastResult = '${j['lastResult'] ?? ''}';
}

/// One source of a sync and what each of its units needs.
class SourceUnits {
  SourceUnits(this.source, this.units, {this.error});
  final SyncSource source;
  final List<RunInfo> units;

  /// Why it could not be read (a folder not there), or null.
  final String? error;
}

enum JobState { comparing, copying, done, failed, cancelled }

class SyncJob {
  SyncJob(this.pair, {required this.auto});
  final SyncPair pair;
  final bool auto;
  final progress = SyncProgress();
  JobState state = JobState.comparing;
  String? error;
  int runs = 0;
  final DateTime started = DateTime.now();
  bool get running => state == JobState.comparing || state == JobState.copying;
  void cancel() => progress.cancelled = true;
}

class Syncs {
  Syncs({
    required this.sftp,
    required this.connected,
    required this.load,
    required this.save,
    required this.takingRun,
    required this.isDaq,
    required this.sameMachine,
  });

  /// The SFTP session of a host (connecting, maybe asking for a password).
  final Future<SftpClient> Function(String hostId) sftp;

  /// Whether a host is connected now (a repeat never connects by itself).
  final bool Function(String hostId) connected;
  final List<dynamic>? Function() load;
  final Future<void> Function(List<Map<String, dynamic>>) save;

  /// What a DAQ is doing, from a fresh WebDAQ reading: known false when
  /// there is none (then the newest run is held back).
  final ({bool known, int? run}) Function(String hostId) takingRun;

  /// A computer that takes data: never a destination.
  final bool Function(String hostId) isDaq;

  /// Two host entries that are the same computer.
  final bool Function(String a, String b) sameMachine;

  final pairs = <SyncPair>[];
  final jobs = <SyncJob>[];
  final _changes = StreamController<void>.broadcast();
  Stream<void> get changes => _changes.stream;
  Timer? _timer;
  bool _repeating = false;
  DateTime _lastTick = DateTime.fromMillisecondsSinceEpoch(0);

  void start() {
    pairs
      ..clear()
      ..addAll([for (final j in load() ?? const []) SyncPair.fromJson(Map<String, dynamic>.from(j as Map))]);
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(minutes: 1), (_) => repeatDue());
  }

  void dispose() => _timer?.cancel();

  void changed({bool force = true}) {
    final now = DateTime.now();
    if (force || now.difference(_lastTick).inMilliseconds > 200) {
      _lastTick = now;
      _changes.add(null);
    }
  }

  Future<void> persist() async {
    await save([for (final p in pairs) p.toJson()]);
    changed();
  }

  Future<void> put(SyncPair p) async {
    final i = pairs.indexWhere((x) => x.id == p.id);
    i < 0 ? pairs.add(p) : pairs[i] = p;
    await persist();
  }

  Future<void> remove(SyncPair p) async {
    for (final j in jobs.where((j) => j.pair.id == p.id && j.running)) {
      j.cancel();
    }
    pairs.removeWhere((x) => x.id == p.id);
    await persist();
  }

  SyncJob? runningFor(SyncPair p) => jobs.where((j) => j.pair.id == p.id && j.running).firstOrNull;

  /// Why [pair] may not run, or null: a DAQ as destination, or folders that
  /// overlap on one computer (real paths, links resolved).
  Future<String?> refusal(SyncPair pair, Side src, Side dst) async {
    if (isDaq(pair.dstHost)) return 'The destination is a DAQ: choose a drive.';
    if (!sameMachine(pair.srcHost, pair.dstHost)) return null;
    for (final s in pair.sources) {
      final from = await _real(src, s.path);
      final to = await _real(dst, pair.dstFor(s));
      if (from == to || p.posix.isWithin(from, to) || p.posix.isWithin(to, from)) {
        return '${s.path} and ${pair.dstFor(s)} overlap.';
      }
    }
    return null;
  }

  /// The real path of [path], links resolved, also when it does not exist
  /// yet: its deepest existing folder resolved, the rest added.
  static Future<String> _real(Side side, String path) async {
    final x = p.posix.normalize(path);
    if (await side.stat(x) != null) {
      try {
        final r = await side.real(x);
        return r.length > 1 && r.endsWith('/') ? r.substring(0, r.length - 1) : r;
      } catch (_) {}
    }
    final up = p.posix.dirname(x);
    if (up == x) return x;
    return p.posix.join(await _real(side, up), p.posix.basename(x));
  }

  /// Every unit of every source of [pair], with what it needs at the destination.
  Future<List<SourceUnits>> compare(SyncPair pair, {void Function(int done, int unused)? onRun}) async {
    final src = SftpSide(await sftp(pair.srcHost));
    final dst = SftpSide(await sftp(pair.dstHost));
    if (await dst.stat(pair.dstDir) == null) {
      throw StateError('${pair.dstDir} does not exist on the destination. Make it first, or choose another.');
    }
    final no = await refusal(pair, src, dst);
    if (no != null) throw StateError(no);
    final out = <SourceUnits>[];
    var done = 0;
    for (final s in pair.sources) {
      try {
        final List<String> names;
        final String base;
        if (s.isFile) {
          base = p.posix.dirname(s.path);
          names = [p.posix.basename(s.path)];
        } else {
          base = s.path;
          names = [for (final i in await units(src, s.path, files: s.kind != 'runs')) i.name];
        }
        final list = <RunInfo>[];
        for (final n in names) {
          list.add(await compareRun(src, base, dst, pair.dstFor(s), n));
          onRun?.call(++done, 0);
        }
        out.add(SourceUnits(s, list));
      } catch (e) {
        out.add(SourceUnits(s, const [], error: e is SftpStatusError ? '${s.path}: ${e.message}' : '$e'));
      }
    }
    return out;
  }

  /// Copies the chosen units; each is compared again just before, so only
  /// what is missing now is sent. One job per pair at a time.
  SyncJob send(SyncPair pair, List<(SyncSource, RunInfo)> chosen, {bool auto = false}) {
    final running = runningFor(pair);
    if (running != null) return running;
    final job = SyncJob(pair, auto: auto)
      ..state = JobState.copying
      ..runs = chosen.length;
    jobs.insert(0, job);
    changed();
    () async {
      final pr = job.progress;
      try {
        final src = SftpSide(await sftp(pair.srcHost));
        final dst = SftpSide(await sftp(pair.dstHost));
        final no = await refusal(pair, src, dst);
        if (no != null) throw StateError(no);
        final fresh = <(SyncSource, RunInfo)>[];
        for (final (s, u) in chosen) {
          if (pr.cancelled) break;
          final base = s.isFile ? p.posix.dirname(s.path) : s.path;
          pr.current = 'Comparing ${u.name}';
          changed(force: false);
          fresh.add((s, await compareRun(src, base, dst, pair.dstFor(s), u.name)));
        }
        pr.current = '';
        pr.filesTotal = fresh.fold(0, (a, c) => a + c.$2.toSend.length);
        pr.bytesTotal = fresh.fold(0, (a, c) => a + c.$2.bytesToSend);
        for (final s in pair.sources) {
          final mine = [for (final (from, u) in fresh) if (from.path == s.path && from.kind == s.kind) u];
          if (mine.isEmpty || pr.cancelled) continue;
          final base = s.isFile ? p.posix.dirname(s.path) : s.path;
          await sendRuns(src, base, dst, pair.dstFor(s), mine, pr, onProgress: () => changed(force: false));
        }
        job.state = pr.cancelled ? JobState.cancelled : (pr.failed.isEmpty ? JobState.done : JobState.failed);
        if (pr.failed.isNotEmpty) {
          job.error = '${pr.failed.length} file${pr.failed.length == 1 ? '' : 's'} not copied: ${pr.failed.take(3).join('; ')}'
              '${pr.failed.length > 3 ? '; …' : ''}';
        }
      } catch (e) {
        job.state = JobState.failed;
        job.error = e is SftpStatusError ? e.message : (e is StateError ? e.message : '$e');
      }
      // The pair may have been edited meanwhile: note it on the current one.
      final now = pairs.where((x) => x.id == pair.id).firstOrNull ?? pair;
      final n = chosen.length;
      now.lastAt = DateTime.now();
      now.lastResult = switch (job.state) {
        JobState.done => n == 0 ? 'Nothing new' : '$n copied',
        JobState.cancelled => 'Stopped',
        _ => 'Failed: ${job.error}',
      };
      jobs.removeWhere((j) => !j.running && j != job && j.pair.id == pair.id);
      await persist();
    }();
    return job;
  }

  /// The unit a copy must not take now: the run being taken; or, when that
  /// is not known, the newest run (it may still be written).
  bool heldBack(SyncPair pair, List<SourceUnits> found, RunInfo u) {
    final t = takingRun(pair.srcHost);
    final n = runNumber(u.name);
    if (n == null) return false;
    if (t.known) return t.run != null && n == t.run;
    final newest = [
      for (final g in found)
        for (final x in g.units)
          ?runNumber(x.name),
    ].fold<int?>(null, (a, b) => a == null || b > a ? b : a);
    return n == newest;
  }

  /// What a "copy all" takes: every unit with something missing, except
  /// the ones held back.
  List<(SyncSource, RunInfo)> pending(SyncPair pair, List<SourceUnits> found) => [
    for (final g in found)
      for (final u in g.units)
        if ((u.state == RunSync.missing || u.state == RunSync.partial) && !heldBack(pair, found, u)) (g.source, u),
  ];

  /// Repeated syncs whose time has come, when both computers are connected.
  /// One pass at a time: a slow compare never piles up.
  Future<void> repeatDue() async {
    if (_repeating) return;
    _repeating = true;
    try {
      for (final p in List.of(pairs)) {
        if (p.repeatMinutes <= 0 || runningFor(p) != null) continue;
        if (p.lastAt != null && DateTime.now().difference(p.lastAt!).inMinutes < p.repeatMinutes) continue;
        if (!connected(p.srcHost) || !connected(p.dstHost)) continue;
        try {
          final todo = pending(p, await compare(p));
          if (todo.isNotEmpty) {
            send(p, todo, auto: true);
          } else {
            p.lastAt = DateTime.now();
            p.lastResult = 'Nothing new';
            await persist();
          }
        } catch (e) {
          p.lastAt = DateTime.now();
          p.lastResult = 'Failed: ${e is StateError ? e.message : e}';
          await persist();
        }
      }
    } finally {
      _repeating = false;
    }
  }
}
