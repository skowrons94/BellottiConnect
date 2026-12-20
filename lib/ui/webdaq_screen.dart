import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../app.dart';
import '../model.dart';
import '../webdaq.dart';
import 'home.dart';
import 'tones.dart';

/// The host's WebDAQ forward (by its label), or null.
Forward? webdaqForward(Host h) => h.forwards.where((f) => f.label.toLowerCase() == 'webdaq').firstOrNull;

/// For tests and screenshots: reach WebDAQ another way (a local server).
@visibleForTesting
WebDaq? Function(Host host, String token)? webdaqOverride;

/// Tokens typed in this session, for devices without a keychain.
final _typed = <String, String>{};

/// Runs [read] on [host]'s WebDAQ: connects (asking for passwords as for a
/// terminal) and asks for the person's token the first time, and again when
/// WebDAQ refuses it. Errors become a message; null then.
/// Without a [context] (or [quiet]) nothing is asked and nothing is shown:
/// only a saved token and an open connection are used.
Future<T?> withWebDaq<T>(BuildContext? context, Host host, Future<T> Function(WebDaq) read, {bool quiet = false}) async {
  final f = webdaqForward(host);
  if (f == null) return null;
  quiet = quiet || context == null;
  if (quiet && webdaqOverride?.call(host, '') == null && !App.i.connections.isConnected(host.id)) return null;
  final result = await _withWebDaq(context, host, f, read, quiet: quiet);
  if (result is Status) App.i.noteStatus(host.id, result);
  return result;
}

Future<T?> _withWebDaq<T>(BuildContext? context, Host host, Forward f, Future<T> Function(WebDaq) read, {required bool quiet}) async {
  final app = App.i;
  final secrets = app.store.secrets;
  for (var attempt = 0; attempt < 2; attempt++) {
    var token = _typed[host.id] ?? await secrets.webdaqToken(host.id);
    if (token == null || token.isEmpty) {
      if (quiet || context == null || !context.mounted) return null;
      token = await _askToken(context, host, refused: attempt > 0);
      if (token == _openWebDaq) {
        if (context.mounted) await useForward(context, host, f);
        return null;
      }
      if (token == null) return null;
      _typed[host.id] = token;
      await secrets.setWebdaqToken(host.id, token);
    }
    final daq =
        webdaqOverride?.call(host, token) ??
        WebDaq(() async => (await app.connections.client(host)).forwardLocal(f.remoteHost, f.remotePort), token);
    try {
      if (quiet || context == null) return await read(daq);
      if (!context.mounted) return null;
      // Connect first: a password typed slowly does not count against the
      // page's own timeout.
      return await withHost(context, host, () async {
        if (webdaqOverride?.call(host, token!) == null) await app.connections.client(host);
        return read(daq);
      }, what: 'Reading WebDAQ on ${host.name}…', rethrowOther: true);
    } on WebDaqError catch (e) {
      if (e.badToken) {
        // Only this token: one typed meanwhile in another screen stays.
        if (_typed[host.id] == token) _typed.remove(host.id);
        if (await secrets.webdaqToken(host.id) == token) await secrets.setWebdaqToken(host.id, null);
        if (quiet) return null;
        toast(e.message, error: true);
        continue;
      }
      if (!quiet) toast(e.message, error: true);
      return null;
    } catch (e) {
      if (!quiet) toast('$e', error: true);
      return null;
    }
  }
  return null;
}

Future<String?> _askToken(BuildContext context, Host host, {required bool refused}) async {
  final ctrl = TextEditingController();
  final ok = await showDialog<bool>(
    context: context,
    builder: (c) => AlertDialog(
      title: Text('WebDAQ token · ${host.name}'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (refused)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text('Refused. Paste a new one.', style: TextStyle(color: Theme.of(c).colorScheme.error)),
            ),
          const Text('In WebDAQ: Settings, My account, API tokens. Read-only tokens cannot write entries.'),
          const SizedBox(height: 10),
          TextField(
            controller: ctrl,
            autofocus: true,
            obscureText: true,
            autocorrect: false,
            enableSuggestions: false,
            decoration: const InputDecoration(labelText: 'wdq_…', border: OutlineInputBorder()),
            onSubmitted: (_) => Navigator.pop(c, true),
          ),
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c, null), child: const Text('Cancel')),
        TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Open WebDAQ')),
        FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Save')),
      ],
    ),
  );
  final t = ctrl.text.trim();
  ctrl.dispose();
  if (ok == false) return _openWebDaq;
  return ok == true && t.isNotEmpty ? t : null;
}

/// The token dialog's "Open WebDAQ" (where tokens are made).
const _openWebDaq = '\u0000open';

Future<void> forgetWebdaqToken(Host host) async {
  _typed.remove(host.id);
  await App.i.store.secrets.setWebdaqToken(host.id, null);
}

class OverviewScreen extends StatefulWidget {
  const OverviewScreen({super.key});
  @override
  State<OverviewScreen> createState() => _OverviewScreenState();
}

class _OverviewScreenState extends State<OverviewScreen> {
  final _status = <String, Status>{};
  final _loading = <String>{};

  List<Host> get _hosts => App.i.store.hosts.where((h) => webdaqForward(h) != null).toList();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _all());
  }

  bool _reading = false;

  /// One after the other, so password questions come one at a time.
  Future<void> _all() async {
    if (_reading) return;
    _reading = true;
    try {
      // DAQs without a token are not asked for one here: a row's own Read asks.
      for (final h in _hosts) {
        await _one(h, ask: _typed[h.id] != null || await App.i.store.secrets.webdaqToken(h.id) != null);
      }
    } finally {
      _reading = false;
    }
  }

  Future<void> _one(Host h, {bool ask = true}) async {
    if (!mounted) return;
    setState(() => _loading.add(h.id));
    final s = await withWebDaq(ask ? context : null, h, (d) => d.status(), quiet: !ask);
    if (!mounted) return;
    setState(() {
      _loading.remove(h.id);
      if (s != null) _status[h.id] = s;
    });
  }

  @override
  Widget build(BuildContext context) {
    final muted = Theme.of(context).colorScheme.onSurfaceVariant;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Overview'),
        actions: [IconButton(tooltip: 'Read again', icon: const Icon(Icons.refresh), onPressed: _all)],
      ),
      body: ListView(
        padding: const EdgeInsets.all(12),
        children: [
          for (final h in _hosts)
            Card(
              child: ListTile(
                contentPadding: const EdgeInsets.fromLTRB(16, 6, 8, 6),
                title: Text(h.name),
                subtitle: _summary(_status[h.id], muted),
                trailing: _loading.contains(h.id)
                    ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.5))
                    : IconButton(tooltip: 'Read', icon: const Icon(Icons.refresh), onPressed: () => _one(h)),
                onTap: () => useForward(context, h, webdaqForward(h)!),
              ),
            ),
          if (_hosts.isEmpty) const Padding(padding: EdgeInsets.all(32), child: Center(child: Text('No WebDAQ in the list.'))),
        ],
      ),
    );
  }

  Widget _summary(Status? s, Color muted) {
    if (s == null) return Text('Not read', style: TextStyle(color: muted));
    final alarms = s.alarms.where((a) => !a.acknowledged).length;
    final notOk = s.devices.where((d) => d.state == 'error' || d.state == 'stale').length;
    final parts = <(String, Color?)>[
      (runLine(s), s.running ? good(context) : null),
      if (s.running && s.boards.isNotEmpty) (rate(s.totalRate), null),
      if (s.boardsFailed > 0) ('${s.boardsFailed} board error${s.boardsFailed > 1 ? 's' : ''}', bad(context)),
      if (s.currentConnected && s.current != null) ('${s.current!.toStringAsFixed(2)} µA', null),
      if (alarms > 0) ('$alarms alarm${alarms > 1 ? 's' : ''}', bad(context)),
      if (notOk > 0) ('$notOk device${notOk > 1 ? 's' : ''} not OK', warn(context)),
      if (s.openEntries.isNotEmpty) ('${s.openEntries.length} open', null),
    ];
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Wrap(
        spacing: 10,
        runSpacing: 2,
        children: [for (final (text, color) in parts) Text(text, style: TextStyle(color: color, fontWeight: color != null ? FontWeight.w500 : null))],
      ),
    );
  }
}

/// Every minute the WebDAQs already connected are read again, without
/// asking anything: the home screen, the tray, the widget and the alarm
/// notifications use the result.
Timer? _watch;
void startDaqWatch() {
  _watch?.cancel();
  var busy = false;
  _watch = Timer.periodic(const Duration(seconds: 60), (_) async {
    if (busy) return; // a slow host never piles reads up
    busy = true;
    try {
      for (final h in App.i.store.hosts) {
        if (webdaqForward(h) == null) continue;
        final last = App.i.daq[h.id]?.at;
        if (App.i.connections.isConnected(h.id)) {
          if (last != null && DateTime.now().difference(last).inSeconds < 50) continue;
          await withWebDaq(null, h, (d) => d.status());
        } else {
          App.i.alarms.lost(h.id, h.name);
        }
      }
    } finally {
      busy = false;
    }
  });
}
