/// HTTP/1.1 GET requests sent through an SSH channel (a direct-tcpip
/// forward), so a page behind a jump host is read without opening a port on
/// this device. Pure Dart, tested against a local server.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dartssh2/dartssh2.dart';

/// Opens a new channel to the web server (one per request).
typedef ChannelOpener = Future<SSHSocket> Function();

class HttpReply {
  HttpReply(this.status, this.headers, this.body);
  final int status;

  /// Lower-case names.
  final Map<String, String> headers;
  final Uint8List body;

  String get text => utf8.decode(body, allowMalformed: true);
  dynamic get json => jsonDecode(text);
}

class HttpError implements Exception {
  HttpError(this.message);
  final String message;
  @override
  String toString() => message;
}

/// The largest reply read (a logbook page is far smaller).
const maxReply = 16 * 1024 * 1024;

Future<HttpReply> httpGet(
  ChannelOpener open,
  String path, {
  String host = 'localhost',
  Map<String, String> headers = const {},
  Duration timeout = const Duration(seconds: 20),
}) async {
  if (!path.startsWith('/') || path.contains(RegExp(r'[\r\n ]'))) throw HttpError('Bad path: $path');
  final SSHSocket ch;
  try {
    ch = await open().timeout(timeout);
  } on TimeoutException {
    throw HttpError('The web server does not answer.');
  }
  final head = StringBuffer()
    ..write('GET $path HTTP/1.1\r\n')
    ..write('Host: $host\r\n')
    ..write('Accept: application/json\r\n')
    ..write('Accept-Encoding: identity\r\n')
    ..write('Connection: close\r\n');
  headers.forEach((k, v) {
    if (k.contains(RegExp(r'[\r\n:]')) || v.contains(RegExp(r'[\r\n]'))) throw HttpError('Bad header $k');
    head.write('$k: $v\r\n');
  });
  head.write('\r\n');
  final data = BytesBuilder(copy: false);
  try {
    ch.sink.add(utf8.encode(head.toString()));
    await ch.stream
        .map((chunk) {
          data.add(chunk);
          if (data.length > maxReply) throw HttpError('The reply is too large.');
          return null;
        })
        .drain<void>()
        .timeout(timeout);
  } on TimeoutException {
    throw HttpError('The web server took too long to answer.');
  } finally {
    ch.destroy();
  }
  return parseReply(data.takeBytes());
}

/// A complete HTTP/1.1 reply (the connection was closed after it).
HttpReply parseReply(Uint8List raw) {
  final end = _find(raw, const [13, 10, 13, 10]);
  if (end < 0) throw HttpError('The web server closed the connection without an answer.');
  final lines = latin1.decode(raw.sublist(0, end)).split('\r\n');
  final m = RegExp(r'^HTTP/1\.[01] (\d{3})').firstMatch(lines.first);
  if (m == null) throw HttpError('Not an HTTP answer.');
  final headers = <String, String>{};
  for (final l in lines.skip(1)) {
    final i = l.indexOf(':');
    if (i > 0) headers[l.substring(0, i).trim().toLowerCase()] = l.substring(i + 1).trim();
  }
  var body = Uint8List.sublistView(raw, end + 4);
  if ((headers['transfer-encoding'] ?? '').toLowerCase().contains('chunked')) {
    body = _unchunk(body);
  } else if (headers['content-length'] != null) {
    final n = int.tryParse(headers['content-length']!);
    if (n == null || n > body.length) throw HttpError('The answer was cut short.');
    body = Uint8List.sublistView(body, 0, n);
  }
  if ((headers['content-encoding'] ?? '').toLowerCase() == 'gzip') {
    body = Uint8List.fromList(gzip.decode(body));
  }
  return HttpReply(int.parse(m.group(1)!), headers, body);
}

Uint8List _unchunk(Uint8List b) {
  final out = BytesBuilder(copy: false);
  var i = 0;
  while (true) {
    final eol = _find(b, const [13, 10], i);
    if (eol < 0) throw HttpError('The answer was cut short.');
    final size = int.tryParse(latin1.decode(b.sublist(i, eol)).split(';').first.trim(), radix: 16);
    if (size == null) throw HttpError('Bad chunked answer.');
    if (size == 0) return out.takeBytes();
    final start = eol + 2;
    if (start + size > b.length) throw HttpError('The answer was cut short.');
    out.add(Uint8List.sublistView(b, start, start + size));
    i = start + size + 2;
  }
}

int _find(List<int> hay, List<int> needle, [int from = 0]) {
  outer:
  for (var i = from; i <= hay.length - needle.length; i++) {
    for (var j = 0; j < needle.length; j++) {
      if (hay[i + j] != needle[j]) continue outer;
    }
    return i;
  }
  return -1;
}
