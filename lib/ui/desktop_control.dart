import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:dartssh2/dartssh2.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:webview_flutter_windows/webview_flutter_windows.dart';

import '../app.dart';
import '../model.dart';
import '../ssh.dart';

class DesktopControlScreen extends StatefulWidget {
  const DesktopControlScreen({super.key, required this.host});

  final Host host;

  @override
  State<DesktopControlScreen> createState() => _DesktopControlScreenState();
}

class _DesktopControlScreenState extends State<DesktopControlScreen> {
  final _webview = WebviewController();
  _DesktopBridge? _bridge;
  StreamSubscription<dynamic>? _messageSubscription;
  String? _error;
  bool _ready = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_connect());
    });
  }

  Future<void> _connect() async {
    final remote = await withHost(context, widget.host, () async {
      final client = await App.i.connections.client(widget.host);
      final result = await client
          .runWithResult(r'''
set -e
systemctl --user start bellotti-desktop.service
password=${XDG_RUNTIME_DIR:?}/bellotti-desktop/vnc-password
for attempt in {1..30}; do
  if test -s "$password" && ss -H -ltn 'sport = :5900' | grep -q '127.0.0.1:5900'; then
    cat "$password"
    exit 0
  fi
  sleep .5
done
exit 1
''')
          .timeout(const Duration(seconds: 25));
      final password = utf8.decode(result.stdout).trim();
      if (result.exitCode != 0 ||
          !RegExp(r'^[a-f0-9]{8}$').hasMatch(password)) {
        throw ConnectError(
          'The DAQ remote desktop session is not ready.',
        );
      }
      return (client: client, password: password);
    });
    if (!mounted) return;
    if (remote == null) {
      setState(() => _error = 'Could not start the DAQ remote desktop.');
      return;
    }

    try {
      final bridge = await _DesktopBridge.open(remote.client);
      if (!mounted) {
        await bridge.close();
        return;
      }
      _bridge = bridge;
      await _webview.initialize().timeout(const Duration(seconds: 20));
      if (!mounted) return;
      await _webview.setPopupWindowPolicy(WebviewPopupWindowPolicy.deny);
      if (!mounted) return;
      _messageSubscription = _webview.webMessage.listen((message) {
        if (message == 'bellotti-viewer-ready') {
          unawaited(_startViewer(remote.password));
        }
      });
      setState(() => _ready = true);
      await WidgetsBinding.instance.endOfFrame;
      if (mounted) await _webview.loadUrl(bridge.viewer.toString());
    } on Exception {
      if (mounted) {
        setState(
          () => _error = 'Could not open the Windows desktop viewer.',
        );
      }
      await _bridge?.close();
    }
  }

  Future<void> _startViewer(String password) async {
    try {
      await _webview
          .executeScript('window.startDesktop(${jsonEncode(password)})')
          .timeout(const Duration(seconds: 10));
    } on Exception {
      if (mounted) {
        setState(() => _error = 'The Windows desktop viewer is not responding.');
      }
    }
  }

  @override
  void dispose() {
    unawaited(_messageSubscription?.cancel());
    unawaited(_webview.dispose());
    unawaited(_bridge?.close());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text('Remote Desktop · ${widget.host.name}')),
    body: _error != null
        ? Center(child: Text(_error!))
        : _ready
        ? Webview(
            _webview,
            permissionRequested: (_, _, _) async =>
                WebviewPermissionDecision.deny,
          )
        : const Center(child: CircularProgressIndicator()),
  );
}

/// Serves the bundled viewer locally. Only the RFB session crosses SSH.
class _DesktopBridge {
  _DesktopBridge(this._server, this._client, this._token) {
    _server.listen(_handle);
  }

  static Future<_DesktopBridge> open(SSHClient client) async {
    final random = Random.secure();
    final token = List.generate(
      24,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    return _DesktopBridge(server, client, token);
  }

  final HttpServer _server;
  final SSHClient _client;
  final String _token;
  final _channels = <WebSocket, SSHForwardChannel>{};
  bool _closed = false;

  Uri get viewer => Uri(
    scheme: 'http',
    host: '127.0.0.1',
    port: _server.port,
    path: '/$_token/desktop.html',
  );

  Future<void> _handle(HttpRequest request) async {
    final path = request.uri.pathSegments;
    if (request.method != 'GET' || path.length < 2 || path.first != _token) {
      request.response.statusCode = HttpStatus.notFound;
      await request.response.close();
      return;
    }
    final file = path.skip(1).join('/');
    if (file == 'rfb') {
      if (request.headers.value('origin') != viewer.origin ||
          !WebSocketTransformer.isUpgradeRequest(request)) {
        request.response.statusCode = HttpStatus.forbidden;
        await request.response.close();
        return;
      }
      await _connectRfb(request);
      return;
    }
    if (path.any(
          (segment) =>
              segment.isEmpty ||
              segment == '..' ||
              segment.contains('/') ||
              segment.contains('\\'),
        ) ||
        !(file == 'desktop.html' ||
            file == 'desktop.js' ||
            file.startsWith('core/') ||
            file.startsWith('vendor/'))) {
      request.response.statusCode = HttpStatus.notFound;
      await request.response.close();
      return;
    }
    try {
      final asset = await rootBundle.load('assets/novnc/$file');
      final response = request.response;
      response.headers.contentType = file.endsWith('.html')
          ? ContentType.html
          : ContentType('text', 'javascript', charset: 'utf-8');
      response.headers.set('X-Content-Type-Options', 'nosniff');
      response.headers.set(
        'Content-Security-Policy',
        "default-src 'self'; style-src 'unsafe-inline'; img-src 'self' data: blob:; worker-src 'self' blob:; connect-src 'self' ws://127.0.0.1:${_server.port}",
      );
      response.contentLength = asset.lengthInBytes;
      response.add(
        asset.buffer.asUint8List(asset.offsetInBytes, asset.lengthInBytes),
      );
      await response.close();
    } on FlutterError {
      request.response.statusCode = HttpStatus.notFound;
      await request.response.close();
    }
  }

  Future<void> _connectRfb(HttpRequest request) async {
    final socket = await WebSocketTransformer.upgrade(
      request,
      compression: CompressionOptions.compressionOff,
      protocolSelector: (protocols) =>
          protocols.contains('binary') ? 'binary' : null,
    );
    SSHForwardChannel? channel;
    Future<void>? sendingToViewer;
    try {
      channel = await _client
          .forwardLocal('127.0.0.1', 5900)
          .timeout(const Duration(seconds: 12));
      if (_closed) return;
      _channels[socket] = channel;
      sendingToViewer = socket.addStream(channel.stream);
      await Future.any([
        sendingToViewer,
        channel.sink.addStream(
          socket.where((message) => message is List<int>).cast<List<int>>(),
        ),
        channel.done,
      ]);
    } on Exception {
      // noVNC reports a disconnect when the transport is closed.
    } finally {
      _channels.remove(socket);
      channel?.destroy();
      // WebSocket.close cannot run while addStream still owns its sink.
      await sendingToViewer?.catchError((Object _) {});
      await socket.close();
    }
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    for (final channel in _channels.values.toList()) {
      channel.destroy();
    }
    await _server.close(force: true);
  }
}
