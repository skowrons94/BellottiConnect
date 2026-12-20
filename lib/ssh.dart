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
  /// [prompt]: the server's own question (e.g. a one-time code), which is
  /// never remembered.
  Future<({String password, bool remember})?> askPassword(Host host, {required bool retry, String? prompt});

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
  KnownHosts(this.file, {this.builtIn = ''});
  final File file;

  /// Keys shipped with the app (the Bellotti hosts).
  final String builtIn;

  /// Built-in keys set aside on this device (a reinstalled computer): its
  /// new key is then asked for, as for any new computer.
  File get _dropped => File('${file.path}.dropped');
  Future<Set<String>> _droppedAliases() async =>
      await _dropped.exists() ? (await _dropped.readAsLines()).map((l) => l.trim()).where((l) => l.isNotEmpty).toSet() : <String>{};

  Future<SSHKnownHosts> load() async {
    final own = await file.exists() ? await file.readAsString() : '';
    final dropped = await _droppedAliases();
    final shipped = builtIn.split('\n').where((l) => !l.trim().split(RegExp(r'\s+')).first.split(',').any(dropped.contains));
    return SSHKnownHosts.parse('${shipped.join('\n')}\n$own');
  }

  bool isBuiltIn(String alias) =>
      builtIn.split('\n').any((l) => l.trim().split(RegExp(r'\s+')).first.split(',').contains(alias));

  Future<void> add(String alias, Uint8List key) async {
    await file.parent.create(recursive: true);
    await file.writeAsString('${SSHKnownHosts.line(alias, key)}\n', mode: FileMode.append);
  }

  /// Forget the keys of one host (after it was reinstalled), the shipped one too.
  Future<void> forget(String alias) async {
    if (await file.exists()) {
      final lines = (await file.readAsLines()).where((l) => l.split(' ').first != alias);
      await file.writeAsString(lines.isEmpty ? '' : '${lines.join('\n')}\n');
    }
    if (isBuiltIn(alias) && !(await _droppedAliases()).contains(alias)) {
      await file.parent.create(recursive: true);
      await _dropped.writeAsString('$alias\n', mode: FileMode.append);
    }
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
  final _sftp = Expando<Future<SftpClient>>();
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

  /// One SFTP session per connection, shared by the file browser and the
  /// transfers (each session is a channel; servers allow about ten).
  Future<SftpClient> sftp(Host target) async {
    final c = await client(target);
    final f = _sftp[c] ??= c.sftp();
    try {
      return await f;
    } catch (_) {
      if (identical(_sftp[c], f)) _sftp[c] = null; // the next call opens a new one
      rethrow;
    }
  }

  /// Forget the SFTP session of [target]'s connection (after it broke).
  void dropSftp(Host target) {
    final c = _clients[target.id];
    if (c != null) _sftp[c] = null;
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

    final SSHKnownHosts known;
    try {
      known = await knownHosts.load();
    } catch (e) {
      socket.destroy();
      throw ConnectError('The trusted host keys cannot be read: $e');
    }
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
    var cancelled = false;
    var storedRefused = false;
    String? toRemember;
    final stored = await secrets.password(h.id);

    Future<String?> nextPassword() async {
      if (cancelled) return null;
      tries++;
      if (tries == 1 && stored != null && stored.isNotEmpty) return stored;
      // Asked again after the saved one was sent: the server refused it.
      if (tries == 2 && stored != null && stored.isNotEmpty) storedRefused = true;
      final answer = await prompter.askPassword(h, retry: tries > 1);
      if (answer == null) {
        cancelled = true;
        return null;
      }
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
                '${h.name}: its host key has CHANGED. This happens after a reinstall, or if someone '
                'is intercepting the connection. Do not log in; ask its admin. Only if it was reinstalled: '
                '"Forget host key" in its menu.';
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
          String? a;
          // The account password (also "Passwort"), not a one-time password
          // or a verification code, which are asked as they are and not saved.
          final q = p.promptText.toLowerCase();
          final isPassword =
              !p.echo && q.contains('passw') && !RegExp(r'one.time|otp|oath|token|code|verification').hasMatch(q);
          if (isPassword) {
            a = await nextPassword();
          } else if (!cancelled) {
            // Another question (a one-time code): asked as it is, never saved.
            a = (await prompter.askPassword(h, retry: false, prompt: p.promptText.trim()))?.password;
            if (a == null) cancelled = true;
          }
          if (a == null) return null;
          answers.add(a);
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
      if (storedRefused) await secrets.setPassword(h.id, null);
      if (e is SSHAuthAbortError) throw ConnectError('${h.name}: the connection closed during the login.');
      if (e is SSHAuthError) {
        if (cancelled) throw ConnectError('${h.name}: login cancelled.');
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

  /// Closes a connection, its SFTP session first (closing them the other
  /// way round raises an error nobody catches).
  void _close(SSHClient? c) {
    if (c == null) return;
    final f = _sftp[c];
    _sftp[c] = null;
    if (f == null) {
      c.close();
      return;
    }
    f.then((s) => s.close()).catchError((_) {}).whenComplete(c.close).ignore();
  }

  /// Close [hostId] and everything reached through it.
  void disconnect(String hostId) {
    final all = hosts();
    for (final h in all.values) {
      if (h.id == hostId) continue;
      try {
        if (route(h, all).any((c) => c.id == hostId)) _close(_clients.remove(h.id));
      } catch (_) {}
    }
    _close(_clients.remove(hostId));
    _changes.add(null);
  }

  void disconnectAll() {
    for (final c in _clients.values) {
      _close(c);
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
  final _starting = <String, Future<Tunnel>>{};
  final _changes = StreamController<void>.broadcast();
  Stream<void> get changes => _changes.stream;

  static String key(Host h, Forward f) => '${h.id}|${f.label}|${f.remoteHost}:${f.remotePort}';
  Tunnel? find(Host h, Forward f) => _open[key(h, f)];
  List<Tunnel> get all => _open.values.toList();

  /// A second tap while it starts gets the same tunnel.
  Future<Tunnel> start(Host host, Forward f) {
    final existing = find(host, f);
    if (existing != null) return Future.value(existing);
    final k = key(host, f);
    return _starting[k] ??= _start(host, f).whenComplete(() {
      _starting.remove(k);
    });
  }

  Future<Tunnel> _start(Host host, Forward f) async {
    // A computer without SSH: the tunnel starts at the one it is reached
    // through and goes to its address.
    var via = host;
    var remote = f.remoteHost;
    if (!host.shell) {
      final jump = host.jump == null ? null : connections.hosts()[host.jump];
      if (jump == null) throw ConnectError('${host.name}: it has no SSH and no computer to reach it through.');
      via = jump;
      if (remote == 'localhost' || remote == '127.0.0.1') remote = host.hostname;
    }
    final client = await connections.client(via);
    SSHPortForward pf;
    String? note;
    try {
      pf = await client.forwardLocalPort(remote, f.remotePort, bindPort: f.localPort == 0 ? null : f.localPort);
    } on SocketException {
      if (f.localPort == 0) rethrow;
      // Something on this device already uses the port: take any free one.
      pf = await client.forwardLocalPort(remote, f.remotePort);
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
