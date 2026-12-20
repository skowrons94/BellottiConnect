import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../app.dart';
import '../experiment_book.dart';
import '../experiments.dart';
import '../model.dart';
import 'sync_screen.dart';
import 'tones.dart';

/// The experiments on each DAQ, their copies on the LUNA drives, what is
/// missing, and a sync of raw data, ROOT files or both.
class ExperimentsScreen extends StatefulWidget {
  const ExperimentsScreen({super.key});
  @override
  State<ExperimentsScreen> createState() => _ExperimentsScreenState();
}

String _runs(List<int> r) => r.length == 1 ? 'run ${r.single}' : '${r.length} runs (${runRanges(r, max: 3)})';

class _ExperimentsScreenState extends State<ExperimentsScreen> {
  bool _showHidden = false;

  /// Run numbers read from each experiment's database (this session only).
  final _dbRuns = <String, List<int>?>{};
  final _what = <String, String>{};

  ExperimentBook get book => App.i.experiments;
  List<Host> get _daqs => [for (final h in App.i.store.hosts) if (h.shell && App.i.syncs.isDaq(h.id)) h];
  List<Host> get _drives => [for (final h in App.i.store.hosts) if (h.shell && h.folders.isNotEmpty && !App.i.syncs.isDaq(h.id)) h];

  Future<void> _scan(Host h) async {
    if (await withHost(context, h, () => App.i.connections.sftp(h)) == null) return;
    final r = await book.scan(h.id);
    if (r.error != null) toast(r.error!, error: true);
  }

  Future<Host?> _pickDrive() async {
    final drives = _drives;
    if (drives.length == 1) return drives.single;
    return showDialog<Host>(
      context: context,
      builder: (c) => SimpleDialog(
        title: const Text('Look on'),
        children: [
          for (final d in drives)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(c, d),
              child: Text('${d.name} · ${d.folders.map((f) => f.label).join(', ')}'),
            ),
        ],
      ),
    );
  }

  Future<void> _findCopies(Host daq) async {
    final d = await _pickDrive();
    if (d == null || !mounted) return;
    if (await withHost(context, d, () => App.i.connections.sftp(d)) == null) return;
    try {
      App.i.busy.value = 'Looking on ${d.name}…';
      final n = await book.findCopies(daq.id, d.id, [for (final f in d.folders) f.path]);
      toast(n == 0 ? 'No copies found on ${d.name}.' : '$n found on ${d.name}.');
    } catch (e) {
      toast('$e', error: true);
    } finally {
      App.i.busy.value = null;
    }
  }

  Future<void> _chooseCopy(Host daq, Experiment e) async {
    final d = await _pickDrive();
    if (d == null || !mounted) return;
    final start = book.copies[ExperimentBook.key(daq.id, e.path)]?.path ?? (d.folders.isEmpty ? '' : d.folders.last.path);
    final path = await Navigator.push<String>(context, MaterialPageRoute(builder: (_) => FolderPicker(host: d, start: start)));
    if (path == null) return;
    await book.setCopy(daq.id, e, d.id, path);
  }

  Future<void> _checkDb(Host daq, Experiment e) async {
    final k = ExperimentBook.key(daq.id, e.path);
    try {
      final side = await book.side(daq.id);
      final runs = await databaseRuns(side, e, Directory.systemTemp);
      setState(() => _dbRuns[k] = runs);
      if (runs == null) toast('The run database could not be read now.');
    } catch (err) {
      toast('$err', error: true);
    }
  }

  Future<void> _sync(Host daq, Experiment e, CopyPlace copy) async {
    final k = ExperimentBook.key(daq.id, e.path);
    final files = _what[k] ?? 'all';
    final pair = ExperimentBook.pairFor(daq.id, e, copy, files);
    final old = App.i.syncs.pairs.where((x) => x.id == pair.id).firstOrNull;
    if (old != null) {
      pair
        ..repeatMinutes = old.repeatMinutes
        ..verify = old.verify
        ..differs = old.differs
        ..lastAt = old.lastAt
        ..lastResult = old.lastResult;
    }
    await App.i.syncs.put(pair);
    if (mounted) await Navigator.push(context, MaterialPageRoute<void>(builder: (_) => SyncRunsScreen(pair: pair)));
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final muted = Theme.of(context).colorScheme.onSurfaceVariant;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Experiments'),
        actions: [
          PopupMenuButton<String>(
            onSelected: (_) => setState(() => _showHidden = !_showHidden),
            itemBuilder: (_) => [CheckedPopupMenuItem(value: 'hidden', checked: _showHidden, child: const Text('Hidden ones'))],
          ),
        ],
      ),
      body: StreamBuilder<void>(
        stream: App.i.changes,
        builder: (context, _) => ListView(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 24),
          children: [
            for (final h in _daqs) ...[
              Padding(
                padding: const EdgeInsets.fromLTRB(4, 16, 0, 4),
                child: Row(
                  children: [
                    Expanded(child: Text(h.name.toUpperCase(), style: t.labelLarge?.copyWith(color: Theme.of(context).colorScheme.primary))),
                    if (book.scanning(h.id))
                      const Padding(padding: EdgeInsets.all(12), child: SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)))
                    else
                      IconButton(tooltip: 'Scan', icon: const Icon(Icons.refresh), onPressed: () => _scan(h)),
                    if (_drives.isNotEmpty && (book.scans[h.id]?.found.isNotEmpty ?? false))
                      IconButton(tooltip: 'Find the copies', icon: const Icon(Icons.manage_search), onPressed: () => _findCopies(h)),
                  ],
                ),
              ),
              ..._experiments(h, t, muted),
            ],
          ],
        ),
      ),
    );
  }

  List<Widget> _experiments(Host h, TextTheme t, Color muted) {
    final s = book.scans[h.id];
    if (s == null) {
      return [
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
          child: Text(book.scanning(h.id) ? 'Looking…' : 'Not scanned yet.', style: t.bodySmall?.copyWith(color: muted)),
        ),
      ];
    }
    final list = [for (final e in s.found) if (_showHidden || !book.hidden.contains(ExperimentBook.key(h.id, e.path))) e];
    return [
      if (s.error != null) Padding(padding: const EdgeInsets.fromLTRB(4, 0, 4, 8), child: Text(s.error!, style: TextStyle(color: bad(context)))),
      if (s.partial) Padding(padding: const EdgeInsets.fromLTRB(4, 0, 4, 8), child: Text('Scan stopped early: too many folders.', style: t.bodySmall?.copyWith(color: warn(context)))),
      if (list.isEmpty) Padding(padding: const EdgeInsets.fromLTRB(4, 0, 4, 8), child: Text('None found.', style: t.bodySmall?.copyWith(color: muted))),
      for (final e in list) _card(h, e, t, muted),
    ];
  }

  Widget _card(Host daq, Experiment e, TextTheme t, Color muted) {
    final k = ExperimentBook.key(daq.id, e.path);
    final copy = book.copies[k];
    final db = _dbRuns[k];
    final check = checkRuns(e, copy == null ? null : Experiment(path: copy.path, runs: copy.runs), dbRuns: db ?? const []);
    final drive = copy == null ? null : App.i.store.byId[copy.host];
    final lines = <(String, Color)>[];
    if (copy != null) {
      lines.add((
        check.missing.isEmpty ? 'All ${e.runs.length} runs there' : 'Not there: ${_runs(check.missing)}',
        check.missing.isEmpty ? good(context) : warn(context),
      ));
      if (check.onlyCopy.isNotEmpty) lines.add(('Only on the copy: ${_runs(check.onlyCopy)}', muted));
    }
    if (db != null) {
      lines.add((
        check.noFolder.isEmpty ? 'Every run in the database has its folder' : 'In the database, no folder here: ${_runs(check.noFolder)}',
        check.noFolder.isEmpty ? good(context) : bad(context),
      ));
    }
    final hidden = book.hidden.contains(k);
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 10, 4, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(e.shown, style: t.titleMedium),
                      Text(
                        '${e.path} · ${e.runs.isEmpty ? 'no runs' : _runs(e.runs)}',
                        style: t.bodySmall?.copyWith(color: muted),
                      ),
                    ],
                  ),
                ),
                PopupMenuButton<String>(
                  onSelected: (v) => switch (v) {
                    'copy' => _chooseCopy(daq, e),
                    'db' => _checkDb(daq, e),
                    _ => book.setHidden(daq.id, e, !hidden),
                  },
                  itemBuilder: (_) => [
                    const PopupMenuItem(value: 'copy', child: Text('Choose the copy…')),
                    if (e.hasDb) const PopupMenuItem(value: 'db', child: Text('Check the run database')),
                    PopupMenuItem(value: 'hide', child: Text(hidden ? 'Show' : 'Hide')),
                  ],
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              copy == null ? 'No copy found' : '${drive?.name ?? copy.host} · ${copy.path}',
              style: t.bodyMedium?.copyWith(color: copy == null ? warn(context) : null),
            ),
            for (final (text, color) in lines) Text(text, style: t.bodySmall?.copyWith(color: color)),
            if (copy != null) ...[
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  SegmentedButton<String>(
                    showSelectedIcon: false,
                    segments: const [
                      ButtonSegment(value: 'raw', label: Text('Raw')),
                      ButtonSegment(value: 'root', label: Text('ROOT')),
                      ButtonSegment(value: 'all', label: Text('Both')),
                    ],
                    selected: {_what[k] ?? 'all'},
                    onSelectionChanged: (v) => setState(() => _what[k] = v.first),
                  ),
                  FilledButton.tonalIcon(
                    icon: const Icon(Icons.sync, size: 18),
                    label: const Text('Sync'),
                    onPressed: () => _sync(daq, e, copy),
                  ),
                ],
              ),
            ] else
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: OutlinedButton(onPressed: () => _chooseCopy(daq, e), child: const Text('Choose the copy…')),
              ),
          ],
        ),
      ),
    );
  }
}
