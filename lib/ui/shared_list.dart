import 'package:material_ui/material_ui.dart';

import '../app.dart';
import '../shared_list.dart';

/// Where the shared host list is, and the buttons to follow it or to
/// replace it with this device's list.
class SharedListScreen extends StatefulWidget {
  const SharedListScreen({super.key});

  @override
  State<SharedListScreen> createState() => _SharedListScreenState();
}

class _SharedListScreenState extends State<SharedListScreen> {
  final store = App.i.store;
  late final ListSource _src = store.listSource;
  late bool _web = _src.url.isNotEmpty;
  late String? _host = store.byId.containsKey(_src.host) ? _src.host : null;
  late final _path = TextEditingController(text: _src.path.isEmpty ? 'bellotti-connect/hosts.json' : _src.path);
  late final _url = TextEditingController(text: _src.url);

  ListSource get _current =>
      _web ? ListSource(url: _url.text.trim()) : ListSource(host: _host ?? '', path: _path.text.trim());

  Future<void> _saveSource() => store.setListSource(_current);

  Future<void> _update() async {
    await _saveSource();
    if (!_current.isSet) {
      toast('Say where the list is first.', error: true);
      return;
    }
    if (!mounted) return;
    final host = store.byId[_current.host];
    if (_web || host == null) {
      await App.i.updateList();
    } else {
      await withHost(context, host, () => App.i.updateList(), what: 'Reading the list on ${host.name}…');
    }
    if (mounted) setState(() {});
  }

  Future<void> _publish() async {
    await _saveSource();
    final src = _current;
    final host = store.byId[src.host];
    if (!src.canPublish || host == null) {
      toast('Publishing needs a computer and a file.', error: true);
      return;
    }
    if (!mounted) return;
    final ok = await confirm(
      context,
      'Publish this list',
      'Everyone who follows ${src.describe(store.byId)} will get these ${store.hosts.length} computers '
          '(the ones they added themselves stay). Continue?',
      ok: 'Publish',
    );
    if (!ok || !mounted) return;
    await withHost(context, host, () async {
      final text = await buildList(store.hosts, store.knownHosts);
      await publishList(src, App.i.connections, store.byId, text);
      await store.applyShared(text);
      toast('Published: ${store.hosts.length} computers.');
    }, what: 'Writing the list on ${host.name}…');
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final updated = store.listUpdated;
    final text = Theme.of(context).textTheme;
    return Scaffold(
      appBar: AppBar(title: const Text('Shared host list')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const Text(
            'Everyone follows one list of computers. When a computer is added or changes, '
            'publish the list once and every device picks it up.',
          ),
          const SizedBox(height: 16),
          SegmentedButton<bool>(
            segments: const [
              ButtonSegment(value: false, label: Text('On a computer'), icon: Icon(Icons.dns_outlined)),
              ButtonSegment(value: true, label: Text('Web address'), icon: Icon(Icons.language)),
            ],
            selected: {_web},
            onSelectionChanged: (v) => setState(() => _web = v.first),
          ),
          const SizedBox(height: 16),
          if (!_web) ...[
            DropdownButtonFormField<String?>(
              initialValue: _host,
              decoration: const InputDecoration(labelText: 'Computer', border: OutlineInputBorder()),
              items: [for (final h in store.hosts) DropdownMenuItem(value: h.id, child: Text(h.name))],
              onChanged: (v) => setState(() => _host = v),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _path,
              autocorrect: false,
              decoration: const InputDecoration(
                labelText: 'File (from the home folder, or a full path)',
                border: OutlineInputBorder(),
              ),
            ),
          ] else
            TextField(
              controller: _url,
              autocorrect: false,
              keyboardType: TextInputType.url,
              decoration: const InputDecoration(labelText: 'https://…/hosts.json', border: OutlineInputBorder()),
            ),
          const SizedBox(height: 8),
          Text(
            updated == null ? 'Not read yet.' : 'Last read ${updated.toLocal().toString().substring(0, 16)}.',
            style: text.bodySmall,
          ),
          const SizedBox(height: 16),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              FilledButton.icon(icon: const Icon(Icons.sync), label: const Text('Update now'), onPressed: _update),
            ],
          ),
          const Divider(height: 40),
          Text('Publish', style: text.titleMedium),
          const SizedBox(height: 4),
          Text(
            'Replaces the shared file with the list on this device, with the host keys it trusts. '
            'Add or edit the computers here first. Only shared-account user names are included.',
            style: text.bodySmall,
          ),
          Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton.icon(
              icon: const Icon(Icons.publish),
              label: const Text('Publish this list'),
              onPressed: _web ? null : _publish,
            ),
          ),
          if (_web)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text('A list at a web address is published by editing that file.', style: text.bodySmall),
            ),
        ],
      ),
    );
  }

  @override
  void dispose() {
    _saveSource();
    super.dispose();
  }
}
