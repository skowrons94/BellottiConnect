import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dartssh2/dartssh2.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:xterm/xterm.dart';

import '../app.dart';
import '../model.dart';
import '../store.dart';

class TerminalScreen extends StatefulWidget {
  const TerminalScreen({super.key, required this.host});
  final Host host;

  @override
  State<TerminalScreen> createState() => _TerminalScreenState();
}

class _TerminalScreenState extends State<TerminalScreen> {
  final terminal = Terminal(maxLines: 10000);
  final controller = TerminalController();
  final _terminalFocus = FocusNode();
  static const _pasteShortcut = SingleActivator(LogicalKeyboardKey.keyV, control: true, shift: true);
  SSHSession? _session;
  bool _ctrl = false;
  bool _ended = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_start());
    });
  }

  Future<void> _start() async {
    setState(() => _ended = false);
    terminal.write('Connecting to ${widget.host.name}…\r\n');
    final session = await withHost(context, widget.host, () async {
      final client = await App.i.connections.client(widget.host);
      return client.shell(
        pty: SSHPtyConfig(width: terminal.viewWidth, height: terminal.viewHeight),
      );
    });
    if (!mounted) {
      session?.close(); // the screen was left while connecting
      return;
    }
    if (session == null) {
      terminal.write('Not connected.\r\n');
      if (mounted) setState(() => _ended = true);
      return;
    }
    _session = session;
    setState(() {});
    _terminalFocus.requestFocus();
    terminal.onResize = (w, h, pw, ph) => session.resizeTerminal(w, h, pw, ph);
    terminal.onOutput = (data) {
      if (_ctrl && data.length == 1) {
        final c = data.toUpperCase().codeUnitAt(0);
        if (c >= 64 && c < 96) data = String.fromCharCode(c - 64);
        setState(() => _ctrl = false);
      }
      session.write(utf8.encode(data));
    };
    session.stdout.cast<List<int>>().transform(const Utf8Decoder(allowMalformed: true)).listen(terminal.write);
    session.stderr.cast<List<int>>().transform(const Utf8Decoder(allowMalformed: true)).listen(terminal.write);
    session.done.then((_) {
      _session = null;
      terminal.onResize = null;
      terminal.onOutput = null; // typing after the end goes nowhere
      terminal.write('\r\n[closed]\r\n');
      if (mounted) setState(() => _ended = true);
    });
  }

  @override
  void dispose() {
    _session?.close();
    _terminalFocus.dispose();
    super.dispose();
  }

  Future<void> _paste() async {
    final session = _session;
    if (session == null) return;
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    if (!mounted || !identical(session, _session)) return;
    final text = data?.text;
    if (text == null || text.isEmpty) return;
    terminal.paste(text);
    controller.clearSelection();
    _terminalFocus.requestFocus();
  }

  KeyEventResult _handleWindowsKey(FocusNode _, KeyEvent event) {
    if (!_pasteShortcut.accepts(event, HardwareKeyboard.instance)) return KeyEventResult.ignored;
    unawaited(_paste());
    return KeyEventResult.handled;
  }

  void _key(TerminalKey k) => terminal.keyInput(k);
  void _text(String s) => terminal.textInput(s);

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.host.name),
        actions: [
          if (Platform.isWindows)
            IconButton(
              tooltip: 'Paste (Ctrl+Shift+V)',
              icon: const Icon(Icons.content_paste),
              onPressed: _session == null ? null : _paste,
            ),
          if (_ended) IconButton(tooltip: 'Reconnect', icon: const Icon(Icons.refresh), onPressed: _start),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            ValueListenableBuilder<String?>(
              valueListenable: App.i.busy,
              builder: (_, b, _) => b == null ? const SizedBox.shrink() : const LinearProgressIndicator(),
            ),
            Expanded(
              child: TerminalView(
                terminal,
                controller: controller,
                focusNode: _terminalFocus,
                autofocus: true,
                hardwareKeyboardOnly: Platform.isWindows,
                onKeyEvent: Platform.isWindows ? _handleWindowsKey : null,
                keyboardType: TextInputType.visiblePassword,
                textStyle: const TerminalStyle(fontSize: 13),
                theme: Theme.of(context).brightness == Brightness.dark ? TerminalThemes.defaultTheme : _lightTerminal,
              ),
            ),
            if (isMobile) _keys(context),
          ],
        ),
      ),
    );
  }

  Widget _keys(BuildContext context) {
    Widget b(String label, VoidCallback onTap, {bool on = false}) => Padding(
      padding: const EdgeInsets.symmetric(horizontal: 2),
      child: on
          ? FilledButton(onPressed: onTap, style: _style, child: Text(label))
          : OutlinedButton(onPressed: onTap, style: _style, child: Text(label)),
    );
    return Material(
      color: Theme.of(context).colorScheme.surfaceContainer,
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.all(4),
        child: Row(
          children: [
            b('Esc', () => _key(TerminalKey.escape)),
            b('Tab', () => _key(TerminalKey.tab)),
            b('Ctrl', () => setState(() => _ctrl = !_ctrl), on: _ctrl),
            b('^C', () => terminal.keyInput(TerminalKey.keyC, ctrl: true)),
            b('←', () => _key(TerminalKey.arrowLeft)),
            b('↑', () => _key(TerminalKey.arrowUp)),
            b('↓', () => _key(TerminalKey.arrowDown)),
            b('→', () => _key(TerminalKey.arrowRight)),
            for (final s in ['|', '/', '~', '-', '*', '>']) b(s, () => _text(s)),
          ],
        ),
      ),
    );
  }

  static final _style = ButtonStyle(
    minimumSize: WidgetStateProperty.all(const Size(44, 36)),
    padding: WidgetStateProperty.all(const EdgeInsets.symmetric(horizontal: 8)),
  );
}

/// The terminal in light mode: dark text on white, colours readable on it.
const _lightTerminal = TerminalTheme(
  cursor: Color(0xAA333333),
  selection: Color(0x553B8EEA),
  foreground: Color(0xFF1F1F1F),
  background: Color(0xFFFFFFFF),
  black: Color(0xFF000000),
  red: Color(0xFFCD3131),
  green: Color(0xFF00803A),
  yellow: Color(0xFF946C00),
  blue: Color(0xFF0451A5),
  magenta: Color(0xFFBC05BC),
  cyan: Color(0xFF0E7D9C),
  white: Color(0xFF555555),
  brightBlack: Color(0xFF666666),
  brightRed: Color(0xFFCD3131),
  brightGreen: Color(0xFF14A05A),
  brightYellow: Color(0xFFB5890A),
  brightBlue: Color(0xFF0451A5),
  brightMagenta: Color(0xFFBC05BC),
  brightCyan: Color(0xFF0E7D9C),
  brightWhite: Color(0xFF7F7F7F),
  searchHitBackground: Color(0xFFFFFF2B),
  searchHitBackgroundCurrent: Color(0xFF31FF26),
  searchHitForeground: Color(0xFF000000),
);
