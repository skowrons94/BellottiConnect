/// The app's shared state and the dialogs the SSH layer needs.
library;

import 'dart:async';

import 'package:dartssh2/dartssh2.dart';
import 'package:material_ui/material_ui.dart';

import 'experiment_book.dart';
import 'model.dart';
import 'ssh.dart';
import 'store.dart';
import 'sync.dart';
import 'syncs.dart';
import 'updates.dart';
import 'ui/vpn_ui.dart';
import 'transfer.dart';
import 'webdaq.dart';

final navigatorKey = GlobalKey<NavigatorState>();
final messengerKey = GlobalKey<ScaffoldMessengerState>();

class App {
  App._(this.store) {
    connections = Connections(
      hosts: () => store.byId,
      secrets: store.secrets,
      knownHosts: store.knownHosts,
      prompter: DialogPrompter(),
    );
    tunnels = Tunnels(connections);
    syncs = Syncs(
      sftp: (id) {
        final h = store.byId[id];
        if (h == null) throw StateError('"$id" is no longer in the list.');
        return connections.sftp(h);
      },
      shell: (id) {
        final h = store.byId[id];
        if (h == null) throw StateError('"$id" is no longer in the list.');
        return connections.client(h);
      },
      route: (id) {
        final h = store.byId[id];
        if (h == null) return [id];
        try {
          return [for (final x in route(h, store.byId)) x.id];
        } catch (_) {
          return [id];
        }
      },
      loadTemps: () => store.prefs['syncTemps'] as List?,
      loadMachines: () => store.prefs['daqMachines'] as List?,
      saveMachines: (l) => store.setPref('daqMachines', l),
      saveTemps: (l) => store.setPref('syncTemps', l),
      connected: connections.isConnected,
      load: () => store.prefs['syncs'] as List?,
      save: (l) => store.setPref('syncs', l),
      takingRun: (id) {
        final s = daq[id];
        // Only a fresh reading: an old one could name a run long finished.
        // Only a fresh reading whose run part was read: a failed read is
        // not "idle", and an old one could name a run long finished.
        if (s == null || s.gaps.containsKey('run') || DateTime.now().difference(s.at).inMinutes >= 2) {
          return (known: false, run: null);
        }
        return (known: true, run: s.running ? s.run : null);
      },
      // A DAQ, or another entry for the same computer as one.
      isDaq: (id) {
        bool daq(Host h) => h.forwards.any((f) => f.label.toLowerCase() == 'webdaq');
        final h = store.byId[id];
        if (h == null) return false;
        return daq(h) ||
            store.hosts.any((o) => daq(o) && o.hostname.toLowerCase() == h.hostname.toLowerCase() && o.port == h.port);
      },
      sameMachine: (a, b) {
        final x = store.byId[a], y = store.byId[b];
        return a == b || (x != null && y != null && x.hostname.toLowerCase() == y.hostname.toLowerCase() && x.port == y.port);
      },
    )..start();
    experiments = ExperimentBook(
      load: () => store.prefs['experiments'] is Map ? Map<String, dynamic>.from(store.prefs['experiments'] as Map) : null,
      save: (j) => store.setPref('experiments', j),
      side: (id) async {
        final h = store.byId[id];
        if (h == null) throw StateError('"$id" is no longer in the list.');
        SSHClient? sh;
        try {
          sh = await connections.client(h);
        } catch (_) {}
        return SftpSide(await connections.sftp(h), shell: sh);
      },
      isDaq: syncs.isDaq,
      startPath: (id) => store.byId[id]?.startPath ?? '',
    )..start();
    // A DAQ connected for the first time: its experiments are looked for.
    connections.changes.listen((_) {
      for (final h in store.hosts) {
        if (h.shell && connections.isConnected(h.id)) experiments.connected(h.id);
      }
    });
  }
  static late App i;
  final AppStore store;
  late final Connections connections;
  late final Tunnels tunnels;
  final transfers = Transfers();
  late final Syncs syncs;
  late final ExperimentBook experiments;
  late final releases = ReleaseCache(
    () => store.prefs['releases'] is Map ? Map<String, dynamic>.from(store.prefs['releases'] as Map) : <String, dynamic>{},
    (m) => store.setPref('releases', m),
  );

  /// The last status read from each WebDAQ (by host id), for the home
  /// screen, the tray, the widget and the syncs.
  final daq = <String, Status>{};
  final _daqChanges = StreamController<void>.broadcast();
  void noteStatus(String hostId, Status s) {
    daq[hostId] = s;
    _daqChanges.add(null);
  }

  /// What is being waited for (shown as a banner), or null.
  final busy = ValueNotifier<String?>(null);

  /// Light, dark, or as the system (saved).
  late final themeMode = ValueNotifier<ThemeMode>(
    ThemeMode.values.where((m) => m.name == store.prefs['theme']).firstOrNull ?? ThemeMode.system,
  );
  Future<void> setThemeMode(ThemeMode m) async {
    themeMode.value = m;
    await store.setPref('theme', m.name);
  }

  static Future<void> init() async => i = App._(await AppStore.open());

  static void initWith(AppStore store) => i = App._(store);

  /// Fires on any change the home screen shows.
  Stream<void> get changes =>
      StreamGroupLite.merge([store.changes, connections.changes, tunnels.changes, syncs.changes, experiments.changes, _daqChanges.stream]);
}

/// A tiny stream merge (no extra package).
class StreamGroupLite {
  static Stream<void> merge(List<Stream<void>> streams) {
    late StreamController<void> c;
    final subs = <StreamSubscription<void>>[];
    c = StreamController<void>.broadcast(
      onListen: () {
        for (final s in streams) {
          subs.add(s.listen((_) => c.add(null)));
        }
      },
      onCancel: () {
        for (final s in subs) {
          s.cancel();
        }
        subs.clear();
      },
    );
    return c.stream;
  }
}

void toast(String text, {bool error = false}) {
  final m = messengerKey.currentState;
  if (m == null) return;
  m.hideCurrentSnackBar();
  m.showSnackBar(
    SnackBar(
      content: Text(text),
      backgroundColor: error ? Colors.red.shade700 : null,
      duration: Duration(seconds: error ? 8 : 3),
      behavior: SnackBarBehavior.floating,
    ),
  );
}

class DialogPrompter implements Prompter {
  @override
  Future<({String password, bool remember})?> askPassword(Host host, {required bool retry, String? prompt}) async {
    final ctx = navigatorKey.currentContext;
    if (ctx == null) return null;
    final ctrl = TextEditingController();
    var remember = true;
    var hide = true;
    final ok = await showDialog<bool>(
      context: ctx,
      barrierDismissible: false,
      builder: (c) => StatefulBuilder(
        builder: (c, set) => AlertDialog(
          title: Text(host.name),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (retry)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text('Wrong password. Try again.', style: TextStyle(color: Theme.of(c).colorScheme.error)),
                ),
              Text(prompt ?? 'Password for ${host.username}@${host.hostname}'),
              const SizedBox(height: 8),
              TextField(
                controller: ctrl,
                autofocus: true,
                obscureText: hide,
                autocorrect: false,
                enableSuggestions: false,
                decoration: InputDecoration(
                  border: const OutlineInputBorder(),
                  suffixIcon: IconButton(
                    icon: Icon(hide ? Icons.visibility : Icons.visibility_off),
                    onPressed: () => set(() => hide = !hide),
                  ),
                ),
                onSubmitted: (_) => Navigator.pop(c, true),
              ),
              if (prompt == null)
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  value: remember,
                  onChanged: (v) => set(() => remember = v ?? false),
                  title: const Text('Remember on this device'),
                  controlAffinity: ListTileControlAffinity.leading,
                ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Log in')),
          ],
        ),
      ),
    );
    if (ok != true) return null;
    return (password: ctrl.text, remember: prompt == null && remember);
  }

  @override
  Future<bool> trustNewHostKey(Host host, String type, String fingerprint) async {
    final ctx = navigatorKey.currentContext;
    if (ctx == null) return false;
    final ok = await showDialog<bool>(
      context: ctx,
      barrierDismissible: false,
      builder: (c) => AlertDialog(
        title: Text('First connection to ${host.name}'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('This device has not seen this computer before. Its key:'),
            const SizedBox(height: 8),
            SelectableText('$type\n$fingerprint', style: const TextStyle(fontFamily: 'monospace', fontSize: 12)),
            const SizedBox(height: 8),
            const Text('Trust it if you expected to connect here. You will be warned if it ever changes.'),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Trust')),
        ],
      ),
    );
    return ok == true;
  }
}

/// Asks for missing user names on the way to [host], then runs [action]
/// with a "Connecting…" banner; errors become a red message.
/// [rethrowOther]: errors other than a failed connection go to the caller.
Future<T?> withHost<T>(
  BuildContext context,
  Host host,
  Future<T> Function() action, {
  String? what,
  bool rethrowOther = false,
}) async {
  final store = App.i.store;
  final List<Host> chain;
  try {
    chain = route(host, store.byId);
  } catch (e) {
    toast('$e', error: true);
    return null;
  }
  for (final h in chain) {
    // A computer without SSH (a Windows PC) has no user name to ask.
    if (h.username.trim().isNotEmpty || !h.shell) continue;
    if (!context.mounted) return null;
    final name = await askText(context, title: h.name, label: 'Your user name on ${h.hostname}');
    if (name == null || name.trim().isEmpty) return null;
    h.username = name.trim();
    await store.upsert(h);
  }
  // At LNGS: the VPN first, when the network does not answer.
  if (!App.i.connections.isConnected(chain.first.id)) {
    if (!context.mounted || !await ensureLngsVpn(context, chain.first)) return null;
  }
  App.i.busy.value = what ?? 'Connecting to ${host.name}…';
  try {
    return await action();
  } on ConnectError catch (e) {
    toast(e.message, error: true);
  } catch (e) {
    if (rethrowOther) rethrow;
    toast('$e', error: true);
  } finally {
    App.i.busy.value = null;
  }
  return null;
}

Future<String?> askText(
  BuildContext context, {
  required String title,
  required String label,
  String initial = '',
  String ok = 'OK',
}) async {
  final ctrl = TextEditingController(text: initial);
  final r = await showDialog<bool>(
    context: context,
    builder: (c) => AlertDialog(
      title: Text(title),
      content: TextField(
        controller: ctrl,
        autofocus: true,
        autocorrect: false,
        decoration: InputDecoration(labelText: label, border: const OutlineInputBorder()),
        onSubmitted: (_) => Navigator.pop(c, true),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(c, true), child: Text(ok)),
      ],
    ),
  );
  return r == true ? ctrl.text : null;
}

Future<bool> confirm(BuildContext context, String title, String text, {String ok = 'OK'}) async {
  final r = await showDialog<bool>(
    context: context,
    builder: (c) => AlertDialog(
      title: Text(title),
      content: Text(text),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(c, true), child: Text(ok)),
      ],
    ),
  );
  return r == true;
}

/// Before something that ends connections: if a copy is running, asks, and
/// stops it (files copied so far stay). False: leave everything as it is.
Future<bool> stopCopiesFirst(BuildContext? context, {String? hostId, String action = 'Stop'}) async {
  final syncs = App.i.syncs;
  final busy = hostId == null ? syncs.copying : syncs.uses(hostId);
  if (!busy) return true;
  final ctx = context ?? navigatorKey.currentContext;
  if (ctx == null || !ctx.mounted) return false;
  if (!await confirm(ctx, 'A copy is running', '$action stops it. Files copied so far stay.', ok: action)) return false;
  await syncs.stopAll();
  return true;
}
