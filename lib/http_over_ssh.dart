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
  HttpError(this.message, {this.sent = true});
  final String message;

  /// Whether the request may have reached the server (false: certainly not).
  final bool sent;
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
  int limit = maxReply,
}) => httpRequest(open, 'GET', path, host: host, headers: headers, timeout: timeout, limit: limit);

/// One request; [body] is sent with its Content-Length (and [headers] should
/// name its Content-Type).
Future<HttpReply> httpRequest(
  ChannelOpener open,
  String method,
  String path, {
  List<int>? body,
  String host = 'localhost',
  Map<String, String> headers = const {},
  Duration timeout = const Duration(seconds: 20),
  int limit = maxReply,
}) async {
  if (!path.startsWith('/') || path.contains(RegExp(r'[\x00-\x20\x7f]'))) throw HttpError('Bad path: $path', sent: false);
  if (!RegExp(r'^[A-Z]+$').hasMatch(method)) throw HttpError('Bad method: $method', sent: false);
  // Checked before a channel is opened, so a bad value never leaks one.
  headers.forEach((k, v) {
    if (!RegExp(r"^[!#$%&'*+.^_`|~0-9A-Za-z-]+$").hasMatch(k) || v.contains(RegExp(r'[\x00-\x08\x0a-\x1f\x7f]'))) {
      throw HttpError('Bad header $k (a pasted token with a line break?)', sent: false);
    }
  });
  final head = StringBuffer()
    ..write('$method $path HTTP/1.1\r\n')
    ..write('Host: $host\r\n')
    ..write('Accept: application/json\r\n')
    ..write('Accept-Encoding: identity\r\n')
    ..write('Connection: close\r\n');
  headers.forEach((k, v) => head.write('$k: $v\r\n'));
  if (body != null) head.write('Content-Length: ${body.length}\r\n');
  head.write('\r\n');

  final SSHSocket ch;
  final opening = open();
  try {
    ch = await opening.timeout(timeout);
  } on TimeoutException {
    // A channel that opens later is closed at once, never left open.
    opening.then((c) => c.destroy(), onError: (_) {});
    throw HttpError('The web server does not answer.', sent: false);
  }
  final data = BytesBuilder(copy: false);
  final done = Completer<void>();
  StreamSubscription<Uint8List>? sub;
  try {
    ch.sink.add(utf8.encode(head.toString()));
    if (body != null && body.isNotEmpty) ch.sink.add(body);
    final seen = _Progress();
    sub = ch.stream.listen(
      (chunk) {
        data.add(chunk);
        if (data.length > limit) {
          if (!done.isCompleted) done.completeError(HttpError('The reply is too large.'));
        } else if (seen.complete(chunk, data) && !done.isCompleted) {
          done.complete(); // a server that keeps the connection open
        }
      },
      onError: (Object e) {
        if (!done.isCompleted) done.completeError(HttpError('The connection broke: $e'));
      },
      onDone: () {
        if (!done.isCompleted) done.complete();
      },
    );
    await done.future.timeout(timeout);
  } on TimeoutException {
    throw HttpError('The web server took too long to answer.');
  } finally {
    await sub?.cancel();
    ch.destroy();
  }
  return parseReply(data.takeBytes());
}

/// Whether the reply read so far is whole (by its length or last chunk),
/// looking only at what is new each time.
class _Progress {
  int? _bodyStart;
  int? _length;
  bool _chunked = false;
  final _tail = <int>[];

  bool complete(Uint8List chunk, BytesBuilder all) {
    _tail.addAll(chunk.length > 5 ? chunk.sublist(chunk.length - 5) : chunk);
    if (_tail.length > 5) _tail.removeRange(0, _tail.length - 5);
    if (_bodyStart == null) {
      final raw = all.toBytes(); // only until the head is in: it is short
      final end = _find(raw, const [13, 10, 13, 10]);
      if (end < 0) return false;
      _bodyStart = end + 4;
      final head = latin1.decode(raw.sublist(0, end)).toLowerCase();
      _chunked = head.contains('transfer-encoding: chunked');
      final len = RegExp(r'\r\ncontent-length:\s*(\d+)').firstMatch(head);
      _length = len == null ? null : int.parse(len.group(1)!);
    }
    if (_chunked) {
      final looks = _tail.length == 5 && _tail[0] == 48 && _tail[1] == 13 && _tail[2] == 10 && _tail[3] == 13 && _tail[4] == 10;
      if (!looks) return false;
      // Binary data can end a read with the same bytes: only a body that
      // parses whole is complete.
      try {
        _unchunk(Uint8List.sublistView(all.toBytes(), _bodyStart!));
        return true;
      } on HttpError {
        return false;
      }
    }
    return _length != null && all.length - _bodyStart! >= _length!;
  }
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
    if (n == null || n < 0 || n > body.length) throw HttpError('The answer was cut short.');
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
    if (size == null || size < 0) throw HttpError('Bad chunked answer.');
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
