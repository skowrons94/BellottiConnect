/// The shared host list: one JSON file, on a computer reached over SSH or at
/// a web address, that every copy of the app follows. When the computers
/// change, one person updates the file ("Publish") and everyone's list
/// follows the next time they connect to that computer, or with "Update".
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dartssh2/dartssh2.dart';
import 'package:path/path.dart' as p;

import 'model.dart';
import 'ssh.dart';

/// Where the shared list is: [host] + [path] (SFTP) or [url] (HTTPS).
class ListSource {
  ListSource({this.host = '', this.path = '', this.url = ''});
  final String host, path, url;

  bool get isSet => url.isNotEmpty || (host.isNotEmpty && path.isNotEmpty);
  bool get canPublish => url.isEmpty && isSet;
  String describe(Map<String, Host> hosts) => url.isNotEmpty ? url : '${hosts[host]?.name ?? host}: $path';

  Map<String, dynamic> toJson() => {'host': host, 'path': path, 'url': url};
  factory ListSource.fromJson(Object? j) {
    final m = j is Map ? j : const {};
    return ListSource(host: '${m['host'] ?? ''}', path: '${m['path'] ?? ''}', url: '${m['url'] ?? ''}');
  }
}

class MergeResult {
  int added = 0, changed = 0, removed = 0;
  bool get nothing => added + changed + removed == 0;
  @override
  String toString() => nothing
      ? 'The list is up to date.'
      : [
          if (added > 0) '$added added',
          if (changed > 0) '$changed changed',
          if (removed > 0) '$removed removed',
        ].join(', ');
}

/// The hosts of a list file.
List<Host> parseList(String text) {
  final j = jsonDecode(text);
  if (j is! Map || j['hosts'] is! List) throw const FormatException('not a host list');
  return [for (final h in j['hosts'] as List) Host.fromJson(Map<String, dynamic>.from(h as Map))];
}

/// Merges a shared list into [local] (changed in place): its hosts replace
/// the ones with the same id (keeping the user name typed here), and hosts
/// that came from the list and are no longer in it go. Hosts added on this
/// device stay.
MergeResult mergeShared(List<Host> local, List<Host> incoming) {
  final r = MergeResult();
  final ids = {for (final h in incoming) h.id};
  final before = {for (final h in local) h.id: h};
  final removed = local.where((h) => h.shared && !ids.contains(h.id)).toList();
  r.removed = removed.length;
  local.removeWhere(removed.contains);
  for (final h in incoming) {
    h.shared = true;
    final old = before[h.id];
    // A personal user name typed here stays; a shared account follows the list.
    if (old != null && old.username.isNotEmpty && !(h.sharedAccount && h.username.isNotEmpty)) {
      h.username = old.username;
    }
    final i = local.indexWhere((x) => x.id == h.id);
    if (i < 0) {
      local.add(h);
      r.added++;
    } else {
      if (jsonEncode(local[i].toJson()) != jsonEncode(h.toJson())) r.changed++;
      local[i] = h;
    }
  }
  final present = {for (final h in local) h.id};
  for (final h in local) {
    if (h.jump != null && !present.contains(h.jump)) h.jump = null;
  }
  return r;
}

/// The list file for [hosts], with the host keys this device trusts.
/// Only shared accounts keep their user name.
Future<String> buildList(List<Host> hosts, KnownHosts known) async {
  final out = <Map<String, dynamic>>[];
  for (final h in hosts) {
    final c = h.copy()
      ..shared = false
      ..hostKeys = await known.keysOf(h.id);
    if (!c.sharedAccount) c.username = '';
    out.add(c.toJson()..remove('shared'));
  }
  return const JsonEncoder.withIndent('  ')
      .convert({'version': 1, 'updated': DateTime.now().toUtc().toIso8601String(), 'hosts': out});
}

Future<String> fetchList(ListSource src, Connections connections, Map<String, Host> hosts) async {
  if (src.url.isNotEmpty) {
    final http = HttpClient()..connectionTimeout = const Duration(seconds: 15);
    try {
      final res = await (await http.getUrl(Uri.parse(src.url))).close();
      if (res.statusCode != 200) throw ConnectError('${src.url}: HTTP ${res.statusCode}');
      return await res.transform(utf8.decoder).join();
    } finally {
      http.close();
    }
  }
  final host = hosts[src.host];
  if (host == null) throw ConnectError('The shared list is on "${src.host}", which is not in the list.');
  final sftp = await (await connections.client(host)).sftp();
  try {
    final f = await sftp.open(await _absolute(sftp, src.path));
    try {
      return utf8.decode(await f.readBytes());
    } finally {
      await f.close();
    }
  } on SftpStatusError catch (e) {
    throw ConnectError('${host.name}: ${src.path}: ${e.message}');
  } finally {
    await sftp.close();
  }
}

/// Writes the list file (to a temporary name, then renamed over the old
/// one, so a reader never sees half a file).
Future<void> publishList(ListSource src, Connections connections, Map<String, Host> hosts, String text) async {
  final host = hosts[src.host];
  if (host == null) throw ConnectError('The shared list is on "${src.host}", which is not in the list.');
  final sftp = await (await connections.client(host)).sftp();
  try {
    final path = await _absolute(sftp, src.path);
    final tmp = '$path.new';
    final f = await sftp.open(tmp, mode: SftpFileOpenMode.create | SftpFileOpenMode.truncate | SftpFileOpenMode.write);
    try {
      await f.writeBytes(Uint8List.fromList(utf8.encode(text)));
    } finally {
      await f.close();
    }
    try {
      await sftp.remove(path);
    } catch (_) {}
    await sftp.rename(tmp, path);
  } on SftpStatusError catch (e) {
    throw ConnectError('${host.name}: ${src.path}: ${e.message}');
  } finally {
    await sftp.close();
  }
}

Future<String> _absolute(SftpClient sftp, String path) async {
  var t = path.trim();
  if (t.startsWith('/')) return t;
  if (t.startsWith('~/')) t = t.substring(2);
  return p.posix.join(await sftp.absolute('.'), t);
}
