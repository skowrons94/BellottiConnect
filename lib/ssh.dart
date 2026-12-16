/// SSH connections through jump hosts, and local port forwards over them.
///
/// Pure Dart (no Flutter), so it can be tested from the command line. The
/// app gives it the host list, the stored secrets, a known_hosts file and a
/// [Prompter] that asks the person in front of the screen.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dartssh2/dartssh2.dart';

import 'model.dart';

/// Passwords and keys, kept by the app in the system keychain.
abstract class Secrets {
  Future<String?> password(String hostId);
  Future<void> setPassword(String hostId, String? password);
  Future<String?> privateKey(String hostId);
  Future<String?> passphrase(String hostId);
}

/// Questions only the person can answer.
abstract class Prompter {
  /// The password for [host]; null cancels. [retry] after a refused one.
  Future<({String password, bool remember})?> askPassword(Host host, {required bool retry});

  /// A host seen for the first time: trust this key?
  Future<bool> trustNewHostKey(Host host, String type, String fingerprint);
}

/// Errors worded for the person, not for a programmer.
class ConnectError implements Exception {
  ConnectError(this.message);
  final String message;
  @override
  String toString() => message;
}

/// The host keys this device trusts, in OpenSSH known_hosts format, keyed by
/// host id (like HostKeyAlias), so two networks with the same private
/// addresses never mix up.
class KnownHosts {
  KnownHosts(this.file, {this.builtIn = '', this.fromList});
  final File file;

  /// Keys shipped with the app (the Bellotti hosts).
  final String builtIn;

  /// Keys the host list carries, as known_hosts lines.
  final String Function()? fromList;

  Future<String> _text() async {
    final own = await file.exists() ? await file.readAsString() : '';
    return '$builtIn\n${fromList?.call() ?? ''}\n$own';
  }

  Future<SSHKnownHosts> load() async => SSHKnownHosts.parse(await _text());

  /// The keys trusted for [alias], as "type base64", to pass on in a list.
  Future<List<String>> keysOf(String alias) async {
    final keys = <String>{};
    for (final line in (await _text()).split('\n')) {
      final f = line.trim().split(RegExp(r'\s+'));
      if (f.length >= 3 && f[0].split(',').contains(alias)) keys.add('${f[1]} ${f[2]}');
    }
    return keys.toList();
  }

  Future<void> add(String alias, Uint8List key) async {
    await file.parent.create(recursive: true);
    await file.writeAsString('${SSHKnownHosts.line(alias, key)}\n', mode: FileMode.append);
  }

  /// Forget the keys of one host (after it was reinstalled).
  Future<void> forget(String alias) async {
    if (!await file.exists()) return;
    final lines = (await file.readAsLines()).where((l) => l.split(' ').first != alias);
    await file.writeAsString(lines.isEmpty ? '' : '${lines.join('\n')}\n');
  }
}

class Connections {
  Connections({
    required this.hosts,
    required this.secrets,
    required this.knownHosts,
    required this.prompter,
    this.connectTimeout = const Duration(seconds: 15),
  });

  /// The current host list, by id.
  final Map<String, Host> Function() hosts;
  final Secrets secrets;
  final KnownHosts knownHosts;
  final Prompter prompter;
  final Duration connectTimeout;

  final _clients = <String, SSHClient>{};
  final _pending = <String, Future<SSHClient>>{};
  final _changes = StreamController<void>.broadcast();

  /// Fires whenever a connection opens or closes.
  Stream<void> get changes => _changes.stream;

  bool isConnected(String hostId) => _clients[hostId]?.isClosed == false;

  /// A logged-in client for [target], connecting its jump hosts first.
  Future<SSHClient> client(Host target) async {
    final chain = route(target, hosts());
    SSHClient? via;
    for (final h in chain) {
      via = await _one(h, via);
    }
    return via!;
  }

  Future<SSHClient> _one(Host h, SSHClient? via) {
    final open = _clients[h.id];
    if (open != null && !open.isClosed) return Future.value(open);
    // A block, not an arrow: remove() returns this very future, and
    // whenComplete would wait for it, i.e. for itself.
    return _pending[h.id] ??= _open(h, via).whenComplete(() {
      _pending.remove(h.id);
    });
  }

  Future<SSHClient> _open(Host h, SSHClient? via) async {
    if (h.username.trim().isEmpty) {
      throw ConnectError('${h.name}: no user name. Edit the host and enter yours.');
    }
    final SSHSocket socket;
    try {
      socket = via == null
          ? await SSHSocket.connect(h.hostname, h.port, timeout: connectTimeout)
          : await via.forwardLocal(h.hostname, h.port).timeout(connectTimeout);
    } on TimeoutException {
      throw ConnectError('${h.name} (${h.hostname}) does not answer.${via == null ? _vpnHint(h) : ''}');
    } on SocketException catch (e) {
      throw ConnectError(
        'Cannot reach ${h.name} (${h.hostname}): ${e.osError?.message ?? e.message}.'
        '${via == null ? _vpnHint(h) : ''}',
      );
    } catch (e) {
      throw ConnectError('Cannot reach ${h.name} (${h.hostname}) from the host before it: $e');
    }

    final known = await knownHosts.load();
    final identities = <SSHKeyPair>[];
    final pem = await secrets.privateKey(h.id);
    if (pem != null && pem.trim().isNotEmpty) {
      try {
        identities.addAll(SSHKeyPair.fromPem(pem, await secrets.passphrase(h.id)));
      } catch (e) {
        socket.destroy();
        throw ConnectError('${h.name}: the private key cannot be read ($e). Check it and its passphrase.');
      }
    }

    String? hostKeyProblem;
    var tries = 0;
    String? toRemember;
    final stored = await secrets.password(h.id);

    Future<String?> nextPassword() async {
      tries++;
      if (tries == 1 && stored != null && stored.isNotEmpty) return stored;
      final answer = await prompter.askPassword(h, retry: tries > 1);
      if (answer == null) return null;
      toRemember = answer.remember ? answer.password : null;
      return answer.password;
    }

    final client = SSHClient(
      socket,
      username: h.username.trim(),
      identities: identities,
      algorithms: SSHAlgorithms(hostkey: known.hostKeyAlgorithms(h.id)),
      onVerifyHostKeyBlob: (type, fingerprint, key) async {
        switch (known.verify(h.id, key)) {
          case SSHKnownHostStatus.known:
            return true;
          case SSHKnownHostStatus.changed:
          case SSHKnownHostStatus.revoked:
            hostKeyProblem =
                '${h.name}: its host key has CHANGED. This happens after a reinstall, '
                'or if someone is intercepting the connection. Ask the network admin; if it is '
                'expected, use "Forget host key" in the host\'s menu.';
            return false;
          case SSHKnownHostStatus.unknown:
            final fp = utf8.decode(fingerprint, allowMalformed: true);
            if (!await prompter.trustNewHostKey(h, type, fp)) {
              hostKeyProblem = '${h.name}: host key not accepted.';
              return false;
            }
            await knownHosts.add(h.id, key);
            return true;
        }
      },
      onPasswordRequest: nextPassword,
      onUserInfoRequest: (request) async {
        if (request.prompts.isEmpty) return [];
        final answers = <String>[];
        for (final p in request.prompts) {
          if (p.promptText.toLowerCase().contains('password') || !p.echo) {
            final pw = await nextPassword();
            if (pw == null) return null;
            answers.add(pw);
          } else {
            answers.add(h.username);
          }
        }
        return answers;
      },
      maxPasswordAttempts: 3,
      maxKeyboardInteractiveAttempts: 3,
      keepAliveInterval: const Duration(seconds: 20),
    );

    try {
      await client.authenticated.timeout(const Duration(minutes: 3));
    } catch (e) {
      client.close();
      if (hostKeyProblem != null) throw ConnectError(hostKeyProblem!);
      if (e is SSHAuthError) {
        throw ConnectError('${h.name}: login refused for ${h.username}. Check the user name and password.');
      }
      if (e is TimeoutException) throw ConnectError('${h.name}: the login took too long.');
      throw ConnectError('${h.name}: $e');
    }
    if (toRemember != null) await secrets.setPassword(h.id, toRemember);
    _clients[h.id] = client;
    _changes.add(null);
    client.done.whenComplete(() {
      if (identical(_clients[h.id], client)) _clients.remove(h.id);
      _changes.add(null);
    }).ignore();
    return client;
  }

  String _vpnHint(Host h) => h.notes.isNotEmpty ? ' ${h.notes}' : ' Are you on the right network or VPN?';

  /// Close [hostId] and everything reached through it.
  void disconnect(String hostId) {
    final all = hosts();
    for (final h in all.values) {
      if (h.id == hostId) continue;
      try {
        if (route(h, all).any((c) => c.id == hostId)) _clients.remove(h.id)?.close();
      } catch (_) {}
    }
    _clients.remove(hostId)?.close();
    _changes.add(null);
  }

  void disconnectAll() {
    for (final c in _clients.values) {
      c.close();
    }
    _clients.clear();
    _changes.add(null);
  }
}

/// A local port that leads to [forward] on [host].
class Tunnel {
  Tunnel(this.host, this.forward, this._pf, this.note);
  final Host host;
  final Forward forward;
  final SSHPortForward _pf;

  /// Set when the wanted local port was busy and another was used.
  final String? note;
  int get localPort => _pf.port;
  String get url => forward.url.isEmpty ? '' : forward.urlFor(localPort);
  Future<void> close() => _pf.close();
}

class Tunnels {
  Tunnels(this.connections);
  final Connections connections;
  final _open = <String, Tunnel>{};
  final _changes = StreamController<void>.broadcast();
  Stream<void> get changes => _changes.stream;

  static String key(Host h, Forward f) => '${h.id}|${f.label}|${f.remoteHost}:${f.remotePort}';
  Tunnel? find(Host h, Forward f) => _open[key(h, f)];
  List<Tunnel> get all => _open.values.toList();

  Future<Tunnel> start(Host host, Forward f) async {
    final existing = find(host, f);
    if (existing != null) return existing;
    final client = await connections.client(host);
    SSHPortForward pf;
    String? note;
    try {
      pf = await client.forwardLocalPort(f.remoteHost, f.remotePort, bindPort: f.localPort == 0 ? null : f.localPort);
    } on SocketException {
      if (f.localPort == 0) rethrow;
      // Something on this device already uses the port: take any free one.
      pf = await client.forwardLocalPort(f.remoteHost, f.remotePort);
      note = 'Port ${f.localPort} is busy on this device; using ${pf.port}.';
    }
    final t = Tunnel(host, f, pf, note);
    final k = key(host, f);
    _open[k] = t;
    _changes.add(null);
    Future.any([pf.done, client.done]).whenComplete(() {
      if (identical(_open[k], t)) {
        _open.remove(k);
        pf.close();
        _changes.add(null);
      }
    }).ignore();
    return t;
  }

  Future<void> stop(Host host, Forward f) async {
    final t = _open.remove(key(host, f));
    _changes.add(null);
    await t?.close();
  }

  Future<void> stopAll() async {
    final all = _open.values.toList();
    _open.clear();
    _changes.add(null);
    for (final t in all) {
      await t.close();
    }
  }
}
