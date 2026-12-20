import 'dart:io';

import 'package:dartssh2/dartssh2.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../app.dart';
import '../model.dart';
import '../ssh.dart';
import '../store.dart';
import '../sync.dart';
import '../syncs.dart';
import '../transfer.dart';
import 'sync_screen.dart';

/// Browse a computer's files; download files or whole folders, upload.
/// There is no delete or rename: the data on these computers are not to be
/// touched from here.
class FilesScreen extends StatefulWidget {
  const FilesScreen({super.key, required this.host, this.path});
  final Host host;

  /// Where to open instead of the host's start folder.
  final String? path;

  @override
  State<FilesScreen> createState() => _FilesScreenState();
}

class _FilesScreenState extends State<FilesScreen> {
  String _path = '';
  String _home = '';
  List<SftpName> _entries = [];
  bool _loading = true;
  String? _error;
  bool _showHidden = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _open());
  }

  /// The connection's SFTP session (a new one after a reconnect).
  /// Errors become a message (null), never an endless spinner.
  bool _noted = false;

  Future<SftpClient?> _client() async {
    final conns = App.i.connections;
    if (conns.isConnected(widget.host.id)) {
      try {
        return await conns.sftp(widget.host);
      } catch (e) {
        toast(e is ConnectError ? e.message : 'Files on ${widget.host.name}: $e', error: true);
        return null;
      }
    }
    if (!mounted) return null;
    return withHost(context, widget.host, () => conns.sftp(widget.host));
  }

  Future<void> _open() async {
    if (!mounted) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    final sftp = await _client();
    if (sftp == null) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = 'Not connected.';
        });
      }
      return;
    }
    try {
      _home = await sftp.absolute('.');
      // Where this person was last, unless a folder button was pressed.
      var start = (widget.path ?? App.i.store.lastPath(widget.host.id) ?? widget.host.startPath).trim();
      if (start.startsWith('~')) start = start.substring(1).replaceFirst(RegExp('^/'), '');
      final want = start.isEmpty ? _home : (start.startsWith('/') ? start : p.posix.join(_home, start));
      try {
        await sftp.listdir(want);
        _path = want;
      } catch (_) {
        _path = _home;
      }
    } catch (e) {
      _path = '/';
    }
    await _list(_path);
  }

  Future<void> _list(String path) async {
    if (!mounted) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final sftp = await _client();
      if (sftp == null) throw ConnectError('Not connected.');
      final all = await sftp.listdir(path);
      all.removeWhere((e) => e.filename == '.' || e.filename == '..');
      final linkDirs = <String>{};
      for (final e in all.where((e) => e.attr.isSymbolicLink)) {
        try {
          if ((await sftp.stat(p.posix.join(path, e.filename))).isDirectory) linkDirs.add(e.filename);
        } catch (_) {}
      }
      all.sort((a, b) {
        bool isDir(SftpName e) => e.attr.isDirectory || linkDirs.contains(e.filename);
        final da = isDir(a), db = isDir(b);
        if (da != db) return da ? -1 : 1;
        return naturalCompare(a.filename, b.filename); // run999 before run1000
      });
      if (!_noted) {
        _noted = true;
        App.i.syncs.noteMachine(widget.host.id, SftpSide(sftp)); // a DAQ's identity
      }
      if (!mounted) return;
      setState(() {
        if (path != _path) _chosen.clear();
        App.i.store.setLastPath(widget.host.id, path);
        _linkDirs = linkDirs;
        _path = path;
        _entries = all;
        _loading = false;
      });
    } catch (e) {
      // A session that broke is replaced on the next try (Retry).
      if (e is! SftpStatusError) App.i.connections.dropSftp(widget.host);
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e is SftpStatusError ? '$path: ${e.message}' : '$e';
      });
    }
  }

  Set<String> _linkDirs = {};

  /// Entries chosen with a long press or a right click (names in [_path]).
  final _chosen = <String>{};

  void _toggle(SftpName e) =>
      setState(() => _chosen.contains(e.filename) ? _chosen.remove(e.filename) : _chosen.add(e.filename));

  Future<void> _downloadChosen() async {
    final sftp = await _client();
    if (sftp == null) return;
    final dir = await _downloadDir();
    if (dir == null) return;
    for (final n in _chosen) {
      App.i.transfers.download(sftp, p.posix.join(_path, n), dir);
    }
    toast('Downloading ${_chosen.length} to $dir');
    setState(_chosen.clear);
  }

  /// A new sync of the chosen entries to another computer, then its list.
  Future<void> _syncChosen() async {
    final chosen = [for (final e in _entries) if (_chosen.contains(e.filename)) e];
    // Run folders stay runs: the run being taken and the newest are held back.
    // A linked folder stays a folder source (runs leave links out).
    final runs = [for (final e in chosen) if (e.attr.isDirectory && runNumber(e.filename) != null) e.filename];
    final sources = [
      if (runs.isNotEmpty) SyncSource(path: _path, kind: 'runs', into: p.posix.basename(_path), only: runs),
      for (final e in chosen)
        if (!runs.contains(e.filename))
          _isDir(e)
              ? SyncSource(path: p.posix.join(_path, e.filename), kind: 'folder', into: e.filename)
              : SyncSource(path: p.posix.join(_path, e.filename), kind: 'file'),
    ];
    final pair = await Navigator.push<SyncPair>(
      context,
      MaterialPageRoute(
        builder: (_) => SyncEditScreen(srcHost: widget.host.id, sources: sources),
      ),
    );
    if (pair == null || !mounted) return;
    setState(_chosen.clear);
    await Navigator.push(context, MaterialPageRoute<void>(builder: (_) => SyncRunsScreen(pair: pair)));
  }

  bool _isDir(SftpName e) => e.attr.isDirectory || _linkDirs.contains(e.filename);

  Future<String?> _downloadDir() async {
    if (isMobile) return (await AppStore.mobileDownloads()).path;
    final store = App.i.store;
    final last = store.prefs['downloadDir'] as String?;
    final dir =
        await // Desktop only, where it returns a usable path.
        // ignore: deprecated_member_use
        FilePicker.getDirectoryPath(
          dialogTitle: 'Download into…',
          initialDirectory: last ?? (await getDownloadsDirectory())?.path,
        );
    if (dir != null) await store.setPref('downloadDir', dir);
    return dir;
  }

  Future<void> _download(SftpName e, {bool ask = false}) async {
    // A tap on a phone: said first (a ROOT file can be GBs over the VPN).
    if (ask && isMobile && !_isDir(e)) {
      if (!await confirm(context, 'Download', '${e.filename} · ${humanBytes(e.attr.size ?? 0)}', ok: 'Download')) return;
    }
    final sftp = await _client();
    if (sftp == null) return;
    final dir = await _downloadDir();
    if (dir == null) return;
    App.i.transfers.download(sftp, p.posix.join(_path, e.filename), dir);
    toast(isMobile ? 'Downloading ${e.filename}. Share it from Transfers when done.' : 'Downloading ${e.filename} to $dir');
  }

  Future<void> _uploadFiles() async {
    final picked = await FilePicker.pickFiles(dialogTitle: 'Upload to $_path');
    if (picked.isEmpty) return;
    final paths = <String>[];
    for (final f in picked) {
      final path = f.path;
      if (path != null) {
        paths.add(path);
      } else {
        // A file the system only hands out as a stream (Android): copy it first.
        final tmp = Directory(p.join((await getTemporaryDirectory()).path, 'upload'));
        await tmp.create(recursive: true);
        final local = p.join(tmp.path, f.name);
        await f.xFile.saveTo(local);
        paths.add(local);
      }
    }
    await _upload(paths);
  }

  Future<void> _uploadFolder() async {
    final dir =
        await // Desktop only, where it returns a usable path.
        // ignore: deprecated_member_use
        FilePicker.getDirectoryPath(dialogTitle: 'Upload a folder to $_path');
    if (dir != null) await _upload([dir]);
  }

  /// Whether this computer is a DAQ (also under another entry): nothing
  /// is ever written there from here.
  Future<bool> _refuseDaq(SftpClient sftp) async {
    if (_daq || await App.i.syncs.isDaqMachine(SftpSide(sftp))) {
      toast('This computer is a DAQ: nothing is written there from here.', error: true);
      return true;
    }
    return false;
  }

  Future<void> _upload(List<String> locals) async {
    final sftp = await _client();
    if (sftp == null || await _refuseDaq(sftp)) return;
    // Files already there are kept: an upload only adds (it says which).
    final t = App.i.transfers.upload(sftp, locals, _path);
    final dir = _path;
    App.i.transfers.changes.firstWhere((_) => t.state != TransferState.running).then((_) {
      if (mounted && _path == dir) _list(dir);
    });
  }

  Future<void> _mkdir() async {
    final name = await askText(context, title: 'New folder', label: 'Name in $_path', ok: 'Create');
    if (name == null || name.trim().isEmpty) return;
    try {
      final sftp = await _client();
      if (sftp == null || await _refuseDaq(sftp)) return;
      await sftp.mkdir(p.posix.join(_path, name.trim()));
      await _list(_path);
    } catch (e) {
      toast('$e', error: true);
    }
  }

  Future<void> _goTo() async {
    final path = await askText(context, title: 'Go to folder', label: 'Path', initial: _path, ok: 'Go');
    if (path != null && path.trim().isNotEmpty) {
      final t = path.trim();
      await _list(t.startsWith('/') ? t : p.posix.join(_home, t));
    }
  }

  bool get _daq => App.i.syncs.isDaq(widget.host.id);

  bool get _saved => App.i.store.places(widget.host.id).contains(_path);
  Future<void> _toggleSaved() async {
    final store = App.i.store;
    final list = store.places(widget.host.id);
    _saved ? list.remove(_path) : list.add(_path);
    await store.setPlaces(widget.host.id, list);
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final visible = _showHidden ? _entries : _entries.where((e) => !e.filename.startsWith('.')).toList();
    final parent = p.posix.dirname(_path);
    final choosing = _chosen.isNotEmpty;
    return Scaffold(
      appBar: choosing
          ? AppBar(
              leading: IconButton(
                tooltip: 'Clear',
                icon: const Icon(Icons.close),
                onPressed: () => setState(_chosen.clear),
              ),
              title: Text('${_chosen.length} chosen'),
              actions: [
                IconButton(
                  tooltip: 'All',
                  icon: const Icon(Icons.select_all),
                  onPressed: () => setState(() => _chosen.addAll(visible.map((e) => e.filename))),
                ),
                IconButton(tooltip: 'Download', icon: const Icon(Icons.download), onPressed: _downloadChosen),
                IconButton(tooltip: 'Sync to another computer', icon: const Icon(Icons.sync), onPressed: _syncChosen),
              ],
            )
          : AppBar(
              title: Text(widget.host.name),
              actions: [
                IconButton(
                  tooltip: _saved ? 'Remove from the card' : 'Save on the card',
                  icon: Icon(_saved ? Icons.star : Icons.star_border),
                  onPressed: _path.isEmpty ? null : _toggleSaved,
                ),
                // A DAQ's files are not changed from here: no upload, no new folder.
                if (!_daq)
                  IconButton(tooltip: 'Upload files', icon: const Icon(Icons.upload_file), onPressed: _uploadFiles),
                if (!isMobile && !_daq)
                  IconButton(
                    tooltip: 'Upload a folder',
                    icon: const Icon(Icons.drive_folder_upload),
                    onPressed: _uploadFolder,
                  ),
                PopupMenuButton<String>(
                  onSelected: (v) {
                    switch (v) {
                      case 'mkdir':
                        _mkdir();
                      case 'goto':
                        _goTo();
                      case 'home':
                        _list(_home);
                      case 'hidden':
                        setState(() => _showHidden = !_showHidden);
                      case 'copy':
                        Clipboard.setData(ClipboardData(text: _path));
                        toast('Copied $_path');
                    }
                  },
                  itemBuilder: (_) => [
                    if (!_daq) const PopupMenuItem(value: 'mkdir', child: Text('New folder')),
                    const PopupMenuItem(value: 'goto', child: Text('Go to folder…')),
                    const PopupMenuItem(value: 'home', child: Text('Home folder')),
                    const PopupMenuItem(value: 'copy', child: Text('Copy this path')),
                    CheckedPopupMenuItem(value: 'hidden', checked: _showHidden, child: const Text('Hidden files')),
                  ],
                ),
              ],
            ),
      body: Column(
        children: [
          Material(
            color: Theme.of(context).colorScheme.surfaceContainerHighest,
            child: Row(
              children: [
                IconButton(
                  tooltip: 'Up',
                  icon: const Icon(Icons.arrow_upward),
                  onPressed: _path == '/' || _path.isEmpty ? null : () => _list(parent),
                ),
                Expanded(
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    reverse: true,
                    child: Text(_path, style: const TextStyle(fontFamily: 'monospace')),
                  ),
                ),
                IconButton(tooltip: 'Refresh', icon: const Icon(Icons.refresh), onPressed: () => _list(_path)),
              ],
            ),
          ),
          if (_loading) const LinearProgressIndicator(),
          Expanded(
            child: _error != null
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(_error!, textAlign: TextAlign.center),
                          const SizedBox(height: 12),
                          FilledButton(
                            onPressed: _entries.isEmpty ? _open : () => _list(_path),
                            child: const Text('Retry'),
                          ),
                        ],
                      ),
                    ),
                  )
                : RefreshIndicator(
                    onRefresh: () => _list(_path),
                    child: ListView.builder(itemCount: visible.length, itemBuilder: (_, i) => _row(visible[i])),
                  ),
          ),
          const TransfersPanel(),
        ],
      ),
    );
  }

  Widget _row(SftpName e) {
    final dir = _isDir(e);
    final size = e.attr.size;
    final mtime = e.attr.modifyTime;
    final when = mtime == null
        ? ''
        : DateTime.fromMillisecondsSinceEpoch(mtime * 1000).toLocal().toString().substring(0, 16);
    final chosen = _chosen.contains(e.filename);
    final tile = ListTile(
      dense: true,
      selected: chosen,
      leading: Icon(
        chosen ? Icons.check_circle : (dir ? Icons.folder : Icons.insert_drive_file_outlined),
        color: dir && !chosen ? Theme.of(context).colorScheme.primary : null,
      ),
      title: Text(e.filename, overflow: TextOverflow.ellipsis),
      subtitle: Text([if (!dir && size != null) humanBytes(size), when].where((s) => s.isNotEmpty).join(' · ')),
      // While choosing, a press adds or removes; a long press starts it.
      onTap: _chosen.isNotEmpty
          ? () => _toggle(e)
          : (dir ? () => _list(p.posix.join(_path, e.filename)) : () => _download(e, ask: true)),
      onLongPress: () => _toggle(e),
      trailing: _chosen.isNotEmpty
          ? null
          : IconButton(
              tooltip: dir ? 'Download the folder' : 'Download',
              icon: const Icon(Icons.download),
              onPressed: () => _download(e),
            ),
    );
    // A right click chooses too (desktop).
    return GestureDetector(onSecondaryTap: () => _toggle(e), child: tile);
  }
}

class TransfersPanel extends StatelessWidget {
  const TransfersPanel({super.key});

  @override
  Widget build(BuildContext context) {
    final tr = App.i.transfers;
    return StreamBuilder<void>(
      stream: tr.changes,
      builder: (context, _) {
        if (tr.list.isEmpty) return const SizedBox.shrink();
        final scheme = Theme.of(context).colorScheme;
        return Material(
          elevation: 3,
          color: scheme.surfaceContainer,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 220),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    const SizedBox(width: 16),
                    Expanded(child: Text('Transfers', style: Theme.of(context).textTheme.titleSmall)),
                    if (tr.list.any((t) => t.state != TransferState.running))
                      TextButton(onPressed: tr.clearFinished, child: const Text('Clear finished')),
                  ],
                ),
                Flexible(child: ListView(shrinkWrap: true, children: [for (final t in tr.list) _item(context, t)])),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _item(BuildContext context, Transfer t) {
    final running = t.state == TransferState.running;
    final status = switch (t.state) {
      TransferState.running =>
        t.bytesTotal == 0
            ? 'Listing…'
            : '${t.filesDone}/${t.filesTotal} files · ${humanBytes(t.bytesDone)} of ${humanBytes(t.bytesTotal)}',
      TransferState.done =>
        'Done · ${t.filesTotal} files, ${humanBytes(t.bytesTotal)}'
            '${t.filesSkipped == 0
                ? ''
                : t.upload
                ? ' · not replaced, already there: ${t.skippedNames.take(3).join(', ')}${t.skippedNames.length > 3 ? '…' : ''}'
                : ' (${t.filesSkipped} already here)'}',
      TransferState.failed => 'Failed: ${t.error}',
      TransferState.cancelled => 'Cancelled',
    };
    return ListTile(
      dense: true,
      leading: Icon(t.upload ? Icons.upload : Icons.download),
      title: Text(t.title, overflow: TextOverflow.ellipsis),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(status, maxLines: 2, overflow: TextOverflow.ellipsis),
          if (running)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: LinearProgressIndicator(value: t.fraction),
            ),
        ],
      ),
      trailing: running
          ? IconButton(tooltip: 'Cancel', icon: const Icon(Icons.close), onPressed: t.cancel)
          : (!t.upload && t.state == TransferState.done)
          ? IconButton(
              tooltip: isMobile ? 'Share' : 'Show',
              icon: Icon(isMobile ? Icons.share : Icons.folder_open),
              onPressed: () => _reveal(t),
            )
          : null,
    );
  }

  Future<void> _reveal(Transfer t) async {
    if (!isMobile) {
      final target = FileSystemEntity.isDirectorySync(t.localPath) ? t.localPath : p.dirname(t.localPath);
      await launchUrl(Uri.file(target));
      return;
    }
    final files = FileSystemEntity.isDirectorySync(t.localPath)
        ? Directory(t.localPath).listSync(recursive: true).whereType<File>().take(100).toList()
        : [File(t.localPath)];
    if (files.isEmpty) return;
    await SharePlus.instance.share(ShareParams(files: [for (final f in files) XFile(f.path)]));
  }
}
