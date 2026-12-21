/// Desktop: an icon in the menu bar (macOS) or the taskbar tray (Windows,
/// Linux) whose menu opens pages, files and terminals and lists the running
/// tunnels. Closing the window only hides it, so the app (and its tunnels)
/// keeps running in the menu bar or tray; Quit in the menu ends everything.
library;

import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart' show AlertDialog, FilledButton, Navigator, Text, TextButton, showDialog;
import 'package:tray_manager/tray_manager.dart' as tray;
import 'package:window_manager/window_manager.dart' as wm;

import 'app.dart';
import 'model.dart';
import 'shortcuts.dart';
import 'ui/home.dart' show openUrl;

bool get isDesktop => Platform.isMacOS || Platform.isWindows || Platform.isLinux;

class Desktop {
  Desktop._();
  static final i = Desktop._();

  tray.TrayIcon? _icon;
  wm.Window? _window;

  bool get _busy => App.i.tunnels.all.isNotEmpty || App.i.store.hosts.any((h) => App.i.connections.isConnected(h.id));

  /// Native menus free themselves when collected: keep the current ones.
  final _keep = <Object>[];
  Timer? _rebuild;
  String? _shown;

  Future<void> start() async {
    if (!isDesktop) return;
    _window = wm.WindowManager.instance.getCurrent();
    _window?.addListener((e) {
      // Closing only hides the window, as other menu-bar apps do: tunnels
      // and copies keep running, the tray menu brings it back and Quit there
      // ends the app. Without a tray, a running copy is asked about first;
      // otherwise closing quits. Linux hides (after asking) only while
      // something is connected, as its panel may not show the icon. On macOS
      // the window itself hides on close (MainFlutterWindow.swift): no close
      // request arrives here.
      if (e is! wm.WindowCloseRequestedEvent) return;
      if (_icon != null && (!Platform.isLinux || _busy)) {
        e.request.cancel();
        // A Linux panel may not show tray icons (GNOME without its
        // extension): there the window would be gone for good. Ask.
        if (Platform.isLinux) {
          _askHide();
        } else {
          _window?.hide();
        }
      } else if (App.i.syncs.copying) {
        e.request.cancel();
        quit();
      }
    });
    try {
      final icon = tray.TrayIcon.create();
      if (icon == null) return;
      _icon = icon;
      // macOS draws a template image in the menu bar's own colour.
      icon.icon = tray.ImageAsset.fromAsset(
        Platform.isMacOS ? 'assets/icon/tray_template.png' : 'assets/icon/tray.png',
      );
      if (Platform.isMacOS) icon.isIconTemplate = true;
      icon.setTooltip('Bellotti Connect');
      // macOS: a click or a right click opens the menu, as in the menu bar.
      // Windows: a click shows the window, a right click the menu. Linux: the
      // panel decides.
      icon.setContextMenuTrigger(
        Platform.isWindows ? tray.ContextMenuTrigger.rightClicked : tray.ContextMenuTrigger.clicked,
      );
      if (Platform.isWindows) {
        icon.addListener((e) {
          if (e is tray.TrayIconClickedEvent) show();
        });
      } else if (Platform.isMacOS) {
        icon.addListener((e) {
          if (e is tray.TrayIconRightClickedEvent) icon.openContextMenu();
        });
      }
      _build();
      icon.setVisible(true);
      // At most every 300 ms (sync progress changes far more often: a
      // debounce would never fire during a copy).
      App.i.changes.listen((_) {
        _rebuild ??= Timer(const Duration(milliseconds: 300), () {
          _rebuild = null;
          _build();
        });
      });
    } catch (_) {
      _icon = null; // no tray here (e.g. a panel without one): the window works as before
    }
  }

  Future<void> _askHide() async {
    final ctx = navigatorKey.currentContext;
    if (ctx == null) return;
    final keep = await showDialog<bool>(
      context: ctx,
      builder: (c) => AlertDialog(
        title: const Text('Keep running?'),
        content: const Text('Connections and copies go on; the tray icon brings the window back.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Quit')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Keep running')),
        ],
      ),
    );
    if (keep == true) {
      _window?.hide();
    } else if (keep == false) {
      await quit();
    }
  }

  Future<void> show() async {
    _window?.show();
    _window?.focus();
  }

  /// Show the window, then run [action] in it.
  Future<void> _run(String action) async {
    await show();
    await runAction(action);
  }

  Future<void> quit() async {
    if (App.i.syncs.copying) {
      await show();
      if (!await stopCopiesFirst(null, action: 'Quit')) return;
    }
    await App.i.tunnels.stopAll();
    App.i.connections.disconnectAll();
    exit(0);
  }

  void _build() {
    final icon = _icon;
    if (icon == null) return;
    final keep = <Object>[];
    tray.Menu menu() => tray.Menu.create()!..also(keep.add);
    tray.MenuItem item(tray.Menu m, String label, {void Function()? onClick, bool? checked, bool enabled = true}) {
      final it = tray.MenuItem.createWithLabelAndType(
        label,
        checked == null ? tray.MenuItemType.normal : tray.MenuItemType.checkbox,
      )!;
      if (checked != null) it.state = checked ? tray.MenuItemState.checked : tray.MenuItemState.unchecked;
      it.isEnabled = enabled;
      if (onClick != null) {
        it.addListener((e) {
          if (e is tray.MenuItemClickedEvent) onClick();
        });
      }
      keep.add(it);
      m.addItem(it);
      return it;
    }

    final app = App.i;
    final daq = daqLines();
    // Only when something shown changed (sync progress changes often).
    final key = [
      for (final l in daq) l.text,
      for (final t in app.tunnels.all) '${t.forward.label}${t.host.id}${t.localPort}',
      for (final h in app.store.hosts) '${_hostLabel(h)}${h.forwards.map((f) => app.tunnels.find(h, f)?.localPort)}',
    ].join('|');
    if (key == _shown) return;
    _shown = key;
    final root = menu();
    item(root, 'Open Bellotti Connect', onClick: show);
    if (daq.isNotEmpty) {
      root.addSeparator();
      for (final l in daq) {
        item(root, l.text, onClick: () => _run(l.action));
      }
    }
    try {
      icon.setTooltip(daq.isEmpty ? 'Bellotti Connect' : daq.map((l) => l.text).join('\n'));
    } catch (_) {}
    final tunnels = app.tunnels.all;
    if (tunnels.isNotEmpty) {
      root.addSeparator();
      item(root, 'Running', enabled: false);
      for (final t in tunnels) {
        final sub = menu();
        if (t.url.isNotEmpty) item(sub, 'Open', onClick: () => openUrl(t.url));
        item(sub, 'Stop', onClick: () => app.tunnels.stop(t.host, t.forward));
        item(root, '${t.forward.label} · ${t.host.name}  :${t.localPort}').submenu = sub;
      }
    }
    root.addSeparator();
    for (final h in app.store.hosts) {
      item(root, _hostLabel(h)).submenu = _hostMenu(h, menu, item);
    }
    root.addSeparator();
    if (tunnels.isNotEmpty || app.store.hosts.any((h) => app.connections.isConnected(h.id))) {
      item(
        root,
        'Disconnect all',
        onClick: () async {
          if (app.syncs.copying) await show();
          if (!await stopCopiesFirst(null, action: 'Disconnect')) return;
          await app.tunnels.stopAll();
          app.connections.disconnectAll();
        },
      );
    }
    item(root, 'Quit Bellotti Connect', onClick: quit);
    icon.setContextMenu(root);
    _keep
      ..clear()
      ..addAll(keep);
  }

  String _hostLabel(Host h) => App.i.connections.isConnected(h.id) ? '● ${h.name}' : h.name;

  tray.Menu _hostMenu(
    Host h,
    tray.Menu Function() menu,
    tray.MenuItem Function(tray.Menu, String, {void Function()? onClick, bool? checked, bool enabled}) item,
  ) {
    final app = App.i;
    final m = menu();
    for (final f in h.forwards) {
      final running = app.tunnels.find(h, f);
      item(
        m,
        running == null ? f.label : '${f.label}  :${running.localPort}',
        checked: running != null,
        onClick: running != null && running.url.isNotEmpty ? () => openUrl(running.url) : () => _run(pageAction(h, f)),
      );
    }
    if (h.forwards.isNotEmpty) m.addSeparator();
    if (h.shell) {
      item(m, 'Files', onClick: () => _run(filesAction(h)));
      item(m, 'Terminal', onClick: () => _run(terminalAction(h)));
    }
    if (app.connections.isConnected(h.id)) {
      m.addSeparator();
      item(m, 'Disconnect', onClick: () async {
        if (app.syncs.uses(h.id)) await show();
        if (await stopCopiesFirst(null, hostId: h.id, action: 'Disconnect')) app.connections.disconnect(h.id);
      });
    }
    return m;
  }
}

extension<T> on T {
  T also(void Function(T) f) {
    f(this);
    return this;
  }
}
