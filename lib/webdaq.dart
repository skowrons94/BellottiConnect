/// Reads a WebDAQ (run, rates, beam current, alarms, slow control, logbook)
/// through the SSH connection, with the person's own API token, and writes
/// logbook entries. Nothing else on the DAQ is changed from here. Pure Dart.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'http_over_ssh.dart';

class WebDaqError implements Exception {
  WebDaqError(this.message, {this.status = 0, this.code = '', this.sent = true});
  final String message;
  final int status;
  final String code;
  final bool sent;

  /// A write may have been done though no answer came: the request went
  /// out and the answer was lost (a refusal or an unsent request: not).
  bool get maybeDone => status == 0 && sent;

  /// The token is missing, wrong, revoked or expired: ask for a new one.
  bool get badToken => status == 401 || (status == 422 && code.isEmpty);

  /// The token may only read.
  bool get readOnly => status == 403 && code == 'read_only';
  @override
  String toString() => message;
}

class WebDaq {
  WebDaq(this.open, this.token);
  final ChannelOpener open;
  final String token;

  Future<dynamic> get(String path) => _call('GET', path);

  Future<dynamic> _call(String method, String path, {List<int>? body, String? type, Duration? timeout}) async {
    final HttpReply r;
    try {
      r = await httpRequest(
        open,
        method,
        path,
        body: body,
        headers: {'Authorization': 'Bearer $token', 'Content-Type': ?type},
        timeout: timeout ?? const Duration(seconds: 20),
      );
    } on HttpError catch (e) {
      throw WebDaqError('WebDAQ: ${e.message}', sent: e.sent);
    }
    if (r.status == 200 || r.status == 201) {
      try {
        return r.json;
      } catch (_) {
        throw WebDaqError('WebDAQ sent something that is not JSON.', status: r.status);
      }
    }
    String? message;
    String code = '';
    try {
      final j = r.json;
      if (j is Map) {
        message = '${j['message'] ?? j['msg'] ?? ''}';
        code = '${j['code'] ?? ''}';
      }
    } catch (_) {}
    if (message == null || message.isEmpty) {
      // Not a WebDAQ answer: an older version without this page.
      message = r.status == 404 ? 'This WebDAQ does not have $path (an older version).' : 'WebDAQ answered ${r.status}.';
    }
    throw WebDaqError(message, status: r.status, code: code);
  }

  Future<Uint8List> raw(String path) async {
    final HttpReply r;
    try {
      r = await httpGet(
        open,
        path,
        headers: {'Authorization': 'Bearer $token'},
        timeout: const Duration(minutes: 3),
        limit: 64 * 1024 * 1024, // WebDAQ's attachments are smaller
      );
    } on HttpError catch (e) {
      throw WebDaqError('WebDAQ: ${e.message}');
    }
    if (r.status != 200) throw WebDaqError('WebDAQ answered ${r.status}.', status: r.status);
    return r.body;
  }

  /// The version it runs (a page any visitor may read).
  Future<String> version() async {
    final c = await get('/api/server-control');
    return c is Map ? '${c['version'] ?? ''}' : '';
  }

  /// Where this WebDAQ keeps its runs (raw data, one folder per run) and its
  /// ROOT files ("" when they are in the run folders).
  Future<({String data, String root})> folders() async {
    final c = await get('/api/server-control');
    final dir = sftpPath(c is Map ? '${c['currentDirectory'] ?? ''}' : '');
    if (!dir.startsWith('/')) throw WebDaqError('This WebDAQ does not say where its data are.');
    var root = '';
    try {
      final r = await get('/data/conversion/settings');
      if (r is Map) root = sftpPath('${r['root_dir'] ?? ''}'.trim());
    } on WebDaqError catch (e) {
      if (e.badToken) rethrow; // an older WebDAQ: the ROOT files are in the run folders
    }
    final base = dir.endsWith('/') ? dir.substring(0, dir.length - 1) : dir;
    return (data: '$base/data', root: root);
  }

  /// The entry types: (value, label), the first being the default.
  Future<List<(String, String)>> types() async {
    final j = await get('/logbook/types') as Map;
    return [
      for (final t in (j['types'] as List? ?? const [])) ('${(t as Map)['value']}', '${t['label'] ?? t['value']}'),
    ];
  }

  /// Writes an entry; returns its id.
  Future<String> write({required String type, required String subject, required String text, int? run, List<String> tags = const []}) async {
    final body = utf8.encode(jsonEncode({
      'type': type,
      'subject': subject,
      'text': text,
      'run_number': ?run,
      if (tags.isNotEmpty) 'tags': tags,
    }));
    final j = await _call('POST', '/logbook/entries', body: body, type: 'application/json') as Map;
    return '${j['id']}';
  }

  /// Attaches one file to entry [id].
  Future<void> attach(String id, String name, List<int> bytes) async {
    final boundary = 'bc${Random.secure().nextInt(1 << 32).toRadixString(16)}${DateTime.now().microsecondsSinceEpoch}';
    final safe = name.replaceAll(RegExp(r'["\\\r\n]'), '_');
    final body = BytesBuilder(copy: false)
      ..add(utf8.encode('--$boundary\r\nContent-Disposition: form-data; name="file"; filename="$safe"; '
          "filename*=UTF-8''${Uri.encodeComponent(name)}\r\n"
          'Content-Type: application/octet-stream\r\n\r\n'))
      ..add(bytes)
      ..add(utf8.encode('\r\n--$boundary--\r\n'));
    await _call(
      'POST',
      '/logbook/entries/${Uri.encodeComponent(id)}/attachments',
      body: body.takeBytes(),
      type: 'multipart/form-data; boundary=$boundary',
      timeout: const Duration(minutes: 3),
    );
  }

  /// Everything the status page shows. The token is checked first (/me);
  /// any other part that fails is left out, with its reason in [Status.gaps].
  Future<Status> status() async {
    final me = await get('/me') as Map;
    final s = Status(DateTime.now(), Map<String, dynamic>.from(me));
    Future<void> part(String name, Future<void> Function() read) async {
      try {
        await read();
      } on WebDaqError catch (e) {
        if (e.badToken) rethrow;
        s.gaps[name] = e.message;
      } catch (e) {
        s.gaps[name] = '$e';
      }
    }

    await Future.wait([
      part('run', () async {
        final r = await Future.wait([
          get('/experiment/get_run_status'),
          get('/experiment/get_run_number'),
          get('/experiment/get_start_time'),
        ]);
        s.running = r[0] == true;
        s.run = (r[1] as num?)?.toInt();
        s.started = r[2] is String ? DateTime.tryParse(r[2] as String) : null;
        if (s.running) {
          final boards = await get('/experiment/stats');
          if (boards is List) s.boards = [for (final b in boards) BoardRates.fromJson(Map<String, dynamic>.from(b as Map))];
        }
      }),
      part('boards', () async {
        final b = await get('/experiment/get_board_status');
        if (b is Map) {
          s.boardCount = b.length;
          s.boardsFailed = b.values.where((v) => v is Map && (v['failed'] == true || ((v['failures'] as num?) ?? 0) > 0)).length;
        }
      }),
      part('current', () async {
        final c = Map<String, dynamic>.from(await get('/current/status') as Map);
        s.currentModule = '${c['module_type'] ?? ''}';
        s.currentConnected = c['connected'] == true;
        final one = c['latest_measurement'];
        final many = c['latest_measurements'];
        s.current = one is num ? one.toDouble() : (many is Map && many.isNotEmpty ? (many.values.first as num?)?.toDouble() : null);
        s.currentError = '${c['module_error'] ?? c['last_error'] ?? ''}';
        // Not /current/accumulated: WebDAQ resets the current module from
        // that request when its thread has stopped, a run going or not.
      }),
      part('alarms', () async {
        final a = Map<String, dynamic>.from(await get('/notifications/alarms/summary') as Map);
        s.alarms = [
          for (final x in (a['active'] as List? ?? const []))
            Alarm(
              '${(x as Map)['severity'] ?? 'info'}',
              '${x['title'] ?? x['rule_name'] ?? ''}',
              [for (final l in (x['lines'] as List? ?? const [])) '$l'],
              x['state'] == 'acknowledged',
            ),
        ];
        s.muted = a['mute'] != null;
      }),
      part('checks', () async {
        final d = Map<String, dynamic>.from(await get('/diagnostics/summary') as Map);
        s.checks = '${d['overall'] ?? ''}';
        s.problems = [
          for (final p in (d['problems'] as List? ?? const []))
            '${(p as Map)['title'] ?? ''}', // its title; the details are in WebDAQ
        ];
      }),
      part('slow control', () async {
        final d = await get('/slow_control/devices');
        if (d is List) {
          s.devices = [
            for (final x in d)
              if ((x as Map)['enabled'] != false) Device.fromJson(Map<String, dynamic>.from(x)),
          ];
        }
      }),
      part('logbook', () async {
        final o = await get('/logbook/open') as Map;
        s.openEntries = [for (final e in (o['entries'] as List? ?? const [])) Entry.fromJson(Map<String, dynamic>.from(e as Map))];
      }),
    ]);
    return s;
  }

  /// One page of the logbook, newest first; [before] is the last page's next.
  Future<LogPage> timeline({String? before, String query = '', int limit = 40}) async {
    final q = <String, String>{'limit': '$limit', 'before': ?before, if (query.trim().isNotEmpty) 'q': query.trim()};
    final j = Map<String, dynamic>.from(await get('/logbook/timeline?${Uri(queryParameters: q).query}') as Map);
    final items = <LogItem>[];
    for (final raw in (j['items'] as List? ?? const [])) {
      final m = Map<String, dynamic>.from(raw as Map);
      final at = DateTime.tryParse('${m['at']}')?.toLocal();
      if (m['kind'] == 'entry' && m['entry'] is Map) {
        items.add(LogItem(at, entry: Entry.fromJson(Map<String, dynamic>.from(m['entry'] as Map))));
      } else if (m['run'] is Map) {
        items.add(LogItem(at, run: RunMark.fromJson('${m['kind']}', Map<String, dynamic>.from(m['run'] as Map))));
      }
    }
    return LogPage(items, j['next'] as String?);
  }

  Future<Entry> entry(String id) async =>
      Entry.fromJson(Map<String, dynamic>.from(await get('/logbook/entries/${Uri.encodeComponent(id)}') as Map));

  Future<Uint8List> attachment(String id, String name) =>
      raw('/logbook/entries/${Uri.encodeComponent(id)}/attachments/${Uri.encodeComponent(name)}');
}

class Status {
  Status(this.at, this.me);
  final DateTime at;
  final Map<String, dynamic> me;
  final gaps = <String, String>{};

  String get experiment => '${(me['experiment'] as Map?)?['title'] ?? ''}';

  bool running = false;

  /// While idle, the number the next run gets.
  int? run;
  DateTime? started;
  List<BoardRates> boards = [];
  int? boardCount;
  int boardsFailed = 0;
  String currentModule = '';
  bool currentConnected = false;
  double? current; // µA
  String currentError = '';
  List<Alarm> alarms = [];
  bool muted = false;
  String checks = ''; // ok, warn, bad
  List<String> problems = [];
  List<Device> devices = [];
  List<Entry> openEntries = [];

  double get totalRate => boards.fold(0.0, (a, b) => a + b.rate);
}

class BoardRates {
  BoardRates(this.name, this.rate, this.lost, this.failed);
  factory BoardRates.fromJson(Map<String, dynamic> j) {
    var rate = 0.0, lost = 0.0;
    for (final c in (j['channels'] as List? ?? const [])) {
      rate += ((c as Map)['event_rate'] as num?)?.toDouble() ?? 0;
      lost += (c['lost_rate'] as num?)?.toDouble() ?? 0;
    }
    final name = '${j['name'] ?? ''} ${j['board_id'] ?? ''}'.trim();
    return BoardRates(name, rate, lost, j['failed'] == true || ((j['board_failures'] as num?) ?? 0) > 0);
  }
  final String name;
  final double rate, lost;
  final bool failed;
}

class Alarm {
  Alarm(this.severity, this.title, this.lines, this.acknowledged);
  final String severity, title;
  final List<String> lines;
  final bool acknowledged;
}

class Device {
  Device(this.label, this.state, this.error, this.readings);
  factory Device.fromJson(Map<String, dynamic> j) => Device(
    '${j['label'] ?? j['id'] ?? ''}',
    '${j['state'] ?? ''}',
    '${j['error'] ?? ''}',
    [
      for (final r in (j['readings'] as List? ?? const []))
        if ((r as Map)['status'] != 'no_sensor') ('${r['label'] ?? r['id']}', readingText(r), '${r['status'] ?? ''}'),
    ],
  );
  final String label, state, error;

  /// (label, text, status)
  final List<(String, String, String)> readings;
}

class Attachment {
  Attachment(this.name, this.size, this.image);
  final String name;
  final int size;
  final bool image;
}

class Entry {
  Entry({
    required this.id,
    required this.created,
    required this.author,
    required this.type,
    required this.color,
    required this.subject,
    required this.text,
    this.run,
    this.tags = const [],
    this.resolved = false,
    this.trackable = false,
    this.attachments = const [],
    this.thread = const [],
  });
  factory Entry.fromJson(Map<String, dynamic> j) => Entry(
    id: '${j['id']}',
    created: DateTime.tryParse('${j['created']}')?.toLocal(),
    author: '${j['author'] ?? ''}',
    type: '${j['type_label'] ?? j['type'] ?? ''}',
    color: '${j['color'] ?? ''}',
    subject: '${j['subject'] ?? ''}',
    text: '${j['text'] ?? ''}',
    run: (j['run_number'] as num?)?.toInt(),
    tags: [for (final t in (j['tags'] as List? ?? const [])) '$t'],
    resolved: j['resolved'] != null,
    trackable: j['trackable'] == true,
    attachments: [
      for (final a in (j['attachments'] as List? ?? const []))
        Attachment('${(a as Map)['name']}', (a['size'] as num?)?.toInt() ?? 0, a['image'] == true),
    ],
    thread: [
      for (final t in (j['thread'] as List? ?? const []))
        if ((t as Map)['id'] != j['id']) Entry.fromJson(Map<String, dynamic>.from(t)),
    ],
  );
  final String id, author, type, color, subject, text;
  final DateTime? created;
  final int? run;
  final List<String> tags;
  final bool resolved, trackable;
  final List<Attachment> attachments;

  /// The other entries of its thread (on a full entry only).
  final List<Entry> thread;
}

class RunMark {
  RunMark(this.start, this.number, this.name, this.by, this.duration, this.flag);
  factory RunMark.fromJson(String kind, Map<String, dynamic> j) => RunMark(
    kind == 'run_start',
    (j['run_number'] as num?)?.toInt(),
    '${j['name'] ?? ''}',
    '${(kind == 'run_start' ? j['username'] : j['stopped_by']) ?? ''}',
    (j['duration_s'] as num?)?.toDouble(),
    '${j['flag'] ?? ''}',
  );
  final bool start;
  final int? number;
  final String name, by, flag;
  final double? duration;
}

class LogItem {
  LogItem(this.at, {this.entry, this.run});
  final DateTime? at;
  final Entry? entry;
  final RunMark? run;
}

class LogPage {
  LogPage(this.items, this.next);
  final List<LogItem> items;
  final String? next;
}

/// A reading as shown: its words when it has them ("above the range"),
/// otherwise its value and unit ("2.1e-6 mbar", "295 K").
String readingText(Map r) {
  final text = r['text'];
  if (text is String && text.isNotEmpty) return text;
  final v = r['value'];
  final unit = '${r['unit'] ?? ''}';
  final shown = v is num ? number(v) : '${v ?? '–'}';
  return unit.isEmpty ? shown : '$shown $unit';
}

/// Plain for ordinary sizes, scientific for very small or large ones.
String number(num v) {
  if (v == 0) return '0';
  final a = v.abs();
  if (a < 1e-2 || a >= 1e5) return v.toStringAsExponential(2).replaceFirst('e+', 'e');
  if (v is int || v == v.roundToDouble() && a >= 100) return v.round().toString();
  return v.toStringAsPrecision(4).replaceFirst(RegExp(r'\.?0+$'), '');
}

/// The run line, e.g. "Run 1016 · 1 h 15 min" or "Idle · next run 1016".
String runLine(Status s) => s.gaps.containsKey('run')
    ? 'Run state not read'
    : s.running
    ? 'Run ${s.run ?? '?'}${s.started != null ? ' · ${span(DateTime.now().difference(s.started!))}' : ''}'
    : 'Idle${s.run != null ? ' · next run ${s.run}' : ''}';

/// One line for a widget or a menu: the run, rate, current and alarms.
String shortLine(Status s) {
  final alarms = s.alarms.where((a) => !a.acknowledged).length;
  return [
    runLine(s),
    if (s.running && s.boards.isNotEmpty) rate(s.totalRate),
    if (s.currentConnected && s.current != null) '${s.current!.toStringAsFixed(2)} µA',
    if (s.boardsFailed > 0) 'board error',
    if (alarms > 0) '$alarms alarm${alarms > 1 ? 's' : ''}',
  ].join(' · ');
}

/// "2 h 05 min", "35 s".
String span(Duration d) {
  if (d.isNegative) d = Duration.zero;
  if (d.inDays > 0) return '${d.inDays} d ${d.inHours % 24} h';
  if (d.inHours > 0) return '${d.inHours} h ${(d.inMinutes % 60).toString().padLeft(2, '0')} min';
  if (d.inMinutes > 0) return '${d.inMinutes} min';
  return '${d.inSeconds} s';
}

/// "1.23 k/s".
String rate(double r) {
  if (r >= 1e6) return '${(r / 1e6).toStringAsFixed(2)} M/s';
  if (r >= 1e3) return '${(r / 1e3).toStringAsFixed(2)} k/s';
  return '${r.toStringAsFixed(r < 10 ? 1 : 0)} /s';
}

/// A Windows path (D:\WebDAQ\x) as SFTP names it (/D:/WebDAQ/x); others as they are.
String sftpPath(String path) {
  final m = RegExp(r'^([A-Za-z]):[\\/](.*)$').firstMatch(path);
  if (m == null) return path;
  return '/${m.group(1)}:/${m.group(2)!.replaceAll('\\', '/')}';
}
