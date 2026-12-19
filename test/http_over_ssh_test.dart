import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:bellotti_connect/http_over_ssh.dart';
import 'package:dartssh2/dartssh2.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late HttpServer server;
  late ChannelOpener open;
  final seen = <HttpHeaders>[];

  setUp(() async {
    seen.clear();
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.autoCompress = false;
    server.listen((r) async {
      seen.add(r.headers);
      switch (r.uri.path) {
        case '/json':
          r.response.headers.contentType = ContentType.json;
          r.response.contentLength = -1; // chunked
          r.response.write(jsonEncode({'run': 12, 'text': 'é' * 5000}));
        case '/length':
          final b = utf8.encode('{"ok":true}');
          r.response.contentLength = b.length;
          r.response.add(b);
        case '/gzip':
          final b = gzip.encode(utf8.encode('{"z":1}'));
          r.response.headers.set('content-encoding', 'gzip');
          r.response.contentLength = b.length;
          r.response.add(b);
        case '/keepalive':
          // Answers and keeps the connection open, ignoring "Connection: close".
          r.response.persistentConnection = true;
          final b = utf8.encode('{"kept":true}');
          r.response.contentLength = b.length;
          r.response.add(b);
        case '/slow':
          await Future<void>.delayed(const Duration(seconds: 3));
        default:
          r.response.statusCode = 401;
          r.response.write('{"message":"Log in first"}');
      }
      await r.response.close();
    });
    open = () => SSHSocket.connect('127.0.0.1', server.port);
  });
  tearDown(() => server.close(force: true));

  test('chunked JSON, with the token sent', () async {
    final r = await httpGet(open, '/json?x=1', headers: {'Authorization': 'Bearer wdq_x'});
    expect(r.status, 200);
    expect(r.json['run'], 12);
    expect((r.json['text'] as String).length, 5000);
    expect(seen.single.value('authorization'), 'Bearer wdq_x');
  });

  test('content length and gzip', () async {
    expect((await httpGet(open, '/length')).json, {'ok': true});
    expect((await httpGet(open, '/gzip')).json, {'z': 1});
  });

  test('a whole reply is taken even when the server keeps the connection', () async {
    // A raw server that answers and never closes (Dart's HttpServer would).
    final raw = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(raw.close);
    final held = <Socket>[];
    raw.listen((c) {
      held.add(c);
      c.listen((_) {
        c.add(utf8.encode('HTTP/1.1 200 OK\r\nContent-Length: 13\r\nContent-Type: application/json\r\n\r\n{"kept":true}'));
      });
    });
    addTearDown(() {
      for (final c in held) {
        c.destroy();
      }
    });
    final r = await httpGet(() => SSHSocket.connect('127.0.0.1', raw.port), '/x', timeout: const Duration(seconds: 3));
    expect(r.json, {'kept': true});
    final chunked = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(chunked.close);
    chunked.listen((c) {
      held.add(c);
      c.listen((_) {
        c.add(utf8.encode('HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n4\r\n{"a"\r\n'));
        c.add(utf8.encode('3\r\n:1}\r\n0\r\n\r\n'));
      });
    });
    final r2 = await httpGet(() => SSHSocket.connect('127.0.0.1', chunked.port), '/x', timeout: const Duration(seconds: 3));
    expect(r2.json, {'a': 1});
  });

  test('a bad header is refused before anything is opened', () async {
    var opened = false;
    Future<SSHSocket> counting() {
      opened = true;
      return open();
    }
    await expectLater(httpGet(counting, '/json', headers: {'Authorization': 'Bearer a\nb'}), throwsA(isA<HttpError>()));
    expect(opened, isFalse);
  });

  test('an error status is returned, not thrown', () async {
    final r = await httpGet(open, '/nope');
    expect(r.status, 401);
    expect(r.json['message'], 'Log in first');
  });

  test('a server that does not answer in time', () async {
    expect(() => httpGet(open, '/slow', timeout: const Duration(milliseconds: 300)), throwsA(isA<HttpError>()));
  });

  test('no header injection', () async {
    expect(() => httpGet(open, '/a b'), throwsA(isA<HttpError>()));
    expect(() => httpGet(open, '/a', headers: {'X': 'a\r\nB: c'}), throwsA(isA<HttpError>()));
  });

  test('a cut reply is an error', () {
    final raw = Uint8List.fromList(latin1.encode('HTTP/1.1 200 OK\r\nContent-Length: 50\r\n\r\n{"a":'));
    expect(() => parseReply(raw), throwsA(isA<HttpError>()));
    expect(() => parseReply(Uint8List.fromList(latin1.encode('garbage'))), throwsA(isA<HttpError>()));
  });
}
