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
import 'ssh.dart';

class KeychainSecrets implements Secrets {
  // macOS: the classic keychain. The data-protection one needs a signed
  // keychain-access-groups entitlement, without which every write fails.
  static const _s = FlutterSecureStorage(mOptions: MacOsOptions(usesDataProtectionKeychain: false));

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

  /// The person's WebDAQ API token for this host's WebDAQ.
  Future<String?> webdaqToken(String id) => _read('webdaq:$id');
  Future<void> setWebdaqToken(String id, String? v) => _write('webdaq:$id', v);

  Future<void> forgetHost(String id) async {
    for (final k in ['pass:$id', 'key:$id', 'keypass:$id', 'webdaq:$id']) {
      await _write(k, null);
    }
  }

  Future<void> forgetAllPasswords() async {
    try {
      final all = await _s.readAll();
      for (final k in all.keys.where((k) => k.startsWith('pass:'))) {
        await _s.delete(key: k);
      }
    } catch (_) {}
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
  late final knownHosts = KnownHosts(File(p.join(dir.path, 'known_hosts')), builtIn: builtInKeys);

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
    } on FileSystemException {
      hosts = []; // none yet (a first start)
    } catch (_) {
      hosts = [];
      // Damaged: kept aside, so the computers added here can be recovered.
      try {
        await _hostsFile.rename('${_hostsFile.path}.damaged-${DateTime.now().millisecondsSinceEpoch}');
      } catch (_) {}
    }
    if (syncBuiltIn(hosts, bellottiHosts())) await save();
    try {
      prefs = jsonDecode(await _prefsFile.readAsString()) as Map<String, dynamic>;
    } catch (_) {
      prefs = {};
    }
  }

  Future<void> _saving = Future.value();

  /// Writes the list (one save at a time; each writes the latest list).
  Future<void> save() => _saving = _saving.catchError((_) {}).then((_) async {
    final tmp = File('${_hostsFile.path}.tmp');
    await tmp.writeAsString(
      const JsonEncoder.withIndent('  ').convert({'version': 1, 'hosts': hosts.map((h) => h.toJson()).toList()}),
    );
    await tmp.rename(_hostsFile.path);
    _changes.add(null);
  });

  /// Writes the preferences (with the syncs) as the host list: one write at
  /// a time, through a temporary file, so a crash never leaves half a file.
  Future<void> setPref(String key, Object? value) {
    prefs[key] = value;
    return _saving = _saving.catchError((_) {}).then((_) async {
      final tmp = File('${_prefsFile.path}.tmp');
      await tmp.writeAsString(jsonEncode(prefs));
      await tmp.rename(_prefsFile.path);
    });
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

  /// A computer reached through [h] keeps its jump, so connecting to it says
  /// that the jump is gone instead of trying its private address directly.
  Future<void> remove(Host h) async {
    hosts.removeWhere((x) => x.id == h.id);
    await secrets.forgetHost(h.id);
    await knownHosts.forget(h.id); // the same name added again is a new computer
    await save();
  }

  /// An id for a computer added here. "my-" keeps it apart from the ids of
  /// built-in computers, present and future (so their saved passwords and
  /// keys are never offered to a different computer).
  String freeId(String name) {
    final base = 'my-${slug(name)}';
    var id = base;
    var n = 2;
    while (hosts.any((h) => h.id == id)) {
      id = '$base-${n++}';
    }
    return id;
  }

  /// The folder the file browser was in last on [hostId], or null.
  String? lastPath(String hostId) => (prefs['lastPath'] as Map?)?[hostId] as String?;
  Future<void> setLastPath(String hostId, String path) =>
      setPref('lastPath', {...?(prefs['lastPath'] as Map?)?.cast<String, dynamic>(), hostId: path});

  /// Folders saved with the star in the file browser, by host (buttons on its card).
  List<String> places(String hostId) => [for (final x in ((prefs['places'] as Map?)?[hostId] as List? ?? const [])) '$x'];
  Future<void> setPlaces(String hostId, List<String> paths) async {
    await setPref('places', {...?(prefs['places'] as Map?)?.cast<String, dynamic>(), hostId: paths});
    _changes.add(null);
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
