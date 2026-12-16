/// What the app keeps on the device: the host list (a JSON file), passwords
/// and keys (the system keychain), trusted host keys (a known_hosts file),
/// and a few preferences.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'defaults.dart';
import 'model.dart';
import 'shared_list.dart';
import 'ssh.dart';

class KeychainSecrets implements Secrets {
  static const _s = FlutterSecureStorage();

  @override
  Future<String?> password(String id) => _read('pass:$id');
  @override
  Future<void> setPassword(String id, String? v) => _write('pass:$id', v);
  @override
  Future<String?> privateKey(String id) => _read('key:$id');
  Future<void> setPrivateKey(String id, String? v) => _write('key:$id', v);
  @override
  Future<String?> passphrase(String id) => _read('keypass:$id');
  Future<void> setPassphrase(String id, String? v) => _write('keypass:$id', v);

  Future<void> forgetHost(String id) async {
    for (final k in ['pass:$id', 'key:$id', 'keypass:$id']) {
      await _write(k, null);
    }
  }

  Future<void> forgetAllPasswords() async {
    final all = await _s.readAll();
    for (final k in all.keys.where((k) => k.startsWith('pass:'))) {
      await _s.delete(key: k);
    }
  }

  Future<String?> _read(String k) async {
    try {
      return await _s.read(key: k);
    } catch (_) {
      return null; // no keychain (e.g. Linux without a secret service): ask instead
    }
  }

  Future<void> _write(String k, String? v) async {
    try {
      if (v == null || v.isEmpty) {
        await _s.delete(key: k);
      } else {
        await _s.write(key: k, value: v);
      }
    } catch (_) {}
  }
}

class AppStore {
  /// A store in [dir]; [open] is the app's own.
  AppStore.at(this.dir, this.builtInKeys, {List<Host>? hosts}) {
    if (hosts != null) this.hosts = hosts;
  }
  final Directory dir;
  final String builtInKeys;
  final secrets = KeychainSecrets();
  final _changes = StreamController<void>.broadcast();
  Stream<void> get changes => _changes.stream;

  List<Host> hosts = [];
  Map<String, dynamic> prefs = {};

  Map<String, Host> get byId => {for (final h in hosts) h.id: h};
  File get _hostsFile => File(p.join(dir.path, 'hosts.json'));
  File get _prefsFile => File(p.join(dir.path, 'prefs.json'));
  late final knownHosts = KnownHosts(
    File(p.join(dir.path, 'known_hosts')),
    builtIn: builtInKeys,
    fromList: () => [
      for (final h in hosts)
        for (final k in h.hostKeys) '${h.id} $k',
    ].join('\n'),
  );

  ListSource get listSource => ListSource.fromJson(prefs['sharedList']);
  Future<void> setListSource(ListSource s) => setPref('sharedList', s.toJson());
  DateTime? get listUpdated => DateTime.tryParse('${prefs['listUpdated'] ?? ''}');

  /// Follow the shared list [text]; see mergeShared.
  Future<MergeResult> applyShared(String text) async {
    final r = mergeShared(hosts, parseList(text));
    await save();
    await setPref('listUpdated', DateTime.now().toIso8601String());
    return r;
  }

  static Future<AppStore> open() async {
    final dir = await getApplicationSupportDirectory();
    await dir.create(recursive: true);
    final keys = await rootBundle.loadString('assets/known_hosts');
    final s = AppStore.at(dir, keys);
    await s._load();
    return s;
  }

  Future<void> _load() async {
    try {
      final j = jsonDecode(await _hostsFile.readAsString()) as Map<String, dynamic>;
      hosts = [for (final h in j['hosts'] as List) Host.fromJson(Map<String, dynamic>.from(h as Map))];
    } catch (_) {
      hosts = bellottiHosts();
    }
    try {
      prefs = jsonDecode(await _prefsFile.readAsString()) as Map<String, dynamic>;
    } catch (_) {
      prefs = {};
    }
  }

  Future<void> save() async {
    final tmp = File('${_hostsFile.path}.tmp');
    await tmp.writeAsString(
      const JsonEncoder.withIndent('  ').convert({'version': 1, 'hosts': hosts.map((h) => h.toJson()).toList()}),
    );
    await tmp.rename(_hostsFile.path);
    _changes.add(null);
  }

  Future<void> setPref(String key, Object? value) async {
    prefs[key] = value;
    await _prefsFile.writeAsString(jsonEncode(prefs));
  }

  Future<void> upsert(Host h) async {
    final i = hosts.indexWhere((x) => x.id == h.id);
    if (i < 0) {
      hosts.add(h);
    } else {
      hosts[i] = h;
    }
    await save();
  }

  Future<void> remove(Host h) async {
    hosts.removeWhere((x) => x.id == h.id);
    for (final x in hosts) {
      if (x.jump == h.id) x.jump = null;
    }
    await secrets.forgetHost(h.id);
    await save();
  }

  String freeId(String name) {
    final base = slug(name);
    var id = base;
    var n = 2;
    while (hosts.any((h) => h.id == id)) {
      id = '$base-${n++}';
    }
    return id;
  }

  /// The host list without any secret, to give to a colleague.
  String exportJson() =>
      const JsonEncoder.withIndent('  ').convert({'version': 1, 'hosts': hosts.map((h) => h.toJson()).toList()});

  /// Adds hosts from an exported list; hosts with the same id are replaced
  /// (the user names already typed here are kept when the file has none).
  Future<int> importJson(String text) async {
    final j = jsonDecode(text) as Map<String, dynamic>;
    final incoming = [for (final h in j['hosts'] as List) Host.fromJson(Map<String, dynamic>.from(h as Map))];
    for (final h in incoming) {
      h.shared = false;
      final old = byId[h.id];
      if (old != null && h.username.isEmpty) h.username = old.username;
      final i = hosts.indexWhere((x) => x.id == h.id);
      if (i < 0) {
        hosts.add(h);
      } else {
        hosts[i] = h;
      }
    }
    await save();
    return incoming.length;
  }

  /// Where downloads go when the platform has no folder picker worth using.
  static Future<Directory> mobileDownloads() async {
    Directory base;
    if (Platform.isAndroid) {
      base = await getExternalStorageDirectory() ?? await getApplicationDocumentsDirectory();
    } else {
      base = await getApplicationDocumentsDirectory(); // iOS: shown in the Files app
    }
    final d = Directory(p.join(base.path, 'Downloads'));
    await d.create(recursive: true);
    return d;
  }
}

bool get isMobile => Platform.isAndroid || Platform.isIOS;
