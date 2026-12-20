import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../app.dart';
import '../model.dart';
import '../store.dart';
import '../updates.dart';
import '../webdaq.dart';
import 'home.dart';
import 'tones.dart';
import 'write_entry.dart';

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

/// Set to the host after an entry was written there: its logbook reads again.
final logbookWritten = ValueNotifier<(String, int)>(('', 0));

/// Status and logbook of one WebDAQ.
class WebDaqScreen extends StatelessWidget {
  const WebDaqScreen({super.key, required this.host, this.logbook = false});
  final Host host;
  final bool logbook;

  @override
  Widget build(BuildContext context) => DefaultTabController(
    length: 2,
    initialIndex: logbook ? 1 : 0,
    child: Scaffold(
      appBar: AppBar(
        title: Text(host.name),
        actions: [
          PopupMenuButton<String>(
            onSelected: (v) async {
              final f = webdaqForward(host);
              if (v == 'open' && f != null) await useForward(context, host, f);
              if (v == 'token') {
                await forgetWebdaqToken(host);
                toast('Token forgotten.');
              }
            },
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'open', child: Text('Open WebDAQ')),
              PopupMenuItem(value: 'token', child: Text('Forget token')),
            ],
          ),
        ],
        bottom: const TabBar(tabs: [Tab(text: 'Status'), Tab(text: 'Logbook')]),
      ),
      body: TabBarView(children: [StatusView(host: host), LogbookView(host: host)]),
      floatingActionButton: FloatingActionButton.extended(
        icon: const Icon(Icons.edit_note),
        label: const Text('Write'),
        onPressed: () async {
          final done = await Navigator.push<bool>(
            context,
            MaterialPageRoute(builder: (_) => WriteEntryScreen(host: host)),
          );
          if (done == true) logbookWritten.value = (host.id, logbookWritten.value.$2 + 1);
        },
      ),
    ),
  );
}

// ── Status ────────────────────────────────────────────────────────────────

class StatusView extends StatefulWidget {
  const StatusView({super.key, required this.host});
  final Host host;

  /// How many are open, by host (one reader per DAQ is enough).
  static final shown = <String, int>{};
  @override
  State<StatusView> createState() => _StatusViewState();
}

class _StatusViewState extends State<StatusView> with AutomaticKeepAliveClientMixin {
  Status? _s;
  bool _loading = false;
  Timer? _timer;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    StatusView.shown[widget.host.id] = (StatusView.shown[widget.host.id] ?? 0) + 1;
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
    // Read again while shown, without asking anything.
    _timer = Timer.periodic(const Duration(seconds: 20), (_) {
      if (_s != null && !_loading && App.i.connections.isConnected(widget.host.id)) _load(quiet: true);
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    final n = (StatusView.shown[widget.host.id] ?? 1) - 1;
    n > 0 ? StatusView.shown[widget.host.id] = n : StatusView.shown.remove(widget.host.id);
    super.dispose();
  }

  Future<void> _load({bool quiet = false}) async {
    if (!mounted) return;
    setState(() => _loading = true);
    final s = await withWebDaq(context, widget.host, (d) => d.status(), quiet: quiet);
    if (!mounted) return;
    setState(() {
      _loading = false;
      if (s != null) _s = s;
    });
    if (s != null && _version == null) _checkVersion();
  }

  /// This WebDAQ's version, and a newer release when there is one.
  String? _version;
  Release? _newer;
  Future<void> _checkVersion() async {
    _version = '';
    final v = await withWebDaq(null, widget.host, (d) => d.version(), quiet: true) ?? '';
    final r = await App.i.releases.latest(webdaqReleases);
    if (!mounted) return;
    setState(() {
      _version = v;
      _newer = r != null && isNewer(r.version, v) ? r : null;
    });
  }

  /// Opens the WebDAQ page where it updates itself (an administrator's).
  Future<void> _updatePage() async {
    final f = webdaqForward(widget.host);
    if (f == null) return;
    final t = App.i.tunnels.find(widget.host, f) ??
        await withHost(context, widget.host, () => App.i.tunnels.start(widget.host, f), what: 'Opening WebDAQ…');
    if (t == null || t.url.isEmpty) return;
    await openUrl('${t.url.endsWith('/') ? t.url : '${t.url}/'}settings?view=installation');
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final s = _s;
    if (s == null) {
      return Center(
        child: _loading
            ? const CircularProgressIndicator()
            : FilledButton.tonal(onPressed: _load, child: const Text('Read')),
      );
    }
    final newer = _newer;
    final list = RefreshIndicator(onRefresh: _load, child: StatusList(status: s, host: widget.host));
    if (newer == null) return list;
    return Column(
      children: [
        MaterialBanner(
          content: Text('WebDAQ ${newer.version} is out (this one: $_version).'),
          actions: [TextButton(onPressed: _updatePage, child: const Text('Update page'))],
        ),
        Expanded(child: list),
      ],
    );
  }
}

const _tones = {
  'slate': Color(0xFF64748B),
  'blue': Color(0xFF3B82F6),
  'teal': Color(0xFF14B8A6),
  'green': Color(0xFF22C55E),
  'amber': Color(0xFFF59E0B),
  'orange': Color(0xFFF97316),
  'red': Color(0xFFEF4444),
  'purple': Color(0xFFA855F7),
  'pink': Color(0xFFEC4899),
};


class StatusList extends StatelessWidget {
  const StatusList({super.key, required this.status, required this.host});
  final Status status;
  final Host host;

  @override
  Widget build(BuildContext context) {
    final s = status;
    final t = Theme.of(context).textTheme;
    final muted = Theme.of(context).colorScheme.onSurfaceVariant;
    Widget section(String title, List<Widget> rows) => Card(
      margin: const EdgeInsets.only(bottom: 10),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [Text(title, style: t.labelLarge?.copyWith(color: muted)), const SizedBox(height: 6), ...rows],
        ),
      ),
    );
    Widget row(String a, String b, {Color? color}) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        children: [
          Expanded(child: Text(a)),
          Text(b, style: TextStyle(fontFeatures: const [FontFeature.tabularFigures()], color: color)),
        ],
      ),
    );

    return ListView(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 96), // room for Write
      physics: const AlwaysScrollableScrollPhysics(),
      children: [
        Card(
          margin: const EdgeInsets.only(bottom: 10),
          child: ListTile(
            leading: Icon(s.running ? Icons.play_circle : Icons.pause_circle_outline, color: s.running ? good(context) : muted, size: 36),
            title: Text(runLine(s), style: t.titleMedium),
            // Kept after a failed read: said, so an old state is not taken for now.
            subtitle: Text(
              '${s.experiment.isEmpty ? 'Read' : '${s.experiment} · read'} ${_clock(s.at)}'
              '${DateTime.now().difference(s.at).inSeconds > 45 ? ' · not updated' : ''}',
              style: DateTime.now().difference(s.at).inSeconds > 45 ? TextStyle(color: warn(context)) : null,
            ),
          ),
        ),
        if (s.alarms.isNotEmpty || s.muted)
          section('Alarms', [
            if (s.muted) Text('Muted', style: TextStyle(color: muted)),
            for (final a in s.alarms)
              ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                leading: Icon(Icons.warning_amber, color: a.severity == 'critical' ? bad(context) : a.severity == 'warning' ? warn(context) : muted),
                title: Text(a.title),
                subtitle: a.lines.isEmpty ? null : Text(a.lines.join('\n')),
                trailing: a.acknowledged ? const Text('Seen') : null,
              ),
          ]),
        if (s.running || s.boardCount != null)
          section('Boards', [
            if (s.running) row('Total', rate(s.totalRate)),
            for (final b in s.boards)
              row(b.name, b.failed ? 'Error' : '${rate(b.rate)}${b.lost > 0 ? ' · lost ${rate(b.lost)}' : ''}', color: b.failed ? bad(context) : null),
            if (!s.running && s.boardCount != null)
              row('Connected', '${s.boardCount! - s.boardsFailed} of ${s.boardCount}', color: s.boardsFailed > 0 ? bad(context) : null),
          ]),
        if (s.currentModule.isNotEmpty && s.currentModule != 'none')
          section('Beam', [
            row(
              'Current',
              !s.currentConnected ? 'Not connected' : s.current == null ? '–' : '${s.current!.toStringAsFixed(3)} µA',
              color: s.currentConnected ? null : bad(context),
            ),
            if (s.currentError.isNotEmpty) Text(s.currentError, style: TextStyle(color: bad(context))),
          ]),
        if (s.devices.isNotEmpty)
          section('Slow control', [
            for (final d in s.devices) ...[
              row(d.label, _deviceState(d.state), color: d.state == 'ok' ? null : (d.state == 'error' ? bad(context) : warn(context))),
              for (final r in d.readings.take(4))
                Padding(
                  padding: const EdgeInsets.only(left: 12),
                  child: row(r.$1, r.$2, color: r.$3 == 'error' || r.$3 == 'overrange' ? bad(context) : muted),
                ),
            ],
          ]),
        if (s.openEntries.isNotEmpty)
          section('Open in the logbook', [
            for (final e in s.openEntries)
              ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                leading: Icon(Icons.circle, size: 12, color: _tones[e.color] ?? muted),
                title: Text(e.subject),
                subtitle: Text(e.type),
                onTap: () => Navigator.push(
                  context,
                  MaterialPageRoute<void>(builder: (_) => EntryScreen(host: host, id: e.id, title: e.subject)),
                ),
              ),
          ]),
        if (s.checks.isNotEmpty)
          section('Checks', [
            row('Overall', s.checks == 'ok' ? 'OK' : s.checks == 'warn' ? 'Warnings' : 'Problems',
                color: s.checks == 'ok' ? good(context) : s.checks == 'warn' ? warn(context) : bad(context)),
            for (final p in s.problems) Text(p, style: t.bodySmall),
          ]),
        if (s.gaps.isNotEmpty)
          Padding(
            padding: const EdgeInsets.all(8),
            child: Text(
              s.gaps.entries.map((g) => 'Not read: ${g.key} (${g.value.replaceFirst('WebDAQ: ', '')})').join('\n'),
              style: t.bodySmall?.copyWith(color: muted),
            ),
          ),
      ],
    );
  }
}

String _deviceState(String s) => switch (s) {
  'ok' => 'OK',
  'stale' => 'No answer',
  'error' => 'Error',
  'off' => 'Off',
  'busy' => 'In use elsewhere',
  _ => s,
};

String _two(int n) => n.toString().padLeft(2, '0');
String _clock(DateTime t) => '${_two(t.hour)}:${_two(t.minute)}:${_two(t.second)}';
String _when(DateTime? t) {
  if (t == null) return '';
  final now = DateTime.now();
  final day = t.year == now.year && t.month == now.month && t.day == now.day ? '' : '${t.year}-${_two(t.month)}-${_two(t.day)} ';
  return '$day${_two(t.hour)}:${_two(t.minute)}';
}

// ── Logbook ───────────────────────────────────────────────────────────────

class LogbookView extends StatefulWidget {
  const LogbookView({super.key, required this.host});
  final Host host;
  @override
  State<LogbookView> createState() => _LogbookViewState();
}

class _LogbookViewState extends State<LogbookView> with AutomaticKeepAliveClientMixin {
  final _items = <LogItem>[];
  String? _next;
  bool _loading = false;
  bool _started = false;
  bool _end = false;
  String _query = '';
  final _search = TextEditingController();

  @override
  bool get wantKeepAlive => true;

  void _reload() {
    if (logbookWritten.value.$1 == widget.host.id) _more(fresh: true);
  }

  @override
  void initState() {
    super.initState();
    logbookWritten.addListener(_reload);
  }

  @override
  void dispose() {
    logbookWritten.removeListener(_reload);
    _search.dispose();
    super.dispose();
  }

  String? _error;
  bool _again = false;

  Future<void> _more({bool fresh = false}) async {
    if (_loading) {
      _again = _again || fresh; // a search or reload asked meanwhile: after this one
      return;
    }
    if (!fresh && (_end || _error != null)) return;
    setState(() {
      _loading = true;
      _started = true;
    });
    final page = await withWebDaq(
      context,
      widget.host,
      (d) => d.timeline(before: fresh ? null : _next, query: _query),
    );
    if (!mounted) return;
    setState(() {
      _loading = false;
      _error = page == null ? 'Not read.' : null;
      if (page == null) return;
      if (fresh) _items.clear();
      _items.addAll(page.items);
      _next = page.next;
      _end = page.next == null;
    });
    if (_again) {
      _again = false;
      _more(fresh: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    if (!_started) WidgetsBinding.instance.addPostFrameCallback((_) => _more(fresh: true));
    final muted = Theme.of(context).colorScheme.onSurfaceVariant;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 4),
          child: TextField(
            controller: _search,
            textInputAction: TextInputAction.search,
            decoration: InputDecoration(
              isDense: true,
              prefixIcon: const Icon(Icons.search),
              hintText: 'Search',
              border: const OutlineInputBorder(),
              suffixIcon: _query.isEmpty
                  ? null
                  : IconButton(
                      icon: const Icon(Icons.clear),
                      onPressed: () {
                        _search.clear();
                        _query = '';
                        _more(fresh: true);
                      },
                    ),
            ),
            onSubmitted: (v) {
              _query = v;
              _more(fresh: true);
            },
          ),
        ),
        Expanded(
          child: RefreshIndicator(
            onRefresh: () => _more(fresh: true),
            child: NotificationListener<ScrollNotification>(
              onNotification: (n) {
                if (n.metrics.extentAfter < 400) _more();
                return false;
              },
              child: ListView.builder(
                padding: const EdgeInsets.only(bottom: 96), // room for Write
                physics: const AlwaysScrollableScrollPhysics(),
                itemCount: _items.length + 1,
                itemBuilder: (context, i) {
                  if (i == _items.length) {
                    return Padding(
                      padding: const EdgeInsets.all(20),
                      child: Center(
                        child: _loading
                            ? const CircularProgressIndicator()
                            : _error != null
                            ? TextButton.icon(
                                icon: const Icon(Icons.refresh),
                                label: Text('$_error Try again'),
                                onPressed: () {
                                  final fresh = _items.isEmpty;
                                  setState(() => _error = null);
                                  _more(fresh: fresh);
                                },
                              )
                            : Text(_items.isEmpty ? 'Nothing here.' : '', style: TextStyle(color: muted)),
                      ),
                    );
                  }
                  final it = _items[i];
                  final e = it.entry;
                  if (e == null) {
                    final r = it.run!;
                    final what = r.start ? 'started' : 'stopped';
                    final extra = [
                      if (r.by.isNotEmpty) r.by,
                      if (!r.start && r.duration != null) span(Duration(seconds: r.duration!.round())),
                      if (!r.start && r.flag.isNotEmpty && r.flag != 'unknown') r.flag,
                    ].join(' · ');
                    return ListTile(
                      dense: true,
                      leading: Icon(r.start ? Icons.play_arrow : Icons.stop, color: muted),
                      title: Text('Run ${r.number ?? '?'} $what', style: TextStyle(color: muted)),
                      subtitle: extra.isEmpty ? null : Text(extra),
                      trailing: Text(_when(it.at), style: TextStyle(color: muted, fontSize: 12)),
                    );
                  }
                  final meta = [
                    e.type,
                    e.author,
                    if (e.run != null) 'run ${e.run}',
                    if (e.attachments.isNotEmpty) '${e.attachments.length} file${e.attachments.length > 1 ? 's' : ''}',
                  ].where((x) => x.isNotEmpty).join(' · ');
                  return ListTile(
                    leading: Icon(
                      e.trackable && e.resolved ? Icons.check_circle_outline : Icons.circle,
                      size: e.trackable && e.resolved ? 18 : 12,
                      color: _tones[e.color] ?? muted,
                    ),
                    title: Text(e.subject.isEmpty ? '(no subject)' : e.subject),
                    subtitle: Text(meta),
                    trailing: Text(_when(it.at ?? e.created), style: TextStyle(color: muted, fontSize: 12)),
                    onTap: () => Navigator.push(
                      context,
                      MaterialPageRoute<void>(builder: (_) => EntryScreen(host: widget.host, id: e.id, title: e.subject)),
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class EntryScreen extends StatefulWidget {
  const EntryScreen({super.key, required this.host, required this.id, required this.title});
  final Host host;
  final String id;
  final String title;
  @override
  State<EntryScreen> createState() => _EntryScreenState();
}

class _EntryScreenState extends State<EntryScreen> {
  Entry? _e;
  bool _failed = false;
  final _images = <String, Uint8List>{};

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  Future<void> _load() async {
    setState(() => _failed = false);
    final e = await withWebDaq(context, widget.host, (d) => d.entry(widget.id));
    if (!mounted) return;
    if (e == null) {
      setState(() => _failed = true);
      return;
    }
    setState(() => _e = e);
    for (final a in e.attachments.where((a) => a.image && a.size < 8 * 1024 * 1024)) {
      final b = await withWebDaq(context, widget.host, (d) => d.attachment(e.id, a.name), quiet: true);
      if (!mounted) return;
      if (b != null) setState(() => _images[a.name] = b);
    }
  }

  Future<void> _openFile(Attachment a) async {
    final b = await withWebDaq(context, widget.host, (d) => d.attachment(widget.id, a.name));
    if (b == null) return;
    final dir = await getTemporaryDirectory();
    final f = File(p.join(dir.path, 'logbook-${widget.id}', p.basename(a.name)));
    await f.parent.create(recursive: true);
    await f.writeAsBytes(b);
    if (isMobile) {
      await SharePlus.instance.share(ShareParams(files: [XFile(f.path)]));
    } else if (!await launchUrl(Uri.file(f.path))) {
      toast('Saved as ${f.path}');
    }
  }

  @override
  Widget build(BuildContext context) {
    final e = _e;
    final t = Theme.of(context).textTheme;
    final muted = Theme.of(context).colorScheme.onSurfaceVariant;
    return Scaffold(
      appBar: AppBar(title: Text(widget.title.isEmpty ? 'Entry' : widget.title)),
      body: e == null
          ? Center(
              child: _failed
                  ? TextButton.icon(icon: const Icon(Icons.refresh), label: const Text('Not read. Try again'), onPressed: _load)
                  : const CircularProgressIndicator(),
            )
          : SelectionArea(
              child: ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  Text(e.subject, style: t.titleLarge),
                  const SizedBox(height: 4),
                  Text(
                    [
                      e.type,
                      e.author,
                      _when(e.created),
                      if (e.run != null) 'run ${e.run}',
                      if (e.trackable) e.resolved ? 'resolved' : 'open',
                    ].where((x) => x.isNotEmpty).join(' · '),
                    style: t.bodySmall?.copyWith(color: muted),
                  ),
                  if (e.tags.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Wrap(spacing: 6, children: [for (final g in e.tags) Chip(label: Text(g), visualDensity: VisualDensity.compact)]),
                    ),
                  const SizedBox(height: 14),
                  Text(e.text),
                  for (final a in e.attachments) ...[
                    const SizedBox(height: 12),
                    if (_images[a.name] != null)
                      GestureDetector(
                        onTap: () => _openFile(a),
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(8),
                          child: Image.memory(
                            _images[a.name]!,
                            errorBuilder: (_, _, _) => OutlinedButton.icon(
                              icon: const Icon(Icons.image_not_supported_outlined, size: 18),
                              label: Text(a.name),
                              onPressed: () => _openFile(a),
                            ),
                          ),
                        ),
                      )
                    else
                      OutlinedButton.icon(
                        icon: const Icon(Icons.attach_file, size: 18),
                        label: Text('${a.name} · ${(a.size / 1024).ceil()} kB'),
                        onPressed: () => _openFile(a),
                      ),
                  ],
                  if (e.thread.isNotEmpty) ...[
                    const SizedBox(height: 20),
                    Text('Thread', style: t.labelLarge?.copyWith(color: muted)),
                    for (final r in e.thread)
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        title: Text(r.subject),
                        subtitle: Text([r.author, _when(r.created)].where((x) => x.isNotEmpty).join(' · ')),
                        onTap: () => Navigator.push(
                          context,
                          MaterialPageRoute<void>(builder: (_) => EntryScreen(host: widget.host, id: r.id, title: r.subject)),
                        ),
                      ),
                  ],
                ],
              ),
            ),
    );
  }
}

// ── Overview of every WebDAQ ──────────────────────────────────────────────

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
                onTap: () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => WebDaqScreen(host: h))),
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
/// asking anything: the home screen, the tray and the widget show the
/// result. A WebDAQ read in the last minute (a Status tab open) is skipped.
Timer? _watch;
void startDaqWatch() {
  _watch?.cancel();
  var busy = false;
  _watch = Timer.periodic(const Duration(seconds: 60), (_) async {
    if (busy) return; // a slow host never piles reads up
    busy = true;
    try {
      for (final h in App.i.store.hosts) {
        final last = App.i.daq[h.id]?.at;
        if (last != null && DateTime.now().difference(last).inSeconds < 50) continue;
        if (webdaqForward(h) != null && App.i.connections.isConnected(h.id)) {
          await withWebDaq(null, h, (d) => d.status());
        }
      }
    } finally {
      busy = false;
    }
  });
}
