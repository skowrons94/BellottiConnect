import 'dart:io';

import 'package:flutter/services.dart';
import 'package:home_widget/home_widget.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:url_launcher/url_launcher_string.dart';

import '../app.dart';
import '../model.dart';
import '../notify.dart';
import '../ssh.dart';
import '../store.dart';
import '../vpn.dart';
import '../webdaq.dart';
import 'desktop_control.dart';
import 'files.dart';
import 'host_edit.dart';
import 'sync_screen.dart';
import 'terminal.dart';
import 'vpn_ui.dart';
import 'webdaq_screen.dart';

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
          IconButton(
            tooltip: 'Sync runs',
            icon: const Icon(Icons.sync),
            onPressed: () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => const SyncsScreen())),
          ),
          IconButton(
            tooltip: 'Overview',
            icon: const Icon(Icons.space_dashboard_outlined),
            onPressed: () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => const OverviewScreen())),
          ),
          PopupMenuButton<String>(
            onSelected: (v) => _menu(context, v),
            itemBuilder: (_) => [
              if (!isMobile) const PopupMenuItem(value: 'vpn-on', child: Text('Start the LNGS VPN')),
              if (!isMobile) const PopupMenuItem(value: 'vpn-off', child: Text('Stop the LNGS VPN')),
              CheckedPopupMenuItem(value: 'alarms', checked: app.alarms.on, child: const Text('Alarm notifications')),
              const PopupMenuItem(value: 'disconnect', child: Text('Disconnect all')),
              const PopupMenuItem(value: 'forget', child: Text('Forget saved passwords (not tokens)')),
              if (Platform.isAndroid)
                const PopupMenuItem(value: 'widget', child: Text('Add a widget to the home screen')),
              const PopupMenuDivider(),
              for (final (m, label) in const [
                (ThemeMode.system, 'Theme as the system'),
                (ThemeMode.light, 'Light'),
                (ThemeMode.dark, 'Dark'),
              ])
                CheckedPopupMenuItem(value: 'theme:${m.name}', checked: app.themeMode.value == m, child: Text(label)),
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
                child: LayoutBuilder(
                  builder: (context, box) {
                    // Two columns of cards in a wide window.
                    final cols = box.maxWidth >= 720 ? 2 : 1;
                    final w = (box.maxWidth - 24 - (cols - 1) * 10) / cols;
                    final heading = Theme.of(context).textTheme.labelLarge
                        ?.copyWith(color: Theme.of(context).colorScheme.primary, letterSpacing: 0.6);
                    return ListView(
                      padding: const EdgeInsets.fromLTRB(12, 8, 12, 96),
                      children: [
                        if (app.daq.isNotEmpty || app.syncs.jobs.any((j) => j.running)) const _DaqCard(),
                        if (tunnels.isNotEmpty) _TunnelsCard(tunnels: tunnels),
                        for (final g in groups.entries) ...[
                          Padding(
                            padding: const EdgeInsets.fromLTRB(4, 18, 4, 8),
                            child: Text(g.key.toUpperCase(), style: heading),
                          ),
                          Wrap(
                            spacing: 10,
                            runSpacing: 10,
                            children: [
                              for (final h in g.value)
                                SizedBox(
                                  width: w,
                                  child: HostCard(host: h),
                                ),
                            ],
                          ),
                        ],
                        if (hosts.isEmpty)
                          const Padding(
                            padding: EdgeInsets.all(32),
                            child: Center(child: Text('No computers yet.')),
                          ),
                      ],
                    );
                  },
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
      case 'widget':
        try {
          await HomeWidget.requestPinWidget(
            qualifiedAndroidName: 'io.github.skowrons94.bellotti_connect.ShortcutsWidget',
          );
        } catch (_) {
          toast('Add it from the home screen: long press, Widgets, Bellotti Connect.');
        }
      case final t when t.startsWith('theme:'):
        await app.setThemeMode(ThemeMode.values.byName(t.substring(6)));
      case 'alarms':
        final on = !app.alarms.on;
        if (on && !await allowNotifications()) {
          toast('Notifications are not allowed for this app.', error: true);
          return;
        }
        await app.setAlarmWatch(on);
        toast(on ? 'Alarms of the connected DAQs are notified (read every minute).' : 'Alarm notifications off.');
      case 'vpn-on':
        if (context.mounted) await startLngsVpn(context);
      case 'vpn-off':
        if (!await stopCopiesFirst(context, action: 'Stop the VPN')) return;
        await stopLngsVpn();
      case 'disconnect':
        if (!await stopCopiesFirst(context, action: 'Disconnect')) return;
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

/// The program a remote-desktop link opens, by its scheme.
const desktopApps = {'rdp': 'Remote Desktop', 'nx': 'NoMachine', 'vnc': 'a VNC viewer'};

/// Opens a remote desktop on the local end of a tunnel: RDP through a .rdp
/// file on a computer (what mstsc, Windows App and Remmina open) and the
/// rdp:// link on a phone; NoMachine and VNC through their links. If nothing
/// takes it, the address is copied for the program.
Future<void> openDesktop(String url, int port) async {
  final scheme = url.substring(0, url.indexOf(':'));
  final app = desktopApps[scheme] ?? scheme;
  var opened = false;
  try {
    if (scheme == 'rdp' && !isMobile) {
      final dir = await getTemporaryDirectory();
      final f = File(p.join(dir.path, 'bellotti-$port.rdp'));
      await f.writeAsString('full address:s:127.0.0.1:$port\r\nprompt for credentials:i:1\r\n');
      opened = await launchUrl(Uri.file(f.path));
    } else {
      opened = await launchUrlString(url, mode: LaunchMode.externalApplication);
    }
  } catch (_) {}
  if (!opened) {
    await Clipboard.setData(ClipboardData(text: '127.0.0.1:$port'));
    toast('Open $app and connect to 127.0.0.1:$port (copied).');
  }
}

Future<void> openUrl(String url) async {
  if (url.isEmpty) return;
  // iOS suspends an app in the background, and its tunnels with it: open
  // the page inside the app there.
  final mode = Platform.isIOS ? LaunchMode.inAppBrowserView : LaunchMode.externalApplication;
  if (!await launchUrl(Uri.parse(url), mode: mode)) {
    toast('Could not open $url', error: true);
  }
}

/// Start the tunnel and open its page (the tunnels card and the tray open a
/// running one again; its button on the card stops it).
final _starting = <String>{};

Future<void> useForward(BuildContext context, Host h, Forward f) async {
  final app = App.i;
  // A second tap while it starts: one start, one page.
  final key = '${h.id}|${f.label}';
  if (_starting.contains(key)) return;
  final running = app.tunnels.find(h, f);
  if (running != null) {
    if (desktopApps.keys.any((k) => running.url.startsWith('$k:'))) {
      await openDesktop(running.url, running.localPort);
    } else {
      await openUrl(running.url);
    }
    return;
  }
  _starting.add(key);
  final Tunnel? started;
  try {
    started = await withHost(context, h, () => app.tunnels.start(h, f), what: 'Opening ${f.label} on ${h.name}…');
  } finally {
    _starting.remove(key);
  }
  if (started == null) return;
  final t = started;
  if (t.note != null) toast(t.note!);
  if (desktopApps.keys.any((k) => t.url.startsWith('$k:'))) {
    await openDesktop(t.url, t.localPort);
  } else if (t.url.isNotEmpty) {
    await openUrl(t.url);
  } else {
    toast('${f.label}: localhost:${t.localPort}');
  }
}

/// The DAQs read last (each a line, a tap opens it) and the syncs copying.
class _DaqCard extends StatelessWidget {
  const _DaqCard();

  @override
  Widget build(BuildContext context) {
    final app = App.i;
    final muted = Theme.of(context).colorScheme.onSurfaceVariant;
    final rows = <Widget>[];
    for (final e in app.daq.entries) {
      final h = app.store.byId[e.key];
      if (h == null) continue;
      final s = e.value;
      final alarms = s.alarms.any((a) => !a.acknowledged) || s.boardsFailed > 0;
      final old = DateTime.now().difference(s.at).inMinutes >= 2;
      rows.add(
        ListTile(
          dense: true,
          leading: Icon(
            s.running ? Icons.play_circle : Icons.pause_circle_outline,
            color: alarms ? Colors.red.shade400 : (s.running ? const Color(0xFF2EB872) : muted),
          ),
          title: Text(h.name),
          subtitle: Text(
            '${shortLine(s)}${old ? ' · read ${s.at.hour.toString().padLeft(2, '0')}:${s.at.minute.toString().padLeft(2, '0')}' : ''}',
          ),
          onTap: () => useForward(context, h, webdaqForward(h)!),
        ),
      );
    }
    for (final j in app.syncs.jobs.where((j) => j.running)) {
      final pr = j.progress;
      rows.add(
        ListTile(
          dense: true,
          leading: const Icon(Icons.sync),
          title: Text(j.pair.name),
          subtitle: LinearProgressIndicator(value: pr.bytesTotal > 0 ? pr.bytesDone / pr.bytesTotal : null),
          onTap: () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => SyncRunsScreen(pair: j.pair))),
        ),
      );
    }
    return Card(
      margin: const EdgeInsets.only(top: 4, bottom: 8),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Column(children: rows),
      ),
    );
  }
}

class _TunnelsCard extends StatelessWidget {
  const _TunnelsCard({required this.tunnels});
  final List<Tunnel> tunnels;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Card(
      margin: const EdgeInsets.only(top: 4, bottom: 8),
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
                subtitle: Text(
                  'localhost:${t.localPort} → ${t.host.shell ? t.forward.remoteHost : t.host.hostname}:${t.forward.remotePort}',
                ),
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
            // iOS suspends the app in the background (Android keeps it, with a notification).
            if (Platform.isIOS)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: Text('Tunnels stop when the app is in the background.', style: Theme.of(context).textTheme.bodySmall),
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
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 12, 4, 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                // A press connects; a second one disconnects.
                InkWell(
                  borderRadius: BorderRadius.circular(12),
                  onTap: h.shell ? () => _menu(context, connected ? 'disconnect' : 'connect') : null,
                  child: _HostIcon(connected: connected, scheme: scheme, desktop: !h.shell),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(h.name, style: Theme.of(context).textTheme.titleMedium),
                      Text(
                        connected ? 'Connected · $user${h.hostname}' : '$user${h.hostname}$via',
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
                PopupMenuButton<String>(
                  onSelected: (v) => _menu(context, v),
                  itemBuilder: (_) => [
                    if (h.shell) ...[
                      PopupMenuItem(value: 'edit', child: Text(h.builtIn ? 'Login' : 'Edit')),
                      const PopupMenuItem(value: 'test', child: Text('Test connection')),
                      const PopupMenuItem(value: 'command', child: Text('Copy ssh command')),
                      const PopupMenuItem(value: 'hostkey', child: Text('Forget host key')),
                    ],
                    if (!h.builtIn) ...[
                      if (!h.shell) const PopupMenuItem(value: 'edit', child: Text('Edit')),
                      const PopupMenuItem(value: 'delete', child: Text('Delete')),
                    ],
                  ],
                ),
              ],
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                if (h.shell) ...[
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
                ],
                for (final f in h.folders)
                  OutlinedButton.icon(
                    icon: const Icon(Icons.folder_shared_outlined, size: 18),
                    label: Text(f.label),
                    onPressed: () => Navigator.push(
                      context,
                      MaterialPageRoute<void>(
                        builder: (_) => FilesScreen(host: h, path: f.path),
                      ),
                    ),
                  ),
                for (final path in app.store.places(h.id))
                  OutlinedButton.icon(
                    icon: const Icon(Icons.star_outline, size: 18),
                    label: Text(p.posix.basename(path).isEmpty ? path : p.posix.basename(path)),
                    onPressed: () => Navigator.push(
                      context,
                      MaterialPageRoute<void>(builder: (_) => FilesScreen(host: h, path: path)),
                    ),
                  ),
                if (Platform.isWindows && h.shell && h.hostname == '192.168.100.14')
                  FilledButton.tonalIcon(
                    icon: const Icon(Icons.desktop_windows_outlined, size: 18),
                    label: const Text('Remote Desktop'),
                    onPressed: () => Navigator.push(
                      context,
                      MaterialPageRoute<void>(builder: (_) => DesktopControlScreen(host: h)),
                    ),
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
        if (await stopCopiesFirst(context, hostId: h.id, action: 'Disconnect')) app.connections.disconnect(h.id);
      case 'edit':
        await editHost(context, h);
      case 'test':
        await _testConnection(context, h);
      case 'command':
        final List<Host> chain;
        try {
          chain = route(h, app.store.byId);
        } catch (e) {
          toast('$e', error: true);
          return;
        }
        final jumps = chain.sublist(0, chain.length - 1).map((j) => '${j.username}@${j.hostname}:${j.port}');
        final cmd = [
          'ssh',
          if (jumps.isNotEmpty) '-J ${jumps.join(',')}',
          if (h.port != 22) '-p ${h.port}',
          '${h.username}@${h.hostname}',
        ].join(' ');
        await Clipboard.setData(ClipboardData(text: cmd));
        toast(cmd);
      case 'hostkey':
        if (await confirm(
          context,
          'Forget host key',
          'Only when ${h.name} was reinstalled. On the next connection compare its new fingerprint '
          'with its admin before accepting.',
          ok: 'Forget',
        )) {
          await app.store.knownHosts.forget(h.id);
          toast('Host key forgotten.');
        }
      case 'delete':
        if (!context.mounted) return;
        if (await confirm(context, 'Delete ${h.name}', 'Remove it from the list on this device?', ok: 'Delete')) {
          if (!context.mounted || !await stopCopiesFirst(context, hostId: h.id, action: 'Delete')) return;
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
    // A second press stops it (the tunnels card above still opens it).
    return on
        ? Tooltip(
            message: 'Stop',
            child: FilledButton.icon(
              icon: const Icon(Icons.stop_circle_outlined, size: 18),
              label: Text(label),
              onPressed: () => App.i.tunnels.stop(host, forward),
            ),
          )
        : OutlinedButton.icon(
            icon: Icon(
              _isDesktop(forward)
                  ? Icons.desktop_windows_outlined
                  : (forward.url.isEmpty ? Icons.swap_horiz : Icons.language),
              size: 18,
            ),
            label: Text(label),
            onPressed: () => useForward(context, host, forward),
          );
  }
}

bool _isDesktop(Forward f) => desktopApps.keys.any((k) => f.url.startsWith('$k:'));

/// A computer, tinted when connected, with a green dot.
class _HostIcon extends StatelessWidget {
  const _HostIcon({required this.connected, required this.scheme, this.desktop = false});
  final bool connected;
  final bool desktop;
  final ColorScheme scheme;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: 42,
    height: 42,
    child: Stack(
      children: [
        Container(
          width: 40,
          height: 40,
          decoration: BoxDecoration(
            color: connected ? scheme.primaryContainer : scheme.surfaceContainerHighest,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Icon(
            desktop ? Icons.desktop_windows_outlined : Icons.dns_outlined,
            size: 22,
            color: connected ? scheme.onPrimaryContainer : scheme.onSurfaceVariant,
          ),
        ),
        if (connected)
          Positioned(
            right: 0,
            bottom: 0,
            child: Container(
              width: 13,
              height: 13,
              decoration: BoxDecoration(
                color: const Color(0xFF2EB872),
                shape: BoxShape.circle,
                border: Border.all(color: scheme.surfaceContainerLow, width: 2),
              ),
            ),
          ),
      ],
    ),
  );
}

/// Each step on the way to [h], one after the other: the LNGS network, then
/// every computer of the route. Shows where it stops, and why.
Future<void> _testConnection(BuildContext context, Host h) async {
  final app = App.i;
  final List<Host> chain;
  try {
    chain = route(h, app.store.byId);
  } catch (e) {
    toast('$e', error: true);
    return;
  }
  final steps = ValueNotifier<List<(String, bool?, String)>>([]);
  void set(int i, (String, bool?, String) v) {
    final l = [...steps.value];
    i < l.length ? l[i] = v : l.add(v);
    steps.value = l;
  }

  Future<void> run() async {
    var i = 0;
    final first = chain.first;
    if (needsLngsVpn(first.hostname)) {
      set(i, ('LNGS network', null, ''));
      final up = await reachable(first.hostname, port: first.port);
      set(i++, ('LNGS network', up, up ? '' : 'No answer: is the VPN on?'));
      if (!up) return;
    }
    for (final hop in chain) {
      set(i, (hop.name, null, ''));
      try {
        await app.connections.client(hop);
        set(i++, (hop.name, true, '${hop.username}@${hop.hostname}'));
      } catch (e) {
        set(i++, (hop.name, false, e is ConnectError ? e.message : '$e'));
        return;
      }
    }
  }

  run();
  await showDialog<void>(
    context: context,
    builder: (c) => AlertDialog(
      title: Text(h.name),
      content: ValueListenableBuilder(
        valueListenable: steps,
        builder: (c, l, _) => Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final (name, ok, note) in l)
              ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                leading: ok == null
                    ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                    : Icon(ok ? Icons.check_circle : Icons.cancel, color: ok ? const Color(0xFF2EB872) : Colors.red.shade400),
                title: Text(name),
                subtitle: note.isEmpty ? null : Text(note),
              ),
          ],
        ),
      ),
      actions: [TextButton(onPressed: () => Navigator.pop(c), child: const Text('Close'))],
    ),
  );
}
