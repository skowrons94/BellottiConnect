import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../app.dart';
import '../defaults.dart';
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
  bool _hasPassword = false, _hasKey = false, _useKey = false;

  /// Built into the app: only the login can be changed here.
  late final bool _locked = _h.builtIn;

  /// The user name the app ships for it ('' when none).
  late final String _shippedUser = _locked
      ? (bellottiHosts().where((x) => x.id == _h.id).firstOrNull?.username ?? '')
      : '';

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
        title: Text(widget.host == null ? 'New computer' : widget.host!.name),
        actions: [TextButton(onPressed: _save, child: const Text('Save'))],
      ),
      body: Form(
        key: _form,
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            if (_locked) ...[
              Text(
                '${_h.hostname}${_h.jump == null ? '' : ' · via ${App.i.store.byId[_h.jump]?.name ?? _h.jump}'}',
                style: Theme.of(context).textTheme.bodyMedium,
              ),
              const SizedBox(height: 4),
              Text('Built into the app; new versions update it.', style: Theme.of(context).textTheme.bodySmall),
              const SizedBox(height: 16),
              _field(_user, _shippedUser.isEmpty ? 'User name' : 'User name (empty: $_shippedUser)'),
            ] else ...[
              _field(_name, 'Name', required: true),
              _field(_hostname, 'Address (name or IP)', required: true),
              Row(
                children: [
                  Expanded(child: _field(_user, 'User name')),
                  const SizedBox(width: 12),
                  SizedBox(width: 100, child: _field(_port, 'Port', number: true, required: true)),
                ],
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
            ],
            Text('Login', style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 8),
            TextField(
              controller: _password,
              obscureText: true,
              autocorrect: false,
              decoration: InputDecoration(
                labelText: _hasPassword ? 'Password (saved; type to change)' : 'Password (asked when needed)',
                border: const OutlineInputBorder(),
              ),
            ),
            // Keys only for who uses one: most log in with a password.
            if (!_hasKey && !_useKey)
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton(onPressed: () => setState(() => _useKey = true), child: const Text('Use a key')),
              ),
            if (_hasKey || _useKey) ...[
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
            ],
            if (_hasPassword)
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton(
                  onPressed: () async {
                    await App.i.store.secrets.setPassword(_h.id, null);
                    setState(() => _hasPassword = false);
                  },
                  child: const Text('Remove the saved password'),
                ),
              ),
            if (_hasKey)
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton(
                  onPressed: () async {
                    await App.i.store.secrets.setPrivateKey(_h.id, null);
                    await App.i.store.secrets.setPassphrase(_h.id, null);
                    _key.clear(); // or Save would store it again
                    _passphrase.clear();
                    setState(() => _hasKey = false);
                  },
                  child: const Text('Remove the saved key'),
                ),
              ),
            if (!_locked) ...[
              const Divider(height: 32),
              Row(
                children: [
                  Expanded(child: Text('Buttons (port forwards)', style: Theme.of(context).textTheme.titleMedium)),
                  TextButton.icon(
                    icon: const Icon(Icons.add),
                    label: const Text('Add'),
                    onPressed: () => setState(
                      () => _forwards.add(
                        _ForwardRow(Forward(label: 'Web', remotePort: 80, url: 'http://127.0.0.1:{port}/')),
                      ),
                    ),
                  ),
                ],
              ),
              for (final f in _forwards) _forwardCard(f),
            ],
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
    var user = _user.text.trim();
    if (_shippedUser.isNotEmpty && user.isEmpty) user = _shippedUser;
    final h = Host(
      id: id,
      name: _name.text.trim(),
      hostname: _hostname.text.trim(),
      port: int.parse(_port.text.trim()),
      username: user,
      jump: _jump,
      group: _group.text.trim(),
      notes: _notes.text.trim(),
      startPath: _start.text.trim(),
      builtIn: _h.builtIn,
      ownUser: _shippedUser.isNotEmpty && user != _shippedUser,
      shell: _h.shell,
      folders: [for (final f in _h.folders) Folder(label: f.label, path: f.path)],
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
    if (changedRoute) {
      if (!await stopCopiesFirst(context, hostId: h.id, action: 'Save')) return;
      App.i.connections.disconnect(h.id);
    }
    if (_password.text.isNotEmpty) await store.secrets.setPassword(id, _password.text);
    if (_key.text.trim().isNotEmpty) {
      await store.secrets.setPrivateKey(id, _key.text.trim());
      await store.secrets.setPassphrase(id, _passphrase.text.isEmpty ? null : _passphrase.text);
    }
    await store.upsert(h);
    if (mounted) Navigator.pop(context);
  }
}
