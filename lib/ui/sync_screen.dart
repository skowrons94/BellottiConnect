import 'dart:async';
import 'dart:io';

import 'package:dartssh2/dartssh2.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../app.dart';
import '../model.dart';
import '../sync.dart';
import '../syncs.dart';
import '../transfer.dart' show humanBytes;
import 'tones.dart';
import 'webdaq_screen.dart';

/// Connects to [h] (asking for a user name or password as needed) and
/// returns its SFTP session, or null with a message.
Future<SftpClient?> _sftp(BuildContext context, Host h) => withHost(context, h, () => App.i.connections.sftp(h));

String _hostName(String id) => App.i.store.byId[id]?.name ?? id;

String _ago(DateTime t) {
  final d = DateTime.now().difference(t);
  if (d.inMinutes < 1) return 'just now';
  if (d.inHours < 1) return '${d.inMinutes} min ago';
  if (d.inDays < 1) return '${d.inHours} h ago';
  return '${t.year}-${t.month.toString().padLeft(2, '0')}-${t.day.toString().padLeft(2, '0')}';
}

/// Every sync of this device, and its copy running now.
class SyncsScreen extends StatelessWidget {
  const SyncsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final app = App.i;
    return Scaffold(
      appBar: AppBar(title: const Text('Sync runs')),
      floatingActionButton: FloatingActionButton.extended(
        icon: const Icon(Icons.add),
        label: const Text('New sync'),
        onPressed: () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => const SyncEditScreen())),
      ),
      body: StreamBuilder<void>(
        stream: app.syncs.changes,
        builder: (context, _) {
          final pairs = app.syncs.pairs;
          if (pairs.isEmpty) {
            return const Center(
              child: Padding(
                padding: EdgeInsets.all(32),
                child: Text('No syncs yet.', textAlign: TextAlign.center),
              ),
            );
          }
          return ListView(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 96),
            children: [
              for (final s in pairs)
                Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: _PairCard(pair: s),
                ),
            ],
          );
        },
      ),
    );
  }
}

class _PairCard extends StatelessWidget {
  const _PairCard({required this.pair});
  final SyncPair pair;

  @override
  Widget build(BuildContext context) {
    final app = App.i;
    final job = app.syncs.runningFor(pair);
    final t = Theme.of(context).textTheme;
    final muted = Theme.of(context).colorScheme.onSurfaceVariant;
    return Card(
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => SyncRunsScreen(pair: pair))),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 4, 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(child: Text(pair.name, style: t.titleMedium)),
                  PopupMenuButton<String>(
                    onSelected: (v) async {
                      if (v == 'edit') {
                        await Navigator.push(context, MaterialPageRoute<void>(builder: (_) => SyncEditScreen(pair: pair)));
                      } else if (v == 'delete' &&
                          await confirm(context, 'Delete ${pair.name}', 'Copies already made stay where they are.', ok: 'Delete')) {
                        await app.syncs.remove(pair);
                      }
                    },
                    itemBuilder: (_) => const [
                      PopupMenuItem(value: 'edit', child: Text('Edit')),
                      PopupMenuItem(value: 'delete', child: Text('Delete')),
                    ],
                  ),
                ],
              ),
              Text(
                '${_hostName(pair.srcHost)}: ${pair.sources.map((s) => s.shown).join(', ')}',
                style: t.bodySmall,
              ),
              Text('to ${_hostName(pair.dstHost)}  ${pair.dstDir}', style: t.bodySmall),
              const SizedBox(height: 6),
              if (job != null)
                _JobProgress(job: job)
              else
                Text(
                  [
                    if (pair.lastAt != null) '${pair.lastResult} · ${_ago(pair.lastAt!)}' else 'Never run',
                    if (pair.repeatMinutes > 0) 'every ${pair.repeatMinutes} min',
                    if (pair.lastCheck.isNotEmpty) 'checked: ${pair.lastCheck}',
                  ].join(' · '),
                  style: t.bodySmall?.copyWith(
                    color: pair.lastResult.startsWith('Failed') ? Theme.of(context).colorScheme.error : muted,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _JobProgress extends StatelessWidget {
  const _JobProgress({required this.job});
  final SyncJob job;

  @override
  Widget build(BuildContext context) {
    final pr = job.progress;
    final t = Theme.of(context).textTheme;
    // Checking sums counts files; copying counts bytes.
    final checking = job.checkOnly || pr.current.startsWith('Checking');
    final f = checking
        ? (pr.filesTotal > 0 ? pr.filesDone / pr.filesTotal : null)
        : (pr.bytesTotal > 0 ? pr.bytesDone / pr.bytesTotal : null);
    return Column(
      mainAxisSize: MainAxisSize.min, // in a bottom bar: only its own height
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(child: LinearProgressIndicator(value: f)),
            IconButton(tooltip: 'Stop', icon: const Icon(Icons.stop_circle_outlined), onPressed: job.cancel),
          ],
        ),
        Text(
          checking
              ? 'Checksums: ${pr.filesDone} of ${pr.filesTotal} files'
              : '${pr.runsDone + 1 > job.runs ? job.runs : pr.runsDone + 1} of ${job.runs} · '
                    '${humanBytes(pr.bytesDone)} of ${humanBytes(pr.bytesTotal)}',
          style: t.bodySmall,
        ),
        if (pr.current.isNotEmpty) Text(pr.current, style: t.bodySmall, overflow: TextOverflow.ellipsis),
        // iOS stops a copy soon after the app leaves the screen.
        if (Platform.isIOS) Text('Keep the app open until it ends.', style: t.bodySmall),
      ],
    );
  }
}

/// A new sync, or one changed.
class SyncEditScreen extends StatefulWidget {
  const SyncEditScreen({super.key, this.pair, this.srcHost, this.sources});
  final SyncPair? pair;

  /// A new sync of these, chosen in the file browser of [srcHost].
  final String? srcHost;
  final List<SyncSource>? sources;
  @override
  State<SyncEditScreen> createState() => _SyncEditScreenState();
}

class _SyncEditScreenState extends State<SyncEditScreen> {
  late final _name = TextEditingController(text: widget.pair?.name ?? '');
  late final _dstDir = TextEditingController(text: widget.pair?.dstDir ?? '');
  String? _src, _dst;

  @override
  void dispose() {
    _name.dispose();
    _dstDir.dispose();
    super.dispose();
  }
  late int _repeat = widget.pair?.repeatMinutes ?? 0;
  late bool _verify = widget.pair?.verify ?? true;
  late final List<SyncSource> _sources = [for (final s in widget.pair?.sources ?? const <SyncSource>[]) SyncSource.fromJson(s.toJson())];

  @override
  void initState() {
    super.initState();
    final hosts = App.i.store.hosts;
    _src = widget.pair?.srcHost ?? widget.srcHost ?? hosts.where((h) => webdaqForward(h) != null && h.startPath.isNotEmpty).firstOrNull?.id;
    // A drive near the source (the same group) first.
    final group = App.i.store.byId[_src]?.group;
    final drives = hosts.where((h) => h.shell && h.folders.isNotEmpty && !App.i.syncs.isDaq(h.id)).toList();
    _dst = widget.pair?.dstHost ?? (drives.where((h) => h.group == group).firstOrNull ?? drives.firstOrNull)?.id;
    if (widget.sources != null) _sources.addAll(widget.sources!);
    if (widget.pair == null) {
      final d = _dst == null ? null : App.i.store.byId[_dst];
      // Chosen in the file browser: the folder is the person's to pick.
      if (widget.sources == null && d != null && d.folders.isNotEmpty) _dstDir.text = d.folders.last.path;
      final h = _src == null ? null : App.i.store.byId[_src];
      if (widget.sources == null && h != null && h.startPath.startsWith('/')) _sources.add(SyncSource(path: h.startPath, kind: 'runs', into: 'data', label: 'Runs'));
    }
  }

  Future<String?> _browse(String? hostId, String start, {bool files = false}) async {
    final h = hostId == null ? null : App.i.store.byId[hostId];
    if (h == null) return null;
    return Navigator.push<String>(context, MaterialPageRoute(builder: (_) => FolderPicker(host: h, start: start, files: files)));
  }

  /// The runs and ROOT folders from the DAQ's own WebDAQ.
  Future<void> _fromWebDaq() async {
    final h = _src == null ? null : App.i.store.byId[_src];
    if (h == null || webdaqForward(h) == null) return;
    final f = await withWebDaq(context, h, (d) => d.folders());
    if (f == null || !mounted) return;
    setState(() {
      _sources.removeWhere((s) => s.label == 'Runs' || s.label == 'ROOT');
      _sources.insert(0, SyncSource(path: f.data, kind: 'runs', into: 'data', label: 'Runs'));
      if (f.root.isNotEmpty && !p.posix.isWithin(f.data, f.root) && f.root != f.data) {
        _sources.insert(1, SyncSource(path: f.root, kind: 'folder', into: 'root', label: 'ROOT'));
      }
    });
    toast(f.root.isEmpty ? 'Runs: ${f.data} (the ROOT files are in the run folders).' : 'Runs: ${f.data} · ROOT: ${f.root}');
  }

  Future<void> _add(String kind) async {
    final path = await _browse(_src, '', files: kind == 'file');
    if (path == null || !mounted) return;
    if (p.posix.normalize(path) == '/') {
      toast('Choose a folder inside /, not / itself.', error: true);
      return;
    }
    setState(() => _sources.add(SyncSource(path: path, kind: kind, into: kind == 'file' ? '' : p.posix.basename(path))));
  }

  Future<void> _save() async {
    final src = _src, dst = _dst;
    final dd = _dstDir.text.trim();
    if (dst != null && App.i.syncs.isDaq(dst)) {
      toast('The destination is a DAQ: choose a drive.', error: true);
      return;
    }
    if (src == null || dst == null || !dd.startsWith('/')) {
      toast('Choose both computers and the destination folder (a full path).', error: true);
      return;
    }
    if (_sources.isEmpty) {
      toast('Add what to copy.', error: true);
      return;
    }
    final pair = SyncPair(
      id: widget.pair?.id ?? 's${DateTime.now().microsecondsSinceEpoch}',
      name: _name.text.trim().isEmpty ? '${_hostName(src)} to ${p.posix.basename(dd)}' : _name.text.trim(),
      srcHost: src,
      dstHost: dst,
      dstDir: p.posix.normalize(dd),
      sources: _sources,
      repeatMinutes: _repeat,
      verify: _verify,
    )
      ..differs = widget.pair?.differs ?? []
      ..lastCheck = widget.pair?.lastCheck ?? ''
      ..lastAt = widget.pair?.lastAt
      ..lastResult = widget.pair?.lastResult ?? '';
    if (src == dst) {
      for (final s in pair.sources) {
        final to = pair.dstFor(s);
        if (s.path == to || p.posix.isWithin(s.path, to) || p.posix.isWithin(to, s.path)) {
          toast('${s.path} and its destination overlap.', error: true);
          return;
        }
      }
    }
    await App.i.syncs.put(pair);
    if (mounted) Navigator.pop(context, pair);
  }

  @override
  Widget build(BuildContext context) {
    final hosts = App.i.store.hosts;
    final t = Theme.of(context).textTheme;
    final muted = Theme.of(context).colorScheme.onSurfaceVariant;
    final srcHost = _src == null ? null : App.i.store.byId[_src];
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.pair == null ? 'New sync' : 'Edit sync'),
        actions: [Padding(padding: const EdgeInsets.only(right: 8), child: FilledButton(onPressed: _save, child: const Text('Save')))],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          TextField(controller: _name, decoration: const InputDecoration(labelText: 'Name')),
          const SizedBox(height: 20),
          Text('From (only read)', style: t.labelLarge),
          const SizedBox(height: 8),
          DropdownButtonFormField<String>(
            initialValue: hosts.any((h) => h.id == _src && h.shell) ? _src : null,
            decoration: const InputDecoration(labelText: 'Computer'),
            items: [for (final h in hosts) if (h.shell) DropdownMenuItem(value: h.id, child: Text(h.name))],
            onChanged: (v) => setState(() => _src = v),
          ),
          const SizedBox(height: 4),
          for (final (i, s) in _sources.indexed)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(s.isFile ? Icons.insert_drive_file_outlined : (s.kind == 'runs' ? Icons.folder_copy_outlined : Icons.folder_outlined)),
              title: Text(s.shown),
              subtitle: Text('${s.path}${s.only.isEmpty ? '' : ': ${s.only.join(', ')}'}\nto ${s.into.isEmpty ? '(the destination folder)' : '${s.into}/'}'),
              isThreeLine: true,
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (!s.isFile)
                    DropdownButton<String>(
                      value: s.files,
                      underline: const SizedBox.shrink(),
                      items: const [
                        DropdownMenuItem(value: 'all', child: Text('All')),
                        DropdownMenuItem(value: 'raw', child: Text('Raw')),
                        DropdownMenuItem(value: 'root', child: Text('ROOT')),
                      ],
                      onChanged: (v) => setState(() => s.files = v ?? 'all'),
                    ),
                  IconButton(tooltip: 'Remove', icon: const Icon(Icons.close), onPressed: () => setState(() => _sources.removeAt(i))),
                ],
              ),
            ),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              if (srcHost != null && webdaqForward(srcHost) != null)
                FilledButton.tonalIcon(icon: const Icon(Icons.auto_fix_high, size: 18), label: const Text('From WebDAQ'), onPressed: _fromWebDaq),
              OutlinedButton.icon(icon: const Icon(Icons.folder_copy_outlined, size: 18), label: const Text('Runs folder'), onPressed: () => _add('runs')),
              OutlinedButton.icon(icon: const Icon(Icons.folder_outlined, size: 18), label: const Text('Folder'), onPressed: () => _add('folder')),
              OutlinedButton.icon(icon: const Icon(Icons.insert_drive_file_outlined, size: 18), label: const Text('File'), onPressed: () => _add('file')),
            ],
          ),
          const SizedBox(height: 24),
          Text('To (nothing there is deleted or replaced)', style: t.labelLarge),
          const SizedBox(height: 8),
          // A DAQ is never a destination.
          DropdownButtonFormField<String>(
            initialValue: hosts.any((h) => h.id == _dst && h.shell && !App.i.syncs.isDaq(h.id)) ? _dst : null,
            decoration: const InputDecoration(labelText: 'Computer'),
            items: [
              for (final h in hosts)
                if (h.shell && !App.i.syncs.isDaq(h.id)) DropdownMenuItem(value: h.id, child: Text(h.name)),
            ],
            onChanged: (v) => setState(() => _dst = v),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(child: TextField(controller: _dstDir, decoration: const InputDecoration(labelText: 'Folder'))),
              const SizedBox(width: 8),
              OutlinedButton(
                onPressed: () async {
                  final picked = await _browse(_dst, _dstDir.text.trim());
                  if (picked != null) setState(() => _dstDir.text = picked);
                },
                child: const Text('Browse'),
              ),
            ],
          ),
          const SizedBox(height: 24),
          DropdownButtonFormField<int>(
            initialValue: _repeat,
            decoration: const InputDecoration(labelText: 'Repeat'),
            items: const [
              DropdownMenuItem(value: 0, child: Text('Only when I press Copy')),
              DropdownMenuItem(value: 10, child: Text('Every 10 min while the app is open')),
              DropdownMenuItem(value: 30, child: Text('Every 30 min while the app is open')),
              DropdownMenuItem(value: 60, child: Text('Every hour while the app is open')),
            ],
            onChanged: (v) => setState(() => _repeat = v ?? 0),
          ),
          const SizedBox(height: 8),
          Text('Repeats run while both computers are connected, and leave out the run being taken.', style: t.bodySmall?.copyWith(color: muted)),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Check checksums after copying'),
            value: _verify,
            onChanged: (v) => setState(() => _verify = v),
          ),
        ],
      ),
    );
  }
}

/// Choose a folder on [host].
class FolderPicker extends StatefulWidget {
  const FolderPicker({super.key, required this.host, this.start = '', this.files = false});
  final Host host;
  final String start;

  /// Choose a file (a tap on it) instead of a folder.
  final bool files;
  @override
  State<FolderPicker> createState() => _FolderPickerState();
}

class _FolderPickerState extends State<FolderPicker> {
  String _path = '';
  List<String> _dirs = [];
  List<String> _files = [];
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      final s = await _sftp(context, widget.host);
      if (s == null) {
        if (mounted) setState(() => _loading = false);
        return;
      }
      var start = widget.start.startsWith('/') ? widget.start : '';
      try {
        if (start.isEmpty) start = await s.absolute('.');
      } catch (_) {
        start = '/';
      }
      await _open(start);
    });
  }

  Future<void> _open(String path) async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final s = await App.i.connections.sftp(widget.host);
      final all = [for (final e in await s.listdir(path)) if (e.filename != '.' && e.filename != '..' && !e.filename.startsWith('.')) e];
      final names = [for (final e in all) if (e.attr.isDirectory) e.filename]..sort(naturalCompare);
      final files = [for (final e in all) if (!e.attr.isDirectory && widget.files) e.filename]..sort(naturalCompare);
      if (!mounted) return;
      setState(() {
        _path = path;
        _dirs = names;
        _files = files;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e is SftpStatusError ? e.message : '$e';
        _path = path;
        _dirs = [];
        _files = [];
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.host.name),
        actions: [
          if (!widget.files)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: FilledButton(
                onPressed: _path.isEmpty || _error != null ? null : () => Navigator.pop(context, _path),
                child: const Text('Choose'),
              ),
            ),
        ],
      ),
      body: Column(
        children: [
          ListTile(
            leading: const Icon(Icons.arrow_upward),
            title: Text(_path.isEmpty ? '…' : _path, overflow: TextOverflow.ellipsis),
            onTap: _path == '/' || _path.isEmpty ? null : () => _open(p.posix.dirname(_path)),
          ),
          for (final f in widget.host.folders)
            ListTile(
              dense: true,
              leading: const Icon(Icons.folder_shared_outlined),
              title: Text(f.label),
              subtitle: Text(f.path),
              onTap: () => _open(f.path),
            ),
          const Divider(height: 1),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : _error != null
                ? Center(child: Text(_error!))
                : ListView(
                    children: [
                      for (final d in _dirs)
                        ListTile(
                          leading: const Icon(Icons.folder_outlined),
                          title: Text(d),
                          onTap: () => _open(p.posix.join(_path, d)),
                        ),
                      for (final f in _files)
                        ListTile(
                          leading: const Icon(Icons.insert_drive_file_outlined),
                          title: Text(f),
                          onTap: () => Navigator.pop(context, p.posix.join(_path, f)),
                        ),
                      if (_dirs.isEmpty && _files.isEmpty)
                        Padding(padding: const EdgeInsets.all(24), child: Center(child: Text(widget.files ? 'Empty.' : 'No folders.'))),
                    ],
                  ),
          ),
        ],
      ),
    );
  }
}

/// Everything a sync copies, what each run or file needs, and the copy.
class SyncRunsScreen extends StatefulWidget {
  const SyncRunsScreen({super.key, required this.pair});
  final SyncPair pair;
  @override
  State<SyncRunsScreen> createState() => _SyncRunsScreenState();
}

class _SyncRunsScreenState extends State<SyncRunsScreen> {
  List<SourceUnits>? _found;

  /// Chosen units, as "source path|unit name".
  final _chosen = <String>{};
  bool _comparing = false;
  int _compared = 0;
  String? _error;
  StreamSubscription<void>? _sub;
  JobState? _seen;

  SyncPair get pair => widget.pair;
  static String _key(SyncSource s, RunInfo u) => '${s.kind}:${s.path}|${u.name}';

  @override
  void initState() {
    super.initState();
    // When a copy ends, compare again: the list shows what is there now.
    _sub = App.i.syncs.changes.listen((_) {
      final j = App.i.syncs.jobs.where((j) => j.pair.id == pair.id).firstOrNull;
      if (j != null && _seen != null && _seen != j.state && !j.running) _compare();
      _seen = j?.state;
      if (mounted) setState(() {});
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => _compare());
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  Future<void> _compare() async {
    if (_comparing || !mounted) return;
    final src = App.i.store.byId[pair.srcHost], dst = App.i.store.byId[pair.dstHost];
    if (src == null || dst == null) {
      setState(() => _error = 'A computer of this sync is no longer in the list.');
      return;
    }
    setState(() {
      _comparing = true;
      _error = null;
      _compared = 0;
    });
    // Connect both first, one at a time, so questions come in order.
    if (await _sftp(context, src) == null || !mounted || await _sftp(context, dst) == null || !mounted) {
      if (mounted) setState(() => _comparing = false);
      return;
    }
    // Which run the DAQ is taking now, when it has a WebDAQ.
    if (webdaqForward(src) != null) await withWebDaq(null, src, (d) => d.status());
    try {
      final found = await App.i.syncs.compare(
        pair,
        onRun: (done, _) {
          if (mounted) setState(() => _compared = done);
        },
      );
      if (!mounted) return;
      setState(() {
        _found = found;
        _chosen
          ..clear()
          ..addAll(App.i.syncs.pending(pair, found).map((c) => _key(c.$1, c.$2)));
      });
    } catch (e) {
      if (mounted) setState(() => _error = e is SftpStatusError ? e.message : '$e');
    } finally {
      if (mounted) setState(() => _comparing = false);
    }
  }

  static bool _copyable(RunInfo u) => u.state == RunSync.missing || u.state == RunSync.partial;

  /// Chosen, copyable, and not the run being taken.
  List<(SyncSource, RunInfo)> get _picked {
    final found = _found ?? const <SourceUnits>[];
    return [
      for (final g in found)
        for (final u in g.units)
          if (_copyable(u) && _chosen.contains(_key(g.source, u)) && !App.i.syncs.heldBack(pair, found, u)) (g.source, u),
    ];
  }

  void _choose(String how) => setState(() {
    _chosen.clear();
    final found = _found ?? const <SourceUnits>[];
    if (how == 'pending') _chosen.addAll(App.i.syncs.pending(pair, found).map((c) => _key(c.$1, c.$2)));
    if (how == 'all') {
      for (final g in found) {
        _chosen.addAll([for (final u in g.units) if (_copyable(u) && !App.i.syncs.heldBack(pair, found, u)) _key(g.source, u)]);
      }
    }
  });

  /// Compares checksums of everything already copied (not held back).
  void _verify() {
    final found = _found ?? const <SourceUnits>[];
    final units = [
      for (final g in found)
        for (final u in g.units)
          if (u.toSend.length < u.files.length) (g.source, u),
    ];
    if (units.isEmpty) {
      toast('Nothing copied yet.');
      return;
    }
    App.i.syncs.verifyCopies(pair, units, found: found);
  }

  @override
  Widget build(BuildContext context) {
    final job = App.i.syncs.runningFor(pair);
    final last = App.i.syncs.jobs.where((j) => j.pair.id == pair.id).firstOrNull;
    final found = _found;
    final scheme = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    final picked = _picked;
    final bytes = picked.fold<int>(0, (a, c) => a + c.$2.bytesToSend);

    return Scaffold(
      appBar: AppBar(
        title: Text(pair.name),
        actions: [
          IconButton(tooltip: 'Compare again', icon: const Icon(Icons.refresh), onPressed: _comparing || job != null ? null : _compare),
          PopupMenuButton<String>(
            enabled: found != null && job == null,
            onSelected: (v) => v == 'verify' ? _verify() : _choose(v),
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'all', child: Text('Choose all with something missing')),
              PopupMenuItem(value: 'none', child: Text('Choose none')),
              PopupMenuDivider(),
              PopupMenuItem(value: 'verify', child: Text('Verify copies (checksums)')),
            ],
          ),
        ],
      ),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
          child: job != null
              ? _JobProgress(job: job)
              : Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (last != null && (last.state == JobState.failed || (last.checkOnly && last.error != null)))
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: Text(
                          last.error ?? 'Failed',
                          style: TextStyle(color: last.state == JobState.failed || last.differs > 0 ? scheme.error : null),
                        ),
                      ),
                    FilledButton.icon(
                      icon: const Icon(Icons.sync),
                      label: Text(
                        picked.isEmpty
                            ? (found == null ? 'Copy' : 'Nothing to copy')
                            : 'Copy ${picked.length} · ${humanBytes(bytes)}',
                      ),
                      onPressed: picked.isEmpty || _comparing ? null : () => App.i.syncs.send(pair, picked),
                    ),
                  ],
                ),
        ),
      ),
      body: _error != null
          ? Center(child: Padding(padding: const EdgeInsets.all(24), child: Text(_error!, textAlign: TextAlign.center)))
          : found == null
          ? Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const CircularProgressIndicator(),
                  const SizedBox(height: 12),
                  Text(_compared == 0 ? 'Comparing…' : 'Comparing… $_compared'),
                ],
              ),
            )
          : ListView(
              children: [
                for (final g in found) ...[
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
                    child: Text(
                      '${g.source.shown} · ${g.source.path}'
                      '${g.error == null ? ' · ${g.units.where(_copyable).length} of ${g.units.length} to copy' : ''}',
                      style: t.labelLarge?.copyWith(color: scheme.onSurfaceVariant),
                    ),
                  ),
                  if (g.error != null)
                    Padding(padding: const EdgeInsets.fromLTRB(16, 4, 16, 8), child: Text(g.error!, style: TextStyle(color: scheme.error))),
                  if (g.error == null && g.units.isEmpty)
                    const Padding(padding: EdgeInsets.fromLTRB(16, 4, 16, 8), child: Text('Empty.')),
                  // Newest first: runs are numbered.
                  for (final u in g.units.reversed) _unitTile(g.source, u, job != null, found, scheme),
                ],
              ],
            ),
    );
  }

  Widget _unitTile(SyncSource s, RunInfo u, bool busy, List<SourceUnits> found, ColorScheme scheme) {
    final hold = App.i.syncs.holdReason(pair, found, u);
    final conflicts = u.conflicts.isEmpty ? '' : ' · ${u.conflicts.length} differ on the drive, kept';
    final links = u.links == 0 ? '' : ' · ${u.links} link${u.links == 1 ? '' : 's'} not copied';
    final dir = pair.dstFor(s);
    final damaged = u.files.where((f) => pair.differs.contains(p.posix.join(dir, f.rel))).length;
    final (label, color) = switch (u.state) {
      _ when damaged > 0 => ('${damaged == 1 ? '1 file differs' : '$damaged files differ'} from the source (checksum), kept$links', bad(context)),
      RunSync.same => ('Copied$links', good(context)),
      RunSync.conflict => ('${u.conflicts.length == 1 ? '1 file differs' : '${u.conflicts.length} files differ'} on the drive, kept$links', bad(context)),
      _ when hold != null => ('$hold · ${humanBytes(u.bytesToSend)}', warn(context)),
      RunSync.missing => ('New · ${humanBytes(u.bytes)}$links', scheme.primary),
      RunSync.partial => ('${u.toSend.length} of ${u.files.length} files missing · ${humanBytes(u.bytesToSend)}$conflicts$links', scheme.primary),
    };
    final copyable = u.state == RunSync.missing || u.state == RunSync.partial;
    // Held back: it may still be written, and a copy is never replaced.
    final can = copyable && !busy && hold == null;
    final k = _key(s, u);
    return CheckboxListTile(
      value: copyable ? (_chosen.contains(k) && hold == null) : u.state == RunSync.same,
      onChanged: can ? (v) => setState(() => v == true ? _chosen.add(k) : _chosen.remove(k)) : null,
      title: Text(u.name),
      subtitle: Text(label, style: TextStyle(color: color)),
      secondary: u.isFile ? null : Text('${u.files.length} files', style: Theme.of(context).textTheme.bodySmall),
      controlAffinity: ListTileControlAffinity.leading,
    );
  }
}
