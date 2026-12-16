import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../app.dart';
import '../model.dart';

class HostEditScreen extends StatefulWidget {
  const HostEditScreen({super.key, this.host});
  final Host? host;

  @override
  State<HostEditScreen> createState() => _HostEditScreenState();
}

class _ForwardRow {
  _ForwardRow(Forward f)
    : label = TextEditingController(text: f.label),
      remoteHost = TextEditingController(text: f.remoteHost),
      remotePort = TextEditingController(text: f.remotePort == 0 ? '' : '${f.remotePort}'),
      localPort = TextEditingController(text: f.localPort == 0 ? '' : '${f.localPort}'),
      url = TextEditingController(text: f.url);
  final TextEditingController label, remoteHost, remotePort, localPort, url;
}

class _HostEditScreenState extends State<HostEditScreen> {
  final _form = GlobalKey<FormState>();
  late final Host _h = widget.host?.copy() ?? Host(id: '', name: '', hostname: '');
  late final _name = TextEditingController(text: _h.name);
  late final _hostname = TextEditingController(text: _h.hostname);
  late final _port = TextEditingController(text: '${_h.port}');
  late final _user = TextEditingController(text: _h.username);
  late final _group = TextEditingController(text: _h.group);
  late final _start = TextEditingController(text: _h.startPath);
  late final _notes = TextEditingController(text: _h.notes);
  final _password = TextEditingController();
  final _key = TextEditingController();
  final _passphrase = TextEditingController();
  late String? _jump = _h.jump;
  late final List<_ForwardRow> _forwards = _h.forwards.map(_ForwardRow.new).toList();
  bool _hasPassword = false, _hasKey = false;
  late bool _sharedAccount = _h.sharedAccount;

  @override
  void initState() {
    super.initState();
    if (widget.host != null) {
      final s = App.i.store.secrets;
      s.password(_h.id).then((v) => mounted ? setState(() => _hasPassword = v != null) : null);
      s.privateKey(_h.id).then((v) => mounted ? setState(() => _hasKey = v != null) : null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final others = App.i.store.hosts.where((x) => x.id != _h.id).toList();
    if (_jump != null && !others.any((x) => x.id == _jump)) _jump = null;
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.host == null ? 'New computer' : 'Edit ${widget.host!.name}'),
        actions: [TextButton(onPressed: _save, child: const Text('Save'))],
      ),
      body: Form(
        key: _form,
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            if (_h.shared && App.i.store.listSource.isSet)
              Padding(
                padding: const EdgeInsets.only(bottom: 16),
                child: Text(
                  'From the shared list: an update of the list replaces your changes (except your user name). '
                  'To change it for everyone, edit it and publish the list.',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
            _field(_name, 'Name', required: true),
            _field(_hostname, 'Address (name or IP)', required: true),
            Row(
              children: [
                Expanded(child: _field(_user, 'User name')),
                const SizedBox(width: 12),
                SizedBox(width: 100, child: _field(_port, 'Port', number: true, required: true)),
              ],
            ),
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              dense: true,
              value: _sharedAccount,
              onChanged: (v) => setState(() => _sharedAccount = v ?? false),
              title: const Text('Shared account (everyone logs in with this user name)'),
              controlAffinity: ListTileControlAffinity.leading,
            ),
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: DropdownButtonFormField<String?>(
                initialValue: _jump,
                decoration: const InputDecoration(labelText: 'Reached through', border: OutlineInputBorder()),
                items: [
                  const DropdownMenuItem(value: null, child: Text('Directly')),
                  for (final o in others) DropdownMenuItem(value: o.id, child: Text(o.name)),
                ],
                onChanged: (v) => setState(() => _jump = v),
              ),
            ),
            _field(_group, 'Group'),
            _field(_start, 'Folder the file browser opens (empty: home)'),
            _field(_notes, 'Notes'),
            const Divider(height: 32),
            Text('Login', style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 8),
            TextField(
              controller: _password,
              obscureText: true,
              autocorrect: false,
              decoration: InputDecoration(
                labelText: _hasPassword ? 'Password (saved; type to change)' : 'Password (optional; asked when needed)',
                border: const OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _key,
              maxLines: 4,
              autocorrect: false,
              style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
              decoration: InputDecoration(
                labelText: _hasKey ? 'Private key (saved; paste to change)' : 'Private key (optional, OpenSSH/PEM)',
                border: const OutlineInputBorder(),
                suffixIcon: IconButton(
                  tooltip: 'Load from a file',
                  icon: const Icon(Icons.file_open_outlined),
                  onPressed: () async {
                    final f = await FilePicker.pickFiles(dialogTitle: 'Private key');
                    if (f.isEmpty) return;
                    _key.text = await f.first.xFile.readAsString();
                  },
                ),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _passphrase,
              obscureText: true,
              decoration: const InputDecoration(labelText: 'Key passphrase (if any)', border: OutlineInputBorder()),
            ),
            if (_hasKey)
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton(
                  onPressed: () async {
                    await App.i.store.secrets.setPrivateKey(_h.id, null);
                    await App.i.store.secrets.setPassphrase(_h.id, null);
                    setState(() => _hasKey = false);
                  },
                  child: const Text('Remove the saved key'),
                ),
              ),
            const Divider(height: 32),
            Row(
              children: [
                Expanded(child: Text('Buttons (port forwards)', style: Theme.of(context).textTheme.titleMedium)),
                TextButton.icon(
                  icon: const Icon(Icons.add),
                  label: const Text('Add'),
                  onPressed: () => setState(
                    () => _forwards.add(
                      _ForwardRow(Forward(label: 'Web', remotePort: 80, url: 'http://localhost:{port}/')),
                    ),
                  ),
                ),
              ],
            ),
            for (final f in _forwards) _forwardCard(f),
          ],
        ),
      ),
    );
  }

  Widget _forwardCard(_ForwardRow f) => Card(
    margin: const EdgeInsets.symmetric(vertical: 6),
    child: Padding(
      padding: const EdgeInsets.fromLTRB(12, 12, 4, 0),
      child: Column(
        children: [
          Row(
            children: [
              Expanded(child: _field(f.label, 'Button name', required: true)),
              IconButton(
                tooltip: 'Remove',
                icon: const Icon(Icons.delete_outline),
                onPressed: () => setState(() => _forwards.remove(f)),
              ),
            ],
          ),
          Row(
            children: [
              Expanded(child: _field(f.remoteHost, 'Remote host', required: true)),
              const SizedBox(width: 8),
              SizedBox(width: 110, child: _field(f.remotePort, 'Remote port', number: true, required: true)),
              const SizedBox(width: 8),
              SizedBox(width: 110, child: _field(f.localPort, 'Local port', number: true)),
              const SizedBox(width: 8),
            ],
          ),
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: _field(f.url, 'Open in browser ({port} = local port; empty: none)'),
          ),
        ],
      ),
    ),
  );

  Widget _field(TextEditingController c, String label, {bool required = false, bool number = false}) => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: TextFormField(
      controller: c,
      autocorrect: false,
      keyboardType: number ? TextInputType.number : TextInputType.text,
      decoration: InputDecoration(labelText: label, border: const OutlineInputBorder()),
      validator: (v) {
        final t = (v ?? '').trim();
        if (required && t.isEmpty) return 'Required';
        if (number && t.isNotEmpty) {
          final n = int.tryParse(t);
          if (n == null || n < 0 || n > 65535) return '0–65535';
        }
        return null;
      },
    ),
  );

  Future<void> _save() async {
    if (!_form.currentState!.validate()) return;
    final store = App.i.store;
    final id = _h.id.isEmpty ? store.freeId(_name.text) : _h.id;
    final h = Host(
      id: id,
      name: _name.text.trim(),
      hostname: _hostname.text.trim(),
      port: int.parse(_port.text.trim()),
      username: _user.text.trim(),
      jump: _jump,
      group: _group.text.trim(),
      notes: _notes.text.trim(),
      startPath: _start.text.trim(),
      shared: _h.shared,
      sharedAccount: _sharedAccount,
      hostKeys: _h.hostKeys,
      forwards: [
        for (final f in _forwards)
          Forward(
            label: f.label.text.trim(),
            remoteHost: f.remoteHost.text.trim(),
            remotePort: int.parse(f.remotePort.text.trim()),
            localPort: int.tryParse(f.localPort.text.trim()) ?? 0,
            url: f.url.text.trim(),
          ),
      ],
    );
    try {
      route(h, {...store.byId, h.id: h});
    } catch (e) {
      toast('$e', error: true);
      return;
    }
    final changedRoute =
        widget.host != null &&
        (widget.host!.hostname != h.hostname ||
            widget.host!.port != h.port ||
            widget.host!.username != h.username ||
            widget.host!.jump != h.jump);
    if (changedRoute) App.i.connections.disconnect(h.id);
    if (_password.text.isNotEmpty) await store.secrets.setPassword(id, _password.text);
    if (_key.text.trim().isNotEmpty) {
      await store.secrets.setPrivateKey(id, _key.text.trim());
      await store.secrets.setPassphrase(id, _passphrase.text.isEmpty ? null : _passphrase.text);
    }
    await store.upsert(h);
    if (mounted) Navigator.pop(context);
  }
}
