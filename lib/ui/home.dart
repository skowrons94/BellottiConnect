import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../app.dart';
import '../model.dart';
import '../ssh.dart';
import '../store.dart';
import 'files.dart';
import 'host_edit.dart';
import 'shared_list.dart';
import 'terminal.dart';

class HomeScreen extends StatelessWidget {
  const HomeScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final app = App.i;
    return Scaffold(
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => editHost(context, null),
        icon: const Icon(Icons.add),
        label: const Text('Add computer'),
      ),
      appBar: AppBar(
        title: const Text('Bellotti Connect'),
        actions: [
          PopupMenuButton<String>(
            onSelected: (v) => _menu(context, v),
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'shared', child: Text('Shared host list…')),
              PopupMenuItem(value: 'update', child: Text('Update the host list')),
              PopupMenuDivider(),
              PopupMenuItem(value: 'import', child: Text('Import a host list…')),
              PopupMenuItem(value: 'export', child: Text('Export the host list…')),
              PopupMenuDivider(),
              PopupMenuItem(value: 'disconnect', child: Text('Disconnect all')),
              PopupMenuItem(value: 'forget', child: Text('Forget saved passwords')),
            ],
          ),
        ],
      ),
      body: StreamBuilder<void>(
        stream: app.changes,
        builder: (context, _) {
          final hosts = app.store.hosts;
          final groups = <String, List<Host>>{};
          for (final h in hosts) {
            groups.putIfAbsent(h.group.isEmpty ? 'Other' : h.group, () => []).add(h);
          }
          final tunnels = app.tunnels.all;
          return Column(
            children: [
              ValueListenableBuilder<String?>(
                valueListenable: app.busy,
                builder: (_, busy, _) => busy == null
                    ? const SizedBox.shrink()
                    : MaterialBanner(
                        leading: const SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(strokeWidth: 2.5),
                        ),
                        content: Text(busy),
                        actions: const [SizedBox.shrink()],
                      ),
              ),
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(12, 8, 12, 96),
                  children: [
                    if (tunnels.isNotEmpty) _TunnelsCard(tunnels: tunnels),
                    for (final g in groups.entries) ...[
                      Padding(
                        padding: const EdgeInsets.fromLTRB(4, 16, 4, 6),
                        child: Text(g.key, style: Theme.of(context).textTheme.titleSmall),
                      ),
                      for (final h in g.value) HostCard(host: h),
                    ],
                    if (hosts.isEmpty)
                      const Padding(
                        padding: EdgeInsets.all(32),
                        child: Center(child: Text('No computers yet.')),
                      ),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Future<void> _menu(BuildContext context, String v) async {
    final app = App.i;
    switch (v) {
      case 'shared':
        await Navigator.push(context, MaterialPageRoute<void>(builder: (_) => const SharedListScreen()));
      case 'update':
        if (!app.store.listSource.isSet) {
          if (!context.mounted) return;
          await Navigator.push(context, MaterialPageRoute<void>(builder: (_) => const SharedListScreen()));
          return;
        }
        final host = app.store.byId[app.store.listSource.host];
        if (host == null || !context.mounted) {
          await app.updateList();
        } else {
          await withHost(context, host, () => app.updateList(), what: 'Reading the list on ${host.name}…');
        }
      case 'import':
        final files = await FilePicker.pickFiles(dialogTitle: 'Host list (.json)');
        if (files.isEmpty) return;
        try {
          final text = await files.first.xFile.readAsString();
          final n = await app.store.importJson(text);
          toast('$n computers imported.');
        } catch (e) {
          toast('Not a host list: $e', error: true);
        }
      case 'export':
        final text = app.store.exportJson();
        if (isMobile) {
          await Clipboard.setData(ClipboardData(text: text));
          toast('Host list copied (no passwords). Paste it to a colleague.');
          return;
        }
        final dir =
            await // Desktop only, where it returns a usable path.
            // ignore: deprecated_member_use
            FilePicker.getDirectoryPath(dialogTitle: 'Save the host list in…');
        if (dir == null) return;
        final f = File('$dir${Platform.pathSeparator}bellotti-hosts.json');
        await f.writeAsString(text);
        toast('Saved ${f.path} (no passwords).');
      case 'disconnect':
        await app.tunnels.stopAll();
        app.connections.disconnectAll();
      case 'forget':
        if (!context.mounted) return;
        if (await confirm(context, 'Forget passwords', 'Forget every saved password on this device?', ok: 'Forget')) {
          await app.store.secrets.forgetAllPasswords();
          toast('Passwords forgotten.');
        }
    }
  }
}

Future<void> editHost(BuildContext context, Host? h) =>
    Navigator.push(context, MaterialPageRoute<void>(builder: (_) => HostEditScreen(host: h)));

Future<void> openUrl(String url) async {
  if (url.isEmpty) return;
  if (!await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication)) {
    toast('Could not open $url', error: true);
  }
}

/// Start the tunnel and open its page; a second tap on a running one opens
/// the page again.
Future<void> useForward(BuildContext context, Host h, Forward f) async {
  final app = App.i;
  final running = app.tunnels.find(h, f);
  if (running != null) {
    await openUrl(running.url);
    return;
  }
  final t = await withHost(context, h, () => app.tunnels.start(h, f), what: 'Opening ${f.label} on ${h.name}…');
  if (t == null) return;
  if (t.note != null) toast(t.note!);
  if (t.url.isNotEmpty) {
    await openUrl(t.url);
  } else {
    toast('${f.label}: localhost:${t.localPort}');
  }
}

class _TunnelsCard extends StatelessWidget {
  const _TunnelsCard({required this.tunnels});
  final List<Tunnel> tunnels;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Card(
      color: scheme.secondaryContainer,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Column(
          children: [
            for (final t in tunnels)
              ListTile(
                dense: true,
                leading: const Icon(Icons.swap_horiz),
                title: Text('${t.forward.label} · ${t.host.name}'),
                subtitle: Text('localhost:${t.localPort} → ${t.forward.remoteHost}:${t.forward.remotePort}'),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (t.url.isNotEmpty)
                      IconButton(tooltip: 'Open', icon: const Icon(Icons.open_in_new), onPressed: () => openUrl(t.url)),
                    IconButton(
                      tooltip: 'Copy address',
                      icon: const Icon(Icons.copy),
                      onPressed: () {
                        Clipboard.setData(ClipboardData(text: t.url.isNotEmpty ? t.url : 'localhost:${t.localPort}'));
                        toast('Copied.');
                      },
                    ),
                    IconButton(
                      tooltip: 'Stop',
                      icon: const Icon(Icons.stop_circle_outlined),
                      onPressed: () => App.i.tunnels.stop(t.host, t.forward),
                    ),
                  ],
                ),
              ),
            if (isMobile)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: Text('Tunnels stop when the app is closed.', style: Theme.of(context).textTheme.bodySmall),
              ),
          ],
        ),
      ),
    );
  }
}

class HostCard extends StatelessWidget {
  const HostCard({super.key, required this.host});
  final Host host;

  @override
  Widget build(BuildContext context) {
    final app = App.i;
    final h = host;
    final connected = app.connections.isConnected(h.id);
    final via = h.jump == null ? '' : ' · via ${app.store.byId[h.jump]?.name ?? h.jump}';
    final user = h.username.isEmpty ? '' : '${h.username}@';
    final scheme = Theme.of(context).colorScheme;
    return Card(
      margin: const EdgeInsets.symmetric(vertical: 4),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 10, 4, 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.circle, size: 10, color: connected ? Colors.green : scheme.outlineVariant),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(h.name, style: Theme.of(context).textTheme.titleMedium),
                      Text(
                        '$user${h.hostname}$via',
                        style: Theme.of(context).textTheme.bodySmall,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
                PopupMenuButton<String>(
                  onSelected: (v) => _menu(context, v),
                  itemBuilder: (_) => [
                    if (!connected) const PopupMenuItem(value: 'connect', child: Text('Connect')),
                    if (connected) const PopupMenuItem(value: 'disconnect', child: Text('Disconnect')),
                    const PopupMenuItem(value: 'edit', child: Text('Edit')),
                    const PopupMenuItem(value: 'command', child: Text('Copy ssh command')),
                    const PopupMenuItem(value: 'password', child: Text('Forget password')),
                    const PopupMenuItem(value: 'hostkey', child: Text('Forget host key')),
                    const PopupMenuItem(value: 'delete', child: Text('Delete')),
                  ],
                ),
              ],
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton.tonalIcon(
                  icon: const Icon(Icons.folder_outlined, size: 18),
                  label: const Text('Files'),
                  onPressed: () =>
                      Navigator.push(context, MaterialPageRoute<void>(builder: (_) => FilesScreen(host: h))),
                ),
                FilledButton.tonalIcon(
                  icon: const Icon(Icons.terminal, size: 18),
                  label: const Text('Terminal'),
                  onPressed: () =>
                      Navigator.push(context, MaterialPageRoute<void>(builder: (_) => TerminalScreen(host: h))),
                ),
                for (final f in h.forwards) _ForwardButton(host: h, forward: f, tunnel: app.tunnels.find(h, f)),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _menu(BuildContext context, String v) async {
    final app = App.i;
    final h = host;
    switch (v) {
      case 'connect':
        await withHost(context, h, () => app.connections.client(h));
      case 'disconnect':
        app.connections.disconnect(h.id);
      case 'edit':
        await editHost(context, h);
      case 'command':
        final chain = route(h, app.store.byId);
        final jumps = chain.sublist(0, chain.length - 1).map((j) => '${j.username}@${j.hostname}:${j.port}');
        final cmd = [
          'ssh',
          if (jumps.isNotEmpty) '-J ${jumps.join(',')}',
          if (h.port != 22) '-p ${h.port}',
          '${h.username}@${h.hostname}',
        ].join(' ');
        await Clipboard.setData(ClipboardData(text: cmd));
        toast(cmd);
      case 'password':
        await app.store.secrets.setPassword(h.id, null);
        toast('Password for ${h.name} forgotten.');
      case 'hostkey':
        if (await confirm(
          context,
          'Forget host key',
          'Only do this when ${h.name} was reinstalled. Its new key will be asked on the next connection.',
          ok: 'Forget',
        )) {
          await app.store.knownHosts.forget(h.id);
          toast('Host key forgotten.');
        }
      case 'delete':
        if (!context.mounted) return;
        if (await confirm(context, 'Delete ${h.name}', 'Remove it from the list on this device?', ok: 'Delete')) {
          app.connections.disconnect(h.id);
          await app.store.remove(h);
        }
    }
  }
}

class _ForwardButton extends StatelessWidget {
  const _ForwardButton({required this.host, required this.forward, required this.tunnel});
  final Host host;
  final Forward forward;
  final Tunnel? tunnel;

  @override
  Widget build(BuildContext context) {
    final on = tunnel != null;
    final label = on ? '${forward.label} :${tunnel!.localPort}' : forward.label;
    return on
        ? FilledButton.icon(
            icon: const Icon(Icons.open_in_new, size: 18),
            label: Text(label),
            onPressed: () => useForward(context, host, forward),
          )
        : OutlinedButton.icon(
            icon: Icon(forward.url.isEmpty ? Icons.swap_horiz : Icons.language, size: 18),
            label: Text(label),
            onPressed: () => useForward(context, host, forward),
          );
  }
}
