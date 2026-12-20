/// Copies run folders and files from one computer to another (a DAQ's data
/// to a LUNA drive): what is missing there, and a copy of the chosen units
/// that sends only what is missing. Pure Dart.
///
/// The rules, each kept here and not left to the caller:
/// - The source is only read.
/// - On the destination nothing existing is deleted or replaced: a file
///   that is there and differs is reported as a conflict and left alone.
/// - A copy is written under a temporary name and renamed into place only
///   when complete and only if the source did not change meanwhile.
/// The data pass through this device.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:dartssh2/dartssh2.dart';
import 'package:path/path.dart' as p;

class Item {
  Item(this.name, this.dir, this.size, this.mtime, {this.link = false});
  final String name;
  final bool dir;
  final int size;

  /// Seconds since 1970, or null.
  final int? mtime;

  /// A symbolic link: not followed, not copied, but reported.
  final bool link;
}

/// One computer's files.
abstract class Side {
  Future<List<Item>> list(String dir);
  Future<Item?> stat(String path);
  Stream<Uint8List> read(String path);
  Future<void> mkdirs(String dir);

  /// Writes [path] under a temporary name, then puts it in place, never over
  /// an existing file, and only if [check] passes; a failure removes the
  /// temporary file and leaves [path] as it was. [onTemp] hears the
  /// temporary name (true) and its end (false), so one left by a killed app
  /// can be removed later.
  Future<void> write(String path, Stream<Uint8List> data, int? mtime, {Future<void> Function()? check, void Function(String tmp, bool open)? onTemp});

  /// Removes a temporary file this app made (by its exact name); whether
  /// it is gone now.
  Future<bool> removeTemp(String path);

  /// The real path (symbolic links resolved), for overlap checks.
  Future<String> real(String path);

  /// The SHA-256 of [path] (hex), worked out on that computer, or null when
  /// it cannot be (no shell there).
  Future<String?> checksum(String path);
}

/// How long one file's checksum may take (a large raw file on a busy disk).
const checksumLimit = Duration(minutes: 30);

final _hex64 = RegExp(r'\b[0-9a-fA-F]{64}\b');

/// A Windows path as SFTP shows it (/D:/WebDAQ/x) for a Windows program.
String? windowsPath(String path) {
  final m = RegExp(r'^/?([A-Za-z]):(/.*)?$').firstMatch(path);
  if (m == null) return null;
  return '${m.group(1)}:${(m.group(2) ?? '/').replaceAll('/', r'\')}';
}

/// The temporary name of a copy in progress: hidden, recognisable, never a
/// source file.
String tempName(String path) {
  final base = p.posix.basename(path);
  final short = base.length > 180 ? base.substring(0, 180) : base;
  return p.posix.join(p.posix.dirname(path), '.bc-$short.${DateTime.now().microsecondsSinceEpoch}.part');
}

bool isTemp(String name) => name.startsWith('.bc-') && name.endsWith('.part');

class SftpSide implements Side {
  SftpSide(this.sftp, {this.shell});
  final SftpClient sftp;

  /// The same computer's SSH session, for a link that never replaces (ln).
  final SSHClient? shell;

  @override
  Future<List<Item>> list(String dir) async => [
    for (final e in await sftp.listdir(dir))
      if (e.filename != '.' && e.filename != '..')
        Item(e.filename, e.attr.isDirectory, e.attr.size ?? 0, e.attr.modifyTime, link: e.attr.isSymbolicLink),
  ];

  @override
  Future<Item?> stat(String path) async {
    try {
      final a = await sftp.stat(path);
      return Item(p.posix.basename(path), a.isDirectory, a.size ?? 0, a.modifyTime);
    } on SftpStatusError catch (e) {
      // Only "no such file" means absent: any other error (a stale NFS
      // handle, no permission) must not let a copy go over a file there.
      if (e.code == SftpStatusCode.noSuchFile) return null;
      rethrow;
    }
  }

  @override
  Stream<Uint8List> read(String path) async* {
    final f = await sftp.open(path);
    try {
      yield* f.read();
    } finally {
      await f.close();
    }
  }

  @override
  Future<void> mkdirs(String dir) async {
    var path = '';
    for (final part in p.posix.split(dir)) {
      path = path.isEmpty ? part : p.posix.join(path, part);
      if (await stat(path) == null) await sftp.mkdir(path);
    }
  }

  @override
  Future<void> write(String path, Stream<Uint8List> data, int? mtime, {Future<void> Function()? check, void Function(String tmp, bool open)? onTemp}) async {
    final tmp = tempName(path);
    var gone = false; // the temporary name no longer exists
    onTemp?.call(tmp, true);
    try {
      final f = await sftp.open(tmp, mode: SftpFileOpenMode.create | SftpFileOpenMode.exclusive | SftpFileOpenMode.write);
      try {
        await f.write(data).done;
        if (mtime != null) {
          try {
            await f.setStat(SftpFileAttrs(accessTime: mtime, modifyTime: mtime));
          } catch (_) {} // a drive that keeps no times: compared by size then
        }
      } finally {
        await f.close();
      }
      await check?.call();
      gone = await _place(tmp, path);
    } finally {
      if (!gone) gone = await removeTemp(tmp); // only the temporary file this call made
      // Forgotten only once it is really gone: otherwise the record stays,
      // and the file is removed the next time the drive is reached.
      if (gone) onTemp?.call(tmp, false);
    }
  }

  /// Puts [tmp] in place as [path] without ever replacing a file there. A
  /// hard link fails when the name exists, atomically, also on NFS (-T: a
  /// folder of that name is an error too, not a place to link into); SFTP's
  /// rename (posix-rename) would replace it. Without a shell, or on a drive
  /// without hard links: a check just before the rename.
  /// Returns whether the temporary name is gone.
  Future<bool> _place(String tmp, String path) async {
    final appeared = StateError('${p.posix.basename(path)} appeared on the destination meanwhile: kept.');
    if (shell != null) {
      final r = await runQuiet(shell!, 'ln -T -- ${shellQuote(tmp)} ${shellQuote(path)}');
      if (r.code == 0) return removeTemp(tmp);
      if (r.err.contains('File exists') || await stat(path) != null) throw appeared;
      // No hard links here (or no ln): fall back below.
    }
    if (await stat(path) != null) throw appeared;
    await sftp.rename(tmp, path);
    return true;
  }

  @override
  Future<bool> removeTemp(String path) async {
    if (!isTemp(p.posix.basename(path))) return false;
    try {
      await sftp.remove(path);
      return true;
    } on SftpStatusError catch (e) {
      return e.code == SftpStatusCode.noSuchFile; // already gone
    } catch (_) {
      return false;
    }
  }

  @override
  Future<String> real(String path) => sftp.absolute(path);

  /// Linux: sha256sum at the lowest priority (a DAQ keeps writing at full
  /// speed). Windows: certutil. Only the sum comes back, never the data.
  @override
  Future<String?> checksum(String path) async {
    final sh = shell;
    if (sh == null) return null;
    final win = windowsPath(path);
    // cmd and PowerShell would expand these inside the quotes: not checked.
    if (win != null && RegExp(r'[%$`!"]').hasMatch(win)) return null;
    final command = win != null
        ? 'cmd /c start "" /b /low /wait certutil -hashfile "$win" SHA256'
        : 'if command -v ionice >/dev/null; then nice -n 19 ionice -c3 sha256sum -- ${shellQuote(path)}; '
              'else nice -n 19 sha256sum -- ${shellQuote(path)}; fi';
    try {
      final r = await runQuiet(sh, command, limit: checksumLimit);
      if (r.code != 0) return null;
      // Older certutil prints the sum in pairs: "ab cd …".
      final text = win != null ? r.out.replaceAll(' ', '') : r.out;
      return _hex64.firstMatch(text)?.group(0)?.toLowerCase();
    } catch (_) {
      return null;
    }
  }
}

/// [s] as one shell word.
String shellQuote(String s) => "'${s.replaceAll("'", "'\\''")}'";

/// Runs [command] (exit code, stdout, stderr); gives up after [limit],
/// closing it (also a session that opens only after the limit).
Future<({int code, String out, String err})> runQuiet(SSHClient c, String command, {Duration limit = const Duration(seconds: 30)}) async {
  final opening = c.execute(command);
  final SSHSession s;
  try {
    s = await opening.timeout(limit);
  } on TimeoutException {
    opening.then((s) => s.close(), onError: (_) {});
    rethrow;
  }
  final out = BytesBuilder(copy: false), err = BytesBuilder(copy: false);
  try {
    await Future.wait([s.stdout.forEach(out.add), s.stderr.forEach(err.add), s.done]).timeout(limit);
  } on TimeoutException {
    s.close();
    rethrow;
  }
  return (code: s.exitCode ?? -1, out: utf8.decode(out.takeBytes(), allowMalformed: true), err: utf8.decode(err.takeBytes(), allowMalformed: true));
}

/// This device's files (for tests, and for a destination here).
class LocalSide implements Side {
  @override
  Future<List<Item>> list(String dir) async => [
    await for (final e in Directory(dir).list(followLinks: false))
      Item(p.basename(e.path), e is Directory, e is File ? await e.length() : 0, _secs(await e.stat()), link: e is Link),
  ];

  @override
  Future<Item?> stat(String path) async {
    final s = await FileStat.stat(path);
    if (s.type == FileSystemEntityType.notFound) return null;
    return Item(p.basename(path), s.type == FileSystemEntityType.directory, s.size, _secs(s));
  }

  static int _secs(FileStat s) => s.modified.millisecondsSinceEpoch ~/ 1000;

  @override
  Stream<Uint8List> read(String path) => File(path).openRead().map((c) => c is Uint8List ? c : Uint8List.fromList(c));

  @override
  Future<void> mkdirs(String dir) => Directory(dir).create(recursive: true);

  @override
  Future<void> write(String path, Stream<Uint8List> data, int? mtime, {Future<void> Function()? check, void Function(String tmp, bool open)? onTemp}) async {
    final tmp = File(tempName(path));
    onTemp?.call(tmp.path, true);
    try {
      final sink = tmp.openWrite();
      Object? error;
      StackTrace? trace;
      try {
        await sink.addStream(data);
      } catch (e, s) {
        (error, trace) = (e, s);
      }
      try {
        await sink.close();
      } catch (e, s) {
        error ??= e; // the first failure is the reason, not the close after it
        trace ??= s;
      }
      if (error != null) Error.throwWithStackTrace(error, trace!);
      if (mtime != null) await tmp.setLastModified(DateTime.fromMillisecondsSinceEpoch(mtime * 1000));
      await check?.call();
      if (await FileSystemEntity.type(path, followLinks: false) != FileSystemEntityType.notFound) {
        throw StateError('${p.basename(path)} appeared on the destination meanwhile: kept.');
      }
      // Tests only: a check before the rename (the drives use ln, above).
      if (await FileSystemEntity.type(path, followLinks: false) != FileSystemEntityType.notFound) {
        throw StateError('${p.basename(path)} appeared on the destination meanwhile: kept.');
      }
      await tmp.rename(path);
    } finally {
      if (await tmp.exists()) await tmp.delete();
      onTemp?.call(tmp.path, false);
    }
  }

  @override
  Future<bool> removeTemp(String path) async {
    if (!isTemp(p.basename(path))) return false;
    try {
      await File(path).delete();
      return true;
    } on PathNotFoundException {
      return true;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<String> real(String path) async {
    try {
      return await Directory(path).resolveSymbolicLinks();
    } catch (_) {
      return p.normalize(p.absolute(path));
    }
  }

  @override
  Future<String?> checksum(String path) async {
    try {
      return (await sha256.bind(File(path).openRead()).first).toString();
    } catch (_) {
      return null;
    }
  }
}

/// A file to send: its path relative to the source folder (starting with
/// its unit's name, e.g. "run12/data.bin" or "run12.root"), size and time.
typedef Want = ({String rel, int size, int? mtime});

enum RunSync { missing, partial, same, conflict }

/// One unit of a sync: a run folder, or a single file (a ROOT file, a
/// database), compared and copied as a whole.
class RunInfo {
  RunInfo(this.name, this.files, this.toSend, {this.isFile = false, this.conflicts = const [], this.links = 0, this.makeDir = false});
  final String name;
  final bool isFile;

  /// Every file of the unit on the source.
  final List<Want> files;

  /// Those missing on the destination.
  final List<Want> toSend;

  /// Those on the destination that differ: never replaced, only reported.
  final List<Want> conflicts;

  /// Symbolic links inside it, not copied.
  final int links;

  /// An empty folder not yet on the destination.
  final bool makeDir;

  /// The newest time of its files (seconds), or null.
  int? get newest => files.map((f) => f.mtime).whereType<int>().fold<int?>(null, (a, b) => a == null || b > a ? b : a);

  int get bytes => files.fold(0, (a, f) => a + f.size);
  int get bytesToSend => toSend.fold(0, (a, f) => a + f.size);
  RunSync get state {
    if (toSend.isEmpty && !makeDir) return conflicts.isEmpty ? RunSync.same : RunSync.conflict;
    return toSend.length == files.length ? RunSync.missing : RunSync.partial;
  }
}

/// The destination copy is the same file: the same size, and not older than
/// the source (a copy gets the source's time; on a drive that keeps no
/// times it gets the time it was made, which is later).
bool same(Item? there, Want f) =>
    there != null && !there.dir && there.size == f.size && (f.mtime == null || there.mtime == null || there.mtime! >= f.mtime! - 1);

/// The entries of [srcDir] (each a unit), in natural order (run2 before
/// run10): its folders, and with [files] also its files. Links are left out.
Future<List<Item>> units(Side src, String srcDir, {bool files = true}) async {
  final out = [
    for (final i in await src.list(srcDir))
      if (!i.link && !i.name.startsWith('.') && !isTemp(i.name) && (i.dir || files)) i,
  ];
  out.sort((a, b) => naturalCompare(a.name, b.name));
  return out;
}

/// The run folders in [srcDir].
Future<List<String>> runFolders(Side src, String srcDir) async => [for (final i in await units(src, srcDir, files: false)) i.name];

/// What the unit [name] in [srcDir] (a folder or a file) needs in [dstDir].
/// [keep]: which files count (by their path in the unit); all when null.
Future<RunInfo> compareRun(Side src, String srcDir, Side dst, String dstDir, String name, {bool Function(String rel)? keep}) async {
  final top = await src.stat(p.posix.join(srcDir, name));
  if (top == null) throw StateError('${p.posix.join(srcDir, name)} is not there.');
  final files = <Want>[];
  var links = 0;
  Future<void> walk(String rel) async {
    for (final i in await src.list(p.posix.join(srcDir, rel))) {
      final r = p.posix.join(rel, i.name);
      if (i.link) {
        links++;
      } else if (i.dir) {
        await walk(r);
      } else if (!isTemp(i.name) && (keep == null || keep(r))) {
        files.add((rel: r, size: i.size, mtime: i.mtime));
      }
    }
  }

  if (top.dir) {
    await walk(name);
  } else if (keep == null || keep(name)) {
    files.add((rel: name, size: top.size, mtime: top.mtime));
  }
  final toSend = <Want>[], conflicts = <Want>[];
  final dirThere = top.dir ? await dst.stat(p.posix.join(dstDir, name)) : null;
  if (top.dir && dirThere == null) {
    toSend.addAll(files);
  } else {
    // One listing per folder, not one stat per file.
    final byDir = <String, Map<String, Item>>{};
    for (final f in files) {
      final d = p.posix.dirname(f.rel);
      final listing = byDir[d] ??= await _listing(dst, p.posix.normalize(p.posix.join(dstDir, d)));
      final there = listing[p.posix.basename(f.rel)];
      if (there == null) {
        toSend.add(f);
      } else if (!same(there, f)) {
        conflicts.add(f);
      }
    }
  }
  return RunInfo(
    name,
    files,
    toSend,
    isFile: !top.dir,
    conflicts: conflicts,
    links: links,
    makeDir: top.dir && dirThere == null && files.isEmpty && keep == null,
  );
}

Future<Map<String, Item>> _listing(Side side, String dir) async {
  try {
    return {for (final i in await side.list(dir)) i.name: i};
  } catch (_) {
    return {};
  }
}

class SyncProgress {
  int bytesDone = 0, bytesTotal = 0, filesDone = 0, filesTotal = 0, runsDone = 0;
  String current = '';
  bool _cancelled = false;
  final _stop = Completer<void>();
  bool get cancelled => _cancelled;

  /// Completes on Stop.
  Future<void> get stopped => _stop.future;
  set cancelled(bool v) {
    if (!v) return;
    _cancelled = true;
    if (!_stop.isCompleted) _stop.complete(); // ends a copy waiting on the network
  }

  /// Files not copied, with the reason (the others go on).
  final failed = <String>[];
}

/// Sends the missing files of [runs], file by file. A file that fails (it
/// changed meanwhile, it appeared on the destination) is listed in
/// [SyncProgress.failed] and the others go on.
Future<void> sendRuns(
  Side src,
  String srcDir,
  Side dst,
  String dstDir,
  List<RunInfo> runs,
  SyncProgress pr, {
  void Function()? onProgress,
  void Function(String tmp, bool open)? onTemp,
  Duration stall = const Duration(seconds: 60),
}) async {
  // A job over several sources sets its totals itself, before.
  if (pr.bytesTotal == 0 && pr.filesTotal == 0) {
    pr.filesTotal = runs.fold(0, (a, r) => a + r.toSend.length);
    pr.bytesTotal = runs.fold(0, (a, r) => a + r.bytesToSend);
  }
  for (final r in runs) {
    final made = <String>{};
    if (r.makeDir) {
      await Future.any([dst.mkdirs(p.posix.join(dstDir, r.name)), pr._stop.future]);
      if (pr.cancelled) return;
    }
    for (final f in r.toSend) {
      if (pr.cancelled) return;
      final from = p.posix.join(srcDir, f.rel);
      final to = p.posix.join(dstDir, f.rel);
      final dir = p.posix.dirname(to);
      pr.current = f.rel;
      final base = pr.bytesDone;
      var n = 0;
      // Set once this file is given up (Stop, stall): a write still going
      // on then no longer counts, and is never put in place.
      var abandoned = false;
      Stream<Uint8List> data() async* {
        await for (final c in src.read(from)) {
          if (pr.cancelled || abandoned) throw const _Cancelled();
          n += c.length;
          pr.bytesDone = base + n;
          onProgress?.call();
          yield c;
        }
      }

      // Renamed into place only if the source is still what was compared
      // and read: a file still being written is never kept half.
      Future<void> unchanged() async {
        if (abandoned || pr.cancelled) throw const _Cancelled();
        final now = await src.stat(from);
        if (n != f.size || now == null || now.size != f.size || (f.mtime != null && now.mtime != f.mtime)) {
          throw StateError('changed while it was copied');
        }
      }

      // Stop, or no byte for [stall] (a network gone silent), ends the wait
      // at once; the copy left behind is never put in place unless whole
      // and checked, and its temporary file is known (onTemp).
      final stalled = Completer<void>();
      var last = n;
      var quiet = 0;
      final ticker = Timer.periodic(Duration(milliseconds: stall.inMilliseconds ~/ 4 + 1), (_) {
        if (n != last) {
          last = n;
          quiet = 0;
        } else if (++quiet >= 4 && !stalled.isCompleted) {
          stalled.completeError(StateError('no data for ${stall.inSeconds} s (network?)'));
        }
      });
      try {
        await Future.any([
          () async {
            if (made.add(dir)) await dst.mkdirs(dir);
            await dst.write(to, data(), f.mtime, check: unchanged, onTemp: onTemp);
          }(),
          stalled.future,
          pr._stop.future.then((_) => throw const _Cancelled()),
        ]);
        pr.filesDone++;
      } on _Cancelled {
        return;
      } catch (e) {
        if (pr.cancelled) return;
        pr.failed.add('${f.rel}: ${e is SftpStatusError ? e.message : e is StateError ? e.message : e}');
      } finally {
        abandoned = true; // done or given up: nothing of it counts any more
        ticker.cancel();
      }
      pr.bytesDone = base + f.size;
      onProgress?.call();
    }
    pr.runsDone++;
  }
}

class _Cancelled implements Exception {
  const _Cancelled();
}

/// run2 before run10; otherwise by text.
int naturalCompare(String a, String b) {
  final re = RegExp(r'(\d+)|(\D+)');
  final x = re.allMatches(a).toList(), y = re.allMatches(b).toList();
  for (var i = 0; i < x.length && i < y.length; i++) {
    final s = x[i].group(0)!, t = y[i].group(0)!;
    final c = (x[i].group(1) != null && y[i].group(1) != null) ? BigInt.parse(s).compareTo(BigInt.parse(t)) : s.compareTo(t);
    if (c != 0) return c;
  }
  return x.length.compareTo(y.length);
}

/// The run of a unit: "run1016", "run1016.root", "run1016_coinc.root"; or null.
int? runNumber(String name) {
  final m = RegExp(r'^run(\d+)(?:[._].*)?$', caseSensitive: false).firstMatch(name);
  if (m == null || name.contains('.overwritten-')) return null;
  return int.parse(m.group(1)!);
}

/// One file's check: the same on both sides, different, or not known.
enum Check { same, differs, unknown }

/// Compares the checksums of [files] (paths in their unit, under [srcDir]
/// and [dstDir]) on both computers, one file at a time. Stops on [pr]'s Stop.
Future<Map<String, Check>> verifyFiles(Side src, String srcDir, Side dst, String dstDir, List<String> files, SyncProgress pr, {void Function()? onProgress}) async {
  final out = <String, Check>{};
  for (final rel in files) {
    if (pr.cancelled) break;
    pr.current = 'Checking $rel';
    onProgress?.call();
    // Stop ends the wait at once (the sum of a large file takes minutes).
    Future<String?> sum(Side side, String path) =>
        Future.any([side.checksum(path), pr.stopped.then<String?>((_) => null)]);
    // The copy first: the DAQ's disk is read only for a file that is there.
    final b = await sum(dst, p.posix.join(dstDir, rel));
    final a = b == null || pr.cancelled ? null : await sum(src, p.posix.join(srcDir, rel));
    if (pr.cancelled) break;
    out[rel] = a == null || b == null ? Check.unknown : (a == b ? Check.same : Check.differs);
    pr.filesDone++;
    onProgress?.call();
  }
  pr.current = '';
  return out;
}
