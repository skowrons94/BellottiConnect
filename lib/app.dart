/// The app's shared state and the dialogs the SSH layer needs.
library;

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'model.dart';
import 'shared_list.dart';
import 'ssh.dart';
import 'store.dart';
import 'transfer.dart';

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
    // Follow the shared list whenever its computer is connected anyway (no
    // extra login), at most every ten minutes.
    connections.changes.listen((_) {
      final src = store.listSource;
      if (src.url.isEmpty && src.isSet && connections.isConnected(src.host)) updateList(quiet: true);
    });
  }
  static late App i;
  final AppStore store;
  late final Connections connections;
  late final Tunnels tunnels;
  final transfers = Transfers();

  /// What is being waited for (shown as a banner), or null.
  final busy = ValueNotifier<String?>(null);

  static Future<void> init() async {
    i = App._(await AppStore.open());
    final src = i.store.listSource;
    if (src.url.isNotEmpty) i.updateList(quiet: true);
  }

  static void initWith(AppStore store) => i = App._(store);

  bool _updating = false;

  /// Fetch and follow the shared list. [quiet]: only when it has not been
  /// read for ten minutes, and say something only when the list changed.
  Future<MergeResult?> updateList({bool quiet = false}) async {
    final src = store.listSource;
    if (!src.isSet || _updating) return null;
    final last = store.listUpdated;
    if (quiet && last != null && DateTime.now().difference(last) < const Duration(minutes: 10)) return null;
    _updating = true;
    try {
      final r = await store.applyShared(await fetchList(src, connections, store.byId));
      if (!quiet || !r.nothing) toast('Host list: $r');
      return r;
    } catch (e) {
      if (!quiet) toast('Could not read the shared list: $e', error: true);
      return null;
    } finally {
      _updating = false;
    }
  }

  /// Fires on any change the home screen shows.
  Stream<void> get changes => StreamGroupLite.merge([store.changes, connections.changes, tunnels.changes]);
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
  Future<({String password, bool remember})?> askPassword(Host host, {required bool retry}) async {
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
              Text('Password for ${host.username}@${host.hostname}'),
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
    return (password: ctrl.text, remember: remember);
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
Future<T?> withHost<T>(BuildContext context, Host host, Future<T> Function() action, {String? what}) async {
  final store = App.i.store;
  final List<Host> chain;
  try {
    chain = route(host, store.byId);
  } catch (e) {
    toast('$e', error: true);
    return null;
  }
  for (final h in chain) {
    if (h.username.trim().isNotEmpty) continue;
    if (!context.mounted) return null;
    final name = await askText(context, title: h.name, label: 'Your user name on ${h.hostname}');
    if (name == null || name.trim().isEmpty) return null;
    h.username = name.trim();
    await store.upsert(h);
  }
  App.i.busy.value = what ?? 'Connecting to ${host.name}…';
  try {
    return await action();
  } on ConnectError catch (e) {
    toast(e.message, error: true);
  } catch (e) {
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
