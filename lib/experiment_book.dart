/// The experiments of each DAQ and where their copies are, kept on this
/// device. A DAQ is scanned (read only) the first time it is connected, and
/// again on request. Pure Dart.
library;

import 'dart:async';

import 'package:path/path.dart' as p;

import 'experiments.dart';
import 'sync.dart';
import 'syncs.dart';

/// Where an experiment's copy is: a computer with the LUNA drives, a folder.
class CopyPlace {
  CopyPlace(this.host, this.path, {this.runs = const []});
  final String host, path;
  final List<int> runs;
  Map<String, dynamic> toJson() => {'host': host, 'path': path, 'runs': runs};
  static CopyPlace? fromJson(dynamic j) => j is Map && j['host'] is String && j['path'] is String
      ? CopyPlace('${j['host']}', '${j['path']}', runs: [for (final r in (j['runs'] as List? ?? const [])) if (r is num) r.toInt()])
      : null;
}

class HostScan {
  HostScan(this.at, this.found, {this.partial = false, this.error});
  final DateTime at;
  final List<Experiment> found;
  final bool partial;
  final String? error;
  Map<String, dynamic> toJson() => {
    'at': at.toIso8601String(),
    'found': [for (final e in found) e.toJson()],
    if (partial) 'partial': true,
    'error': ?error,
  };
  static HostScan? fromJson(dynamic j) {
    if (j is! Map) return null;
    final at = DateTime.tryParse('${j['at']}');
    if (at == null) return null;
    return HostScan(
      at,
      [for (final e in (j['found'] as List? ?? const [])) if (e is Map) Experiment.fromJson(Map<String, dynamic>.from(e))],
      partial: j['partial'] == true,
      error: j['error'] as String?,
    );
  }
}

/// The folders a DAQ is scanned under: around its start folder. A start
/// folder ".../data" is an experiment's data: its experiment and the ones
/// next to it are two levels up.
List<String> scanRoots(String startPath, String home) {
  var s = startPath.trim();
  if (s.isEmpty) return [home];
  if (s.startsWith('~')) s = s.substring(1).replaceFirst(RegExp('^/'), '');
  final abs = s.startsWith('/') ? s : p.posix.join(home, s);
  final n = p.posix.normalize(abs);
  if (p.posix.basename(n) == 'data') return [p.posix.dirname(p.posix.dirname(n))];
  return [n];
}

class ExperimentBook {
  ExperimentBook({required this.load, required this.save, required this.side, required this.isDaq, required this.startPath});

  final Map<String, dynamic>? Function() load;
  final Future<void> Function(Map<String, dynamic>) save;

  /// A host's files (connecting when needed).
  final Future<Side> Function(String hostId) side;
  final bool Function(String hostId) isDaq;
  final String Function(String hostId) startPath;

  final scans = <String, HostScan>{};

  /// By "daq host|experiment path".
  final copies = <String, CopyPlace>{};

  /// Experiments hidden by the user, same keys.
  final hidden = <String>{};
  final _scanning = <String>{};
  final _changes = StreamController<void>.broadcast();
  Stream<void> get changes => _changes.stream;

  static String key(String host, String path) => '$host|$path';

  void start() {
    final j = load() ?? const {};
    scans.clear();
    copies.clear();
    hidden.clear();
    final s = j['scans'];
    if (s is Map) {
      for (final e in s.entries) {
        final h = HostScan.fromJson(e.value);
        if (h != null) scans['${e.key}'] = h;
      }
    }
    final c = j['copies'];
    if (c is Map) {
      for (final e in c.entries) {
        final x = CopyPlace.fromJson(e.value);
        if (x != null) copies['${e.key}'] = x;
      }
    }
    hidden.addAll([for (final h in (j['hidden'] as List? ?? const [])) '$h']);
  }

  Future<void> _persist() async {
    await save({
      'scans': {for (final e in scans.entries) e.key: e.value.toJson()},
      'copies': {for (final e in copies.entries) e.key: e.value.toJson()},
      'hidden': [...hidden],
    });
    _changes.add(null);
  }

  bool scanning(String host) => _scanning.contains(host);

  /// Called when [host] is connected: a DAQ never scanned is scanned now.
  void connected(String host) {
    if (isDaq(host) && !scans.containsKey(host) && !_scanning.contains(host)) scan(host);
  }

  /// Looks for the experiments on [host] (read only).
  Future<HostScan> scan(String host) async {
    _scanning.add(host);
    _changes.add(null);
    HostScan result;
    try {
      final s = await side(host);
      final home = await s.real('.');
      final found = await scanExperiments(s, scanRoots(startPath(host), home));
      result = HostScan(DateTime.now(), found.found, partial: found.partial);
    } catch (e) {
      result = HostScan(DateTime.now(), scans[host]?.found ?? const [], error: '$e');
    } finally {
      _scanning.remove(host);
    }
    scans[host] = result;
    await _persist();
    return result;
  }

  /// Looks for each experiment of [daqHost] under the drive folders of
  /// [driveHost] and keeps what it finds (a copy chosen by hand stays).
  Future<int> findCopies(String daqHost, String driveHost, List<String> driveFolders) async {
    final list = scans[daqHost]?.found ?? const <Experiment>[];
    if (list.isEmpty) return 0;
    final s = await side(driveHost);
    final copiesThere = (await scanExperiments(s, driveFolders, depth: 2, maxFolders: 800)).found;
    var n = 0;
    for (final e in list) {
      final k = key(daqHost, e.path);
      final m = matchCopy(e, copiesThere);
      if (m != null) {
        copies[k] = CopyPlace(driveHost, m.path, runs: m.runs);
        n++;
      } else if (copies[k] != null && copies[k]!.host == driveHost) {
        // Read the chosen folder's runs again.
        final there = await _runsAt(s, copies[k]!.path);
        copies[k] = CopyPlace(driveHost, copies[k]!.path, runs: there);
      }
    }
    await _persist();
    return n;
  }

  static Future<List<int>> _runsAt(Side s, String path) async {
    try {
      final e = await experimentAt(s, path, await s.list(path));
      return e?.runs ?? const [];
    } catch (_) {
      return const [];
    }
  }

  /// The copy of an experiment chosen by hand.
  Future<void> setCopy(String daqHost, Experiment e, String driveHost, String path) async {
    final runs = await _runsAt(await side(driveHost), path);
    copies[key(daqHost, e.path)] = CopyPlace(driveHost, path, runs: runs);
    await _persist();
  }

  Future<void> setHidden(String daqHost, Experiment e, bool hide) async {
    final k = key(daqHost, e.path);
    hide ? hidden.add(k) : hidden.remove(k);
    await _persist();
  }

  /// The sync of [e] to its copy: the run folders (raw, ROOT or both), its
  /// ROOT folder when that is elsewhere, and the run database.
  static SyncPair pairFor(String daqHost, Experiment e, CopyPlace copy, String files) => SyncPair(
    id: 'exp:${key(daqHost, e.path)}',
    name: e.shown,
    srcHost: daqHost,
    dstHost: copy.host,
    dstDir: copy.path,
    sources: [
      SyncSource(path: e.dataDir, kind: 'runs', into: 'data', label: 'Runs', files: files),
      if (files != 'raw' && e.rootDir.isNotEmpty && !p.posix.isWithin(e.path, e.rootDir))
        SyncSource(path: e.rootDir, kind: 'folder', into: 'root', label: 'ROOT', files: 'root'),
      if (e.hasDb) SyncSource(path: e.dbPath, kind: 'file', label: 'Database'),
    ],
  );
}
