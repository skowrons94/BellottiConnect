/// File and folder copies over SFTP, with progress. Pure Dart.
///
/// A download skips files that are already here with the same size and
/// not older, so downloading a run folder again only fetches what is new. Files
/// are written under a temporary name and renamed when complete, on both
/// sides, so a cut transfer never leaves half a file under the real name.
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:dartssh2/dartssh2.dart';
import 'package:path/path.dart' as p;

enum TransferState { running, done, failed, cancelled }

class Transfer {
  Transfer(this.title, {required this.upload});
  final String title;
  final bool upload;
  TransferState state = TransferState.running;
  int bytesDone = 0;
  int bytesTotal = 0;
  int filesDone = 0;
  int filesTotal = 0;
  int filesSkipped = 0;

  /// Uploads not made because a file of that name is there (kept).
  final skippedNames = <String>[];
  String current = '';

  /// Download: the file or folder made here, and the one it copies.
  String localPath = '';
  String remote = '';
  String? error;
  final DateTime started = DateTime.now();
  bool _cancel = false;
  void cancel() => _cancel = true;

  double? get fraction => bytesTotal > 0 ? bytesDone / bytesTotal : null;
}

class Transfers {
  final list = <Transfer>[];
  final _changes = StreamController<void>.broadcast();
  Stream<void> get changes => _changes.stream;
  DateTime _lastTick = DateTime.fromMillisecondsSinceEpoch(0);

  void _tick({bool force = false}) {
    final now = DateTime.now();
    if (force || now.difference(_lastTick).inMilliseconds > 150) {
      _lastTick = now;
      _changes.add(null);
    }
  }

  void clearFinished() {
    list.removeWhere((t) => t.state != TransferState.running);
    _tick(force: true);
  }

  /// Copy [remote] (a file or a folder) into the local folder [intoDir].
  /// The same copy already running is returned, not started twice.
  Transfer download(SftpClient sftp, String remote, String intoDir) {
    final target = p.join(intoDir, localName(p.posix.basename(remote)));
    for (final r in list) {
      if (!r.upload && r.state == TransferState.running && r.localPath == target && r.remote == remote) return r;
    }
    final t = Transfer(p.posix.basename(remote), upload: false)
      ..localPath = target
      ..remote = remote;
    list.insert(0, t);
    _run(t, () async {
      final plan = <(String, String, int, int?)>[];
      await _planDownload(sftp, remote, target, plan, t);
      _apart(plan);
      t.filesTotal = plan.length;
      t.bytesTotal = plan.fold(0, (s, e) => s + e.$3);
      for (final (src, dst, size, mtime) in plan) {
        if (t._cancel) return;
        final f = File(dst);
        if (await f.exists() &&
            await f.length() == size &&
            (mtime == null || _sameTime(await f.lastModified(), mtime))) {
          t.filesSkipped++;
          t.filesDone++;
          t.bytesDone += size;
          _tick();
          continue;
        }
        t.current = src;
        await f.parent.create(recursive: true);
        final file = await sftp.open(src);
        final part = File(_temp(dst));
        final sink = part.openWrite();
        final base = t.bytesDone;
        try {
          try {
            await for (final chunk in file.read(
              onProgress: (n) {
                t.bytesDone = base + n;
                _tick();
              },
            )) {
              if (t._cancel) break;
              sink.add(chunk);
            }
          } finally {
            await sink.close();
            await file.close();
          }
          if (t._cancel) return;
          if (await f.exists()) await f.delete();
          await part.rename(dst);
        } finally {
          if (await part.exists()) await part.delete(); // cut, cancelled or failed
        }
        if (t._cancel) return;
        if (mtime != null) {
          try {
            await f.setLastModified(DateTime.fromMillisecondsSinceEpoch(mtime * 1000));
          } catch (_) {}
        }
        t.bytesDone = base + size;
        t.filesDone++;
        _tick();
      }
    });
    return t;
  }

  Future<void> _planDownload(
    SftpClient sftp,
    String remote,
    String local,
    List<(String, String, int, int?)> plan,
    Transfer t,
  ) async {
    final attrs = await sftp.stat(remote);
    if (!attrs.isDirectory) {
      plan.add((remote, local, attrs.size ?? 0, attrs.modifyTime));
      return;
    }
    t.current = remote;
    _tick();
    for (final e in await sftp.listdir(remote)) {
      if (t._cancel) return;
      if (e.filename == '.' || e.filename == '..') continue;
      final src = p.posix.join(remote, e.filename);
      final dst = p.join(local, localName(e.filename));
      if (e.attr.isDirectory) {
        await _planDownload(sftp, src, dst, plan, t);
      } else if (e.attr.isSymbolicLink) {
        try {
          final target = await sftp.stat(src);
          if (target.isDirectory) continue; // a link to a folder: not followed
          plan.add((src, dst, target.size ?? 0, target.modifyTime));
        } catch (_) {}
      } else {
        plan.add((src, dst, e.attr.size ?? 0, e.attr.modifyTime));
      }
    }
    await Directory(local).create(recursive: true);
  }

  /// Copy local files or folders into the remote folder [intoDir].
  Transfer upload(SftpClient sftp, List<String> locals, String intoDir) {
    final title = locals.length == 1 ? p.basename(locals.first) : '${locals.length} items';
    final t = Transfer(title, upload: true);
    list.insert(0, t);
    _run(t, () async {
      final plan = <(String, String, int)>[];
      for (final l in locals) {
        await _planUpload(l, p.posix.join(intoDir, p.basename(l)), plan);
      }
      t.filesTotal = plan.length;
      t.bytesTotal = plan.fold(0, (s, e) => s + e.$3);
      final made = <String>{};
      for (final (src, dst, size) in plan) {
        if (t._cancel) return;
        final dir = p.posix.dirname(dst);
        if (made.add(dir)) await _mkdirs(sftp, dir);
        t.current = src;
        final tmp = _temp(dst);
        final file = await sftp.open(
          tmp,
          mode: SftpFileOpenMode.create | SftpFileOpenMode.truncate | SftpFileOpenMode.write,
        );
        final base = t.bytesDone;
        try {
          final stream = File(src)
              .openRead()
              .map((c) => c is Uint8List ? c : Uint8List.fromList(c))
              .takeWhile((_) => !t._cancel);
          await file
              .write(
                stream,
                onProgress: (n) {
                  t.bytesDone = base + n;
                  _tick();
                },
              )
              .done;
        } finally {
          await file.close();
        }
        try {
          if (t._cancel) return;
          // Never over a file there: an upload adds, it does not replace.
          var there = true;
          try {
            await sftp.stat(dst);
          } on SftpStatusError catch (e) {
            // Only "no such file" is absent; any other error stops here.
            if (e.code != SftpStatusCode.noSuchFile) rethrow;
            there = false;
          }
          if (there) {
            t.filesSkipped++;
            t.skippedNames.add(p.posix.basename(dst));
          } else {
            await sftp.rename(tmp, dst);
          }
        } finally {
          try {
            await sftp.remove(tmp); // fails when it was renamed, as it should
          } catch (_) {}
        }
        if (t._cancel) return;
        t.bytesDone = base + size;
        t.filesDone++;
        _tick();
      }
    });
    return t;
  }

  Future<void> _planUpload(String local, String remote, List<(String, String, int)> plan) async {
    final type = await FileSystemEntity.type(local);
    if (type == FileSystemEntityType.directory) {
      await for (final e in Directory(local).list(recursive: true, followLinks: false)) {
        if (e is File) {
          final rel = p.split(p.relative(e.path, from: local));
          plan.add((e.path, p.posix.joinAll([remote, ...rel]), await e.length()));
        }
      }
    } else if (type == FileSystemEntityType.file) {
      plan.add((local, remote, await File(local).length()));
    }
  }

  Future<void> _mkdirs(SftpClient sftp, String dir) async {
    final parts = p.posix.split(dir);
    var path = '';
    for (final part in parts) {
      path = path.isEmpty ? part : p.posix.join(path, part);
      try {
        await sftp.stat(path);
      } catch (_) {
        await sftp.mkdir(path);
      }
    }
  }

  /// A hidden, recognisable name (as the syncs' temporary files).
  static String _temp(String path) {
    final base = path.split(RegExp(r'[/\\]')).last;
    final dir = path.substring(0, path.length - base.length);
    return '$dir.bc-${base.length > 180 ? base.substring(0, 180) : base}.${DateTime.now().microsecondsSinceEpoch}.part';
  }

  /// The copy here has the remote file's time (set after each download;
  /// SFTP times have whole seconds).
  static bool _sameTime(DateTime local, int remoteSeconds) =>
      (local.millisecondsSinceEpoch ~/ 1000 - remoteSeconds).abs() <= 1;

  /// Two remote names that are one file here (Run1 and run1 where case does
  /// not count, "a:b" and "a_b" on Windows): the later gets " (2)".
  static void _apart(List<(String, String, int, int?)> plan) {
    final seen = <String>{};
    for (var i = 0; i < plan.length; i++) {
      var (src, dst, size, mtime) = plan[i];
      final ext = p.extension(dst), stem = dst.substring(0, dst.length - ext.length);
      for (var n = 2; !seen.add(dst.toLowerCase()); n++) {
        dst = '$stem ($n)$ext';
      }
      plan[i] = (src, dst, size, mtime);
    }
  }

  void _run(Transfer t, Future<void> Function() body) {
    _tick(force: true);
    body()
        .then(
          (_) {
            t.state = t._cancel ? TransferState.cancelled : TransferState.done;
          },
          onError: (Object e) {
            t.state = TransferState.failed;
            t.error = e is SftpStatusError ? e.message : '$e';
          },
        )
        .whenComplete(() {
          t.current = '';
          _tick(force: true);
        });
  }
}

String humanBytes(num n) {
  const units = ['B', 'kB', 'MB', 'GB', 'TB'];
  var v = n.toDouble();
  var i = 0;
  while (v >= 1000 && i < units.length - 1) {
    v /= 1000;
    i++;
  }
  return i == 0 ? '${v.toInt()} B' : '${v.toStringAsFixed(v < 10 ? 1 : 0)} ${units[i]}';
}

/// A remote name that is valid here: on Windows, characters it forbids
/// become "_" (a ":" would otherwise write into a hidden stream of another
/// file, and a "\\" would make folders), as do trailing dots and spaces, and
/// device names (CON, NUL, COM1, ... also with an extension) get a "_".
String localName(String name, {bool? windows}) {
  if (!(windows ?? Platform.isWindows)) return name;
  var n = name.replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1f]'), '_');
  n = n.replaceAll(RegExp(r'[. ]+$'), '_');
  if (n.isEmpty || n == '..') return '_';
  if (RegExp(r'^(con|prn|aux|nul|com[0-9]|lpt[0-9])(\.|$)', caseSensitive: false).hasMatch(n)) n = '_$n';
  return n;
}
