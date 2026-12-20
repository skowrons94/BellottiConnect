/// The syncs this device keeps (a DAQ's run folder → a folder on a drive),
/// the copies running now, and the repeats while the app is open. Pure Dart.
library;

import 'dart:async';

import 'package:dartssh2/dartssh2.dart';
import 'package:path/path.dart' as p;

import 'sync.dart';

/// What a sync copies from the source computer.
class SyncSource {
  SyncSource({required this.path, required this.kind, this.into = '', this.label = '', this.files = 'all', List<String>? only})
    : only = only ?? [];

  /// Only these entries of the folder ("runs"/"folder"); all when empty.
  List<String> only;

  /// Which files: "all", "raw" (all but ROOT files) or "root" (ROOT files only).
  String files;

  /// Whether a file (its path in the unit) is copied.
  bool Function(String rel)? get keep => switch (files) {
    'raw' => (r) => !r.toLowerCase().endsWith('.root'),
    'root' => (r) => r.toLowerCase().endsWith('.root'),
    _ => null,
  };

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

  Map<String, dynamic> toJson() => {
    'path': path,
    'kind': kind,
    'into': into,
    if (label.isNotEmpty) 'label': label,
    if (files != 'all') 'files': files,
    if (only.isNotEmpty) 'only': only,
  };
  factory SyncSource.fromJson(Map<String, dynamic> j) => SyncSource(
    path: '${j['path'] ?? ''}',
    kind: const {'runs', 'folder', 'file'}.contains(j['kind']) ? '${j['kind']}' : 'folder',
    into: '${j['into'] ?? ''}',
    label: '${j['label'] ?? ''}',
    files: const {'raw', 'root'}.contains(j['files']) ? '${j['files']}' : 'all',
    only: [for (final n in (j['only'] as List? ?? const [])) '$n'],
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
    this.verify = true,
  });
  final String id;

  /// Compare checksums of what was just copied (worked out on each computer).
  bool verify;

  /// Files whose copy differs from the source, from the last check.
  List<String> differs = [];

  /// What the last Verify found ('' when none).
  String lastCheck = '';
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
    if (!verify) 'verify': false,
    if (differs.isNotEmpty) 'differs': differs,
    if (lastCheck.isNotEmpty) 'lastCheck': lastCheck,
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
    verify: j['verify'] != false,
  )
    ..differs = [for (final d in (j['differs'] as List? ?? const [])) '$d']
    ..lastCheck = '${j['lastCheck'] ?? ''}'
    ..lastAt = DateTime.tryParse('${j['lastAt']}')
    ..lastResult = '${j['lastResult'] ?? ''}';
}

/// One source of a sync and what each of its units needs.
class SourceUnits {
  SourceUnits(this.source, this.units, {this.error, this.others = const []});
  final SyncSource source;
  final List<RunInfo> units;

  /// The folder's other entries (left out by [SyncSource.only]): their run
  /// numbers and times still decide which run is the newest.
  final List<({int? run, int? mtime})> others;

  /// Why it could not be read (a folder not there), or null.
  final String? error;
}

enum JobState { comparing, copying, done, failed, cancelled }

class SyncJob {
  SyncJob(this.pair, {required this.auto, this.checkOnly = false});
  final SyncPair pair;
  final bool auto;

  /// Only compares checksums (Verify), copies nothing.
  final bool checkOnly;

  /// Files checked: the same, different, not known.
  int same = 0, differs = 0, unknown = 0;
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
    this.shell,
    this.loadTemps,
    this.saveTemps,
    required this.connected,
    required this.load,
    required this.save,
    required this.takingRun,
    required this.isDaq,
    required this.sameMachine,
    this.route,
    this.loadMachines,
    this.saveMachines,
  });

  /// The identities (/etc/machine-id) of the DAQ computers seen so far,
  /// kept on the device: another entry for one (an alias, a tunnel) is
  /// then still known as a DAQ.
  final List<dynamic>? Function()? loadMachines;
  final Future<void> Function(List<String>)? saveMachines;
  final _daqMachines = <String>{};

  /// The identity of the computer behind [side], or null (no such file).
  static Future<String?> machineId(Side side) async {
    try {
      final b = await side.read('/etc/machine-id').expand((x) => x).take(200).toList().timeout(const Duration(seconds: 15));
      final id = String.fromCharCodes(b).trim();
      return RegExp(r'^[0-9a-f]{16,64}$').hasMatch(id) ? id : null;
    } catch (_) {
      return null;
    }
  }

  /// Notes the identity of [host] when it is a DAQ.
  Future<void> noteMachine(String host, Side side) async {
    if (!isDaq(host)) return;
    final id = await machineId(side);
    if (id != null && _daqMachines.add(id)) await saveMachines?.call([..._daqMachines]);
  }

  /// Whether the computer behind [side] is a DAQ seen before.
  Future<bool> isDaqMachine(Side side) async {
    final id = await machineId(side);
    return id != null && _daqMachines.contains(id);
  }

  /// The hosts on the way to a host, itself included (jump hosts first).
  final List<String> Function(String hostId)? route;

  /// The SFTP session of a host (connecting, maybe asking for a password).
  final Future<SftpClient> Function(String hostId) sftp;

  /// Its SSH session: for the source's clock (date) and a placement that
  /// never replaces (ln) on the destination. Optional (tests).
  final Future<SSHClient> Function(String hostId)? shell;

  /// The temporary files of copies in progress, by host, kept on the device
  /// so one left by a killed app is removed (by its exact name) later.
  final List<dynamic>? Function()? loadTemps;
  final Future<void> Function(List<Map<String, String>>)? saveTemps;
  final _temps = <({String host, String path})>{};

  /// How recent a change holds a unit back: it may still be written.
  static const quiet = Duration(minutes: 10);

  /// The source's clock at the last compare (seconds), by pair.
  final _srcNow = <String, int>{};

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
    _temps
      ..clear()
      ..addAll([
        for (final t in loadTemps?.call() ?? const [])
          if (t is Map && t['host'] is String && t['path'] is String) (host: t['host'] as String, path: t['path'] as String),
      ]);
    _daqMachines
      ..clear()
      ..addAll([for (final m in loadMachines?.call() ?? const []) if (m is String) m]);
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
  bool get copying => jobs.any((j) => j.running);
  /// Whether a running copy needs [hostId]: one of its two computers, or a
  /// host either is reached through (disconnecting it ends the copy too).
  bool uses(String hostId) => jobs.any((j) {
    if (!j.running) return false;
    final via = {
      for (final h in [j.pair.srcHost, j.pair.dstHost]) ...(route?.call(h) ?? [h]),
    };
    return via.contains(hostId);
  });

  /// Stops every copy and waits (a little) for each to clean up its
  /// temporary file and note its result.
  Future<void> stopAll() async {
    for (final j in jobs.where((j) => j.running)) {
      j.cancel();
    }
    for (var i = 0; i < 50 && copying; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
  }

  void _noteTemp(String host, String path, bool open) {
    open ? _temps.add((host: host, path: path)) : _temps.remove((host: host, path: path));
    saveTemps?.call([for (final t in _temps) {'host': t.host, 'path': t.path}]);
  }

  /// Removes the temporary files a killed copy left on [host] (only those
  /// this app recorded, by exact name), unless a copy is writing now.
  Future<void> cleanTemps(String host, Side side) async {
    if (copying) return;
    for (final t in [..._temps.where((t) => t.host == host)]) {
      // The record goes only with the file: kept to try again otherwise.
      if (await side.removeTemp(t.path)) _noteTemp(t.host, t.path, false);
    }
  }

  /// The recorded temporary files (for tests).
  List<String> tempsOn(String host) => [for (final t in _temps) if (t.host == host) t.path];

  Future<SftpSide> _side(String host) async {
    final c = await sftp(host);
    SSHClient? sh;
    try {
      sh = await shell?.call(host);
    } catch (_) {}
    final side = SftpSide(c, shell: sh);
    await noteMachine(host, side);
    return side;
  }

  /// The source computer's clock (seconds): recent changes are judged by
  /// it, not by this device's. Null when it cannot be read (no shell).
  Future<int?> _clock(String host) async {
    try {
      final sh = await shell?.call(host);
      if (sh != null) {
        // Windows has no `date +%s` (cmd would even wait for a new date).
        final home = await (await sftp(host)).absolute('.');
        final cmd = windowsPath(home) != null
            ? 'powershell -NoProfile -Command "[DateTimeOffset]::UtcNow.ToUnixTimeSeconds()"'
            : 'date +%s';
        // stdout only: a login script's warnings go to stderr.
        final r = await runQuiet(sh, cmd, limit: const Duration(seconds: 15));
        final lines = r.out.trim().split('\n');
        return int.tryParse(lines.last.trim());
      }
    } catch (_) {}
    return null;
  }

  /// Why [pair] may not run, or null: a DAQ as destination, or folders that
  /// overlap on one computer (real paths, links resolved).
  Future<String?> refusal(SyncPair pair, Side src, Side dst) async {
    const daq = 'The destination is a DAQ: choose a drive.';
    if (isDaq(pair.dstHost)) return daq;
    for (final s in pair.sources) {
      if (p.posix.normalize(s.path) == '/' || s.into.contains('/') || s.into == '..') return 'Not a source: ${s.path}';
    }
    if (await isDaqMachine(dst)) return daq; // another entry for a DAQ
    final here = await machineId(dst);
    final one = sameMachine(pair.srcHost, pair.dstHost) || (here != null && here == await machineId(src));
    if (!one) return null;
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
    final src = await _side(pair.srcHost);
    final dst = await _side(pair.dstHost);
    await cleanTemps(pair.dstHost, dst);
    final clock = await _clock(pair.srcHost);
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
        var others = const <({int? run, int? mtime})>[];
        if (s.isFile) {
          base = p.posix.dirname(s.path);
          names = [p.posix.basename(s.path)];
        } else {
          base = s.path;
          final all = await units(src, s.path, files: s.kind != 'runs');
          names = [for (final i in all) if (s.only.isEmpty || s.only.contains(i.name)) i.name];
          others = [for (final i in all) if (s.only.isNotEmpty && !s.only.contains(i.name)) (run: runNumber(i.name), mtime: i.mtime)];
        }
        final list = <RunInfo>[];
        for (final n in names) {
          final u = await compareRun(src, base, dst, pair.dstFor(s), n, keep: s.keep);
          if (s.keep == null || u.files.isNotEmpty) list.add(u);
          onRun?.call(++done, 0);
        }
        out.add(SourceUnits(s, list, others: others));
      } catch (e) {
        out.add(SourceUnits(s, const [], error: e is SftpStatusError ? '${s.path}: ${e.message}' : '$e'));
      }
    }
    // Without the source's clock, its newest change stands for "now": the
    // unit changed last (and any within the hold time of it) is held back,
    // whatever this device's clock says.
    _srcNow[pair.id] =
        clock ??
        [
          for (final g in out)
            for (final u in g.units) ?u.newest,
        ].fold<int>(0, (a, b) => b > a ? b : a);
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
        // Each step gives way to Stop at once (a silent network).
        Future<T> orStop<T>(Future<T> f) => Future.any([f, pr.stopped.then<T>((_) => throw StateError('Stopped'))]);
        final src = await orStop(_side(pair.srcHost));
        final dst = await orStop(_side(pair.dstHost));
        final no = await orStop(refusal(pair, src, dst));
        final clock = await orStop(_clock(pair.srcHost));
        if (clock != null) _srcNow[pair.id] = clock; // else: the compare's
        if (no != null) throw StateError(no);
        final fresh = <(SyncSource, RunInfo)>[];
        for (final (s, u) in chosen) {
          if (pr.cancelled) break;
          final base = s.isFile ? p.posix.dirname(s.path) : s.path;
          pr.current = 'Comparing ${u.name}';
          changed(force: false);
          final now = await orStop(compareRun(src, base, dst, pair.dstFor(s), u.name, keep: s.keep));
          // Held back now (it started being written): not copied.
          if (holdReason(pair, const [], now, newest: false) == null) fresh.add((s, now));
        }
        pr.current = '';
        job.runs = fresh.length; // what is really sent now
        pr.filesTotal = fresh.fold(0, (a, c) => a + c.$2.toSend.length);
        pr.bytesTotal = fresh.fold(0, (a, c) => a + c.$2.bytesToSend);
        for (final s in pair.sources) {
          final mine = [for (final (from, u) in fresh) if (from.path == s.path && from.kind == s.kind) u];
          if (mine.isEmpty || pr.cancelled) continue;
          final base = s.isFile ? p.posix.dirname(s.path) : s.path;
          await sendRuns(
            src,
            base,
            dst,
            pair.dstFor(s),
            mine,
            pr,
            onProgress: () => changed(force: false),
            onTemp: (tmp, open) => _noteTemp(pair.dstHost, tmp, open),
          );
        }
        if (pair.verify && !pr.cancelled) {
          await _check(job, src, dst, [
            for (final (s, u) in fresh) (s, [for (final f in u.toSend) f.rel]),
          ]);
        }
        job.state = pr.cancelled ? JobState.cancelled : (pr.failed.isEmpty ? JobState.done : JobState.failed);
        if (pr.failed.isNotEmpty) {
          job.error = '${pr.failed.length} file${pr.failed.length == 1 ? '' : 's'} not copied: ${pr.failed.take(3).join('; ')}'
              '${pr.failed.length > 3 ? '; …' : ''}';
        }
      } catch (e) {
        job.state = job.progress.cancelled ? JobState.cancelled : JobState.failed;
        job.error = e is SftpStatusError ? e.message : (e is StateError ? e.message : '$e');
      }
      // The pair may have been edited meanwhile: note it on the current one.
      final now = pairs.where((x) => x.id == pair.id).firstOrNull ?? pair;
      final n = job.runs;
      now.lastAt = DateTime.now();
      final checked = job.same + job.differs + job.unknown == 0
          ? ''
          : job.differs > 0
          ? ' · ${job.differs} differ'
          : job.unknown > 0
          ? ' · ${job.same} checked, ${job.unknown} not'
          : ' · checked';
      now.lastResult = switch (job.state) {
        JobState.done => n == 0 ? 'Nothing new' : '$n copied$checked',
        JobState.cancelled => 'Stopped',
        _ => 'Failed: ${job.error}',
      };
      jobs.removeWhere((j) => !j.running && j != job && j.pair.id == pair.id);
      await persist();
    }();
    return job;
  }

  /// Compares checksums of [files] (by source) and notes the ones that
  /// differ on the pair; a file that is the same again leaves that list.
  Future<void> _check(SyncJob job, Side src, Side dst, List<(SyncSource, List<String>)> files) async {
    final pr = job.progress;
    final now = pairs.where((x) => x.id == job.pair.id).firstOrNull ?? job.pair;
    pr
      ..filesDone = 0
      ..filesTotal = files.fold(0, (a, f) => a + f.$2.length);
    for (final (s, rels) in files) {
      if (pr.cancelled) break;
      final base = s.isFile ? p.posix.dirname(s.path) : s.path;
      final dir = job.pair.dstFor(s);
      final r = await verifyFiles(src, base, dst, dir, rels, pr, onProgress: () => changed(force: false));
      for (final e in r.entries) {
        final where = p.posix.join(dir, e.key);
        switch (e.value) {
          case Check.same:
            job.same++;
            now.differs.remove(where);
          case Check.differs:
            job.differs++;
            if (!now.differs.contains(where)) now.differs.add(where);
          case Check.unknown:
            job.unknown++;
        }
      }
    }
  }

  /// Compares checksums of the chosen units' files that are on both sides
  /// (copies nothing). Held-back units are left out: a DAQ taking data is
  /// not read twice.
  /// [found]: the whole compare, for the hold-back rules (the newest run
  /// when the DAQ's state is not known).
  SyncJob verifyCopies(SyncPair pair, List<(SyncSource, RunInfo)> chosen, {List<SourceUnits> found = const []}) {
    final running = runningFor(pair);
    if (running != null) return running;
    final job = SyncJob(pair, auto: false, checkOnly: true)
      ..state = JobState.copying
      ..runs = chosen.length;
    jobs.insert(0, job);
    changed();
    () async {
      final pr = job.progress;
      Future<T> orStop<T>(Future<T> f) => Future.any([f, pr.stopped.then<T>((_) => throw StateError('Stopped'))]);
      try {
        final src = await orStop(_side(pair.srcHost));
        final dst = await orStop(_side(pair.dstHost));
        final clock = await orStop(_clock(pair.srcHost));
        if (clock != null) _srcNow[pair.id] = clock;
        final todo = <(SyncSource, List<String>)>[
          for (final (s, u) in chosen)
            if (holdReason(pair, found, u) == null)
              (s, [for (final f in u.files) if (!u.toSend.contains(f)) f.rel]),
        ];
        await _check(job, src, dst, todo);
        job.state = job.progress.cancelled ? JobState.cancelled : JobState.done;
      } catch (e) {
        job.state = job.progress.cancelled ? JobState.cancelled : JobState.failed;
        job.error = e is StateError ? e.message : '$e';
      }
      // The copy's time and result stay: the repeats count from the copy.
      final now = pairs.where((x) => x.id == pair.id).firstOrNull ?? pair;
      job.error = switch (job.state) {
        JobState.done => job.differs > 0
            ? '${job.differs} differ from the source'
            : '${job.same} the same${job.unknown > 0 ? ', ${job.unknown} not checked' : ''}',
        JobState.cancelled => 'Stopped',
        _ => job.error,
      };
      now.lastCheck = job.error ?? '';
      jobs.removeWhere((j) => !j.running && j != job && j.pair.id == pair.id);
      await persist();
    }();
    return job;
  }

  /// Why [u] must not be copied now, or null:
  /// - the run the DAQ is taking (a fresh reading);
  /// - anything changed in the last [quiet] by the source's clock (a run
  ///   just started or stopped, a ROOT file being written, a database);
  /// - when the DAQ's state is not known, the newest run.
  /// A copy made too early would be kept short for ever: a file that is on
  /// the destination is never replaced.
  /// [newest]: apply the last rule (only with the whole list in [found]).
  String? holdReason(SyncPair pair, List<SourceUnits> found, RunInfo u, {bool newest = true}) {
    final t = takingRun(pair.srcHost);
    final n = runNumber(u.name);
    if (t.known && t.run != null && n == t.run) return 'Being taken';
    final now = _srcNow[pair.id] ?? DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final changed = u.newest;
    if (changed != null && now - changed < quiet.inSeconds) return 'Changed in the last ${quiet.inMinutes} min';
    if (newest && !t.known && n != null) {
      final top = [
        for (final g in found) ...[
          for (final x in g.units) ?runNumber(x.name),
          for (final o in g.others) ?o.run,
        ],
      ].fold<int?>(null, (a, b) => a == null || b > a ? b : a);
      if (n == top) return 'Newest, may be running';
    }
    if (newest && !t.known && changed != null) {
      // Run numbers can be set back: the run changed last may be the one
      // being taken, whatever its number.
      final last = [
        for (final g in found) ...[
          for (final x in g.units) ?x.newest,
          for (final o in g.others) ?o.mtime,
        ],
      ].fold<int?>(null, (a, b) => a == null || b > a ? b : a);
      if (changed == last) return 'Changed last, may be running';
    }
    return null;
  }

  bool heldBack(SyncPair pair, List<SourceUnits> found, RunInfo u) => holdReason(pair, found, u) != null;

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
