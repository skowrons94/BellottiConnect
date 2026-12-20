import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../app.dart';
import '../model.dart';
import '../store.dart';
import '../webdaq.dart';
import 'webdaq_screen.dart';

/// A new logbook entry, with photos or files, written with the person's
/// token (one that may write).
class WriteEntryScreen extends StatefulWidget {
  const WriteEntryScreen({super.key, required this.host});
  final Host host;
  @override
  State<WriteEntryScreen> createState() => _WriteEntryScreenState();
}

class _WriteEntryScreenState extends State<WriteEntryScreen> {
  final _subject = TextEditingController();
  final _text = TextEditingController();
  final _run = TextEditingController();
  final _tags = TextEditingController();
  List<(String, String)> _types = [];
  String? _type;
  final _files = <(String name, Uint8List bytes)>[];
  bool _sending = false;

  /// The entry once written, and the files attached to it: a second Send
  /// (after a slow answer) attaches only the rest, never a second entry.
  String? _id;
  bool _maybe = false; // a Send went out and its answer was lost
  final _maybeFiles = <(String, Uint8List)>[]; // attachments likewise

  /// Fields locked: written, or perhaps written (found by these words).
  bool get _locked => _id != null || _maybe;

  static String _words(String s) => s.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).join(' ');

  /// Entries by this account with the same type, subject, text and run
  /// (newest first). Taken before the first Send too: an entry found
  /// after a lost answer is mine only if it was not there before.
  Future<List<String>> _same(WebDaq d) async {
    final me = '${((await d.get('/me')) as Map)['username'] ?? ''}';
    final subject = _words(_subject.text);
    final text = _text.text.replaceAll('\r\n', '\n').trim();
    final q = subject.isNotEmpty ? subject : _words(text).split(' ').take(8).join(' ');
    final page = await d.timeline(query: q, limit: 20);
    final run = int.tryParse(_run.text.trim());
    return [
      for (final i in page.items)
        if (i.entry case final e?)
          if (e.author == me && _words(e.subject) == subject && e.text.replaceAll('\r\n', '\n').trim() == text && e.run == run) e.id,
    ];
  }

  Set<String>? _before; // the same entries before the first Send
  /// Attached files, by the file itself (not its place in the list).
  final _attached = <(String, Uint8List)>{};

  @override
  void initState() {
    super.initState();
    // The run going now, from a fresh reading only.
    final s = App.i.daq[widget.host.id];
    if (s != null && s.running && s.run != null && DateTime.now().difference(s.at).inMinutes < 15) _run.text = '${s.run}';
    WidgetsBinding.instance.addPostFrameCallback((_) => _loadTypes());
  }

  Future<void> _loadTypes() async {
    final t = await withWebDaq(context, widget.host, (d) => d.types());
    if (!mounted || t == null || t.isEmpty) return;
    setState(() {
      _types = t;
      _type = t.any((x) => x.$1 == 'note') ? 'note' : t.first.$1;
    });
  }

  Future<void> _photo(ImageSource source) async {
    try {
      final picked = source == ImageSource.camera
          ? [?await ImagePicker().pickImage(source: source, imageQuality: 85, maxWidth: 2400)]
          : await ImagePicker().pickMultiImage(imageQuality: 85, maxWidth: 2400);
      for (final x in picked) {
        final b = await x.readAsBytes();
        if (mounted) setState(() => _files.add((x.name, b)));
      }
    } catch (e) {
      toast('$e', error: true);
    }
  }

  Future<void> _file() async {
    try {
      for (final f in await FilePicker.pickFiles(dialogTitle: 'Attach')) {
        // A file the system only hands out as a stream (Android): its xFile.
        final b = f.path != null ? await File(f.path!).readAsBytes() : await f.xFile.readAsBytes();
        if (mounted) setState(() => _files.add((f.name, b)));
      }
    } catch (e) {
      toast('$e', error: true);
    }
  }

  Future<void> _send() async {
    if (_subject.text.trim().isEmpty && _text.text.trim().isEmpty) {
      toast('Write a subject or a text.', error: true);
      return;
    }
    final run = _run.text.trim().isEmpty ? null : int.tryParse(_run.text.trim());
    if (_run.text.trim().isNotEmpty && run == null) {
      toast('The run is a number.', error: true);
      return;
    }
    setState(() => _sending = true);
    final failed = <String>[];
    final ok = await withWebDaq(context, widget.host, (d) async {
      // A Send before went out and its answer was lost: the entry may be
      // written. Look for it (mine, the same words) before writing another.
      if (_id == null && _maybe && _before != null) {
        _id = (await _same(d)).where((id) => !_before!.contains(id)).firstOrNull;
      }
      if (_id == null) {
        _before ??= (await _same(d)).toSet();
        try {
          _id = await d.write(
            type: _type ?? 'note',
            subject: _subject.text.trim(),
            text: _text.text.trim(),
            run: run,
            tags: [for (final t in _tags.text.split(',')) if (t.trim().isNotEmpty) t.trim()],
          );
          _maybe = false;
        } on WebDaqError catch (e) {
          _maybe = e.maybeDone; // a refusal, or nothing sent: certainly not written
          if (!_maybe) _before = null; // the words may change before the next Send
          rethrow;
        }
      }
      if (_maybeFiles.isNotEmpty) {
        // Attachments whose answer was lost: the ones there are done.
        final there = {for (final a in (await d.entry(_id!)).attachments) a.name.toLowerCase()};
        for (final f in _maybeFiles) {
          if (there.contains(f.$1.toLowerCase())) _attached.add(f);
        }
        _maybeFiles.clear();
      }
      for (final file in List.of(_files)) {
        final (name, bytes) = file;
        if (_attached.any((a) => identical(a, file))) continue;
        try {
          await d.attach(_id!, name, bytes);
          _attached.add(file);
        } catch (e) {
          if (e is WebDaqError && e.maybeDone) _maybeFiles.add(file);
          failed.add('$name ($e)');
        }
      }
      return true;
    });
    if (!mounted) return;
    setState(() => _sending = false);
    if (ok != true) return;
    if (failed.isNotEmpty) {
      toast('Written, but not attached: ${failed.join(', ')}. Send again to retry them.', error: true);
      setState(() {});
      return;
    }
    toast('Written.');
    _done = true;
    Navigator.pop(context, true);
  }

  bool _done = false;
  bool get _typed => _subject.text.trim().isNotEmpty || _text.text.trim().isNotEmpty || _files.isNotEmpty;

  @override
  void dispose() {
    for (final c in [_subject, _text, _run, _tags]) {
      c.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Decided when Back is pressed (typing does not rebuild this screen).
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        final leave = _done || !_typed || _id != null ||
            await confirm(context, 'Discard this entry?', 'What you wrote is not sent.', ok: 'Discard');
        if (leave && context.mounted) {
          _done = true;
          Navigator.pop(context);
        }
      },
      child: Scaffold(
      appBar: AppBar(
        title: const Text('New entry'),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: FilledButton(onPressed: _sending ? null : _send, child: Text(_sending ? 'Sending…' : 'Send')),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (_id != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Text('Written. Send attaches the files left.', style: TextStyle(color: Theme.of(context).colorScheme.primary)),
            ),
          if (_types.isNotEmpty)
            DropdownButtonFormField<String>(
              initialValue: _type,
              decoration: const InputDecoration(labelText: 'Type'),
              items: [for (final (v, l) in _types) DropdownMenuItem(value: v, child: Text(l))],
              onChanged: _locked ? null : (v) => setState(() => _type = v),
            ),
          const SizedBox(height: 12),
          TextField(controller: _subject, enabled: !_locked, decoration: const InputDecoration(labelText: 'Subject'), textCapitalization: TextCapitalization.sentences),
          const SizedBox(height: 12),
          TextField(
            controller: _text,
            enabled: !_locked,
            minLines: 5,
            maxLines: 14,
            textCapitalization: TextCapitalization.sentences,
            decoration: const InputDecoration(labelText: 'Text', alignLabelWithHint: true),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: TextField(controller: _run, enabled: !_locked, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Run')),
              ),
              const SizedBox(width: 12),
              Expanded(flex: 2, child: TextField(controller: _tags, enabled: !_locked, decoration: const InputDecoration(labelText: 'Tags, comma separated'))),
            ],
          ),
          const SizedBox(height: 16),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              if (isMobile)
                OutlinedButton.icon(
                  icon: const Icon(Icons.photo_camera_outlined, size: 18),
                  label: const Text('Camera'),
                  onPressed: _sending ? null : () => _photo(ImageSource.camera),
                ),
              OutlinedButton.icon(
                icon: const Icon(Icons.photo_library_outlined, size: 18),
                label: const Text('Photos'),
                onPressed: _sending ? null : () => _photo(ImageSource.gallery),
              ),
              OutlinedButton.icon(
                icon: const Icon(Icons.attach_file, size: 18),
                label: const Text('File'),
                onPressed: _sending ? null : _file,
              ),
            ],
          ),
          const SizedBox(height: 12),
          for (final (i, (name, bytes)) in _files.indexed)
            Card(
              margin: const EdgeInsets.only(bottom: 8),
              child: ListTile(
                leading: _isImage(name)
                    ? ClipRRect(
                        borderRadius: BorderRadius.circular(6),
                        child: Image.memory(bytes, width: 48, height: 48, fit: BoxFit.cover, cacheWidth: 96),
                      )
                    : const Icon(Icons.insert_drive_file_outlined),
                title: Text(name, overflow: TextOverflow.ellipsis),
                subtitle: Text('${(bytes.length / 1024).ceil()} kB'),
                trailing: IconButton(
                  tooltip: 'Remove',
                  icon: const Icon(Icons.close),
                  // An attached file is in WebDAQ already: not removed here.
                  onPressed: _sending || _attached.any((a) => identical(a, _files[i])) ? null : () => setState(() => _files.removeAt(i)),
                ),
              ),
            ),
        ],
      ),
    ),
    );
  }
}

bool _isImage(String name) => const {'.jpg', '.jpeg', '.png', '.gif', '.webp', '.heic'}.contains(p.extension(name).toLowerCase());
