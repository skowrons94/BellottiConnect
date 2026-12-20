/// Newer versions: of this app, and of WebDAQ (each DAQ updates itself from
/// its own Settings page; the app only says one is out). Read from the
/// releases' public list at most once a day. Pure Dart.
library;

import 'dart:convert';
import 'dart:io';

/// Where this app's releases are published (a public place: colleagues
/// download without an account).
const appReleases = 'https://api.github.com/repos/skowrons94/BellottiConnect/releases/latest';
const webdaqReleases = 'https://api.github.com/repos/skowrons94/WebDAQ/releases/latest';

/// This app's version (pubspec.yaml), kept equal by a test.
const appVersion = '1.2.0';

class Release {
  Release(this.version, this.page, this.assets);
  final String version;

  /// The release page, and its files by name.
  final String page;
  final Map<String, String> assets;
}

/// "v7.1" → [7, 1]; null when not a version.
List<int>? versionParts(String v) {
  // At least "7.1", and not the start of a commit hash ("7f3e1a2").
  final m = RegExp(r'^v?(\d+(?:\.\d+)+)(?![0-9A-Za-z])').firstMatch(v.trim());
  return m == null ? null : [for (final x in m.group(1)!.split('.')) int.parse(x)];
}

/// Whether [a] is newer than [b] (7.1.1 > 7.1 > 7.0.9).
bool isNewer(String a, String b) {
  final x = versionParts(a), y = versionParts(b);
  if (x == null || y == null) return false;
  for (var i = 0; i < x.length || i < y.length; i++) {
    final p = i < x.length ? x[i] : 0, q = i < y.length ? y[i] : 0;
    if (p != q) return p > q;
  }
  return false;
}

/// The file of a release for this system.
String assetFor(String os) => switch (os) {
  'android' => 'BellottiConnect-android.apk',
  'linux' => 'BellottiConnect-linux-x64.tar.gz',
  'windows' => 'BellottiConnect-windows-x64.zip',
  'macos' => 'BellottiConnect-macos.zip',
  _ => '',
};

Release? parseRelease(Object? j) {
  if (j is! Map || j['tag_name'] is! String) return null;
  return Release(
    '${j['tag_name']}'.replaceFirst(RegExp('^v'), ''),
    '${j['html_url'] ?? ''}',
    {
      for (final a in (j['assets'] as List? ?? const []))
        if (a is Map && a['name'] is String) '${a['name']}': '${a['browser_download_url'] ?? ''}',
    },
  );
}

/// The latest release at [url], or null (no network, not public).
Future<Release?> fetchRelease(String url, {Duration timeout = const Duration(seconds: 10)}) async {
  final client = HttpClient()..userAgent = 'BellottiConnect';
  try {
    final req = await client.getUrl(Uri.parse(url)).timeout(timeout);
    req.headers.set('Accept', 'application/vnd.github+json');
    final res = await req.close().timeout(timeout);
    if (res.statusCode != 200) return null;
    return parseRelease(jsonDecode(await res.transform(utf8.decoder).join().timeout(timeout)));
  } catch (_) {
    return null;
  } finally {
    client.close(force: true);
  }
}

/// Remembers each answer for a day in [prefs] (under 'releases').
class ReleaseCache {
  ReleaseCache(this.load, this.save, {Future<Release?> Function(String url)? fetch}) : _fetch = fetch ?? fetchRelease;
  final Map<String, dynamic> Function() load;
  final Future<void> Function(Map<String, dynamic>) save;
  final Future<Release?> Function(String url) _fetch;

  Future<Release?> latest(String url, {bool force = false}) async {
    final all = Map<String, dynamic>.from(load());
    final c = all[url];
    if (!force && c is Map && c['version'] != null) {
      final at = DateTime.tryParse('${c['at']}');
      if (at != null && DateTime.now().difference(at).inHours < 24) {
        return Release('${c['version']}', '${c['page'] ?? ''}', Map<String, String>.from(c['assets'] as Map? ?? const {}));
      }
    }
    final r = await _fetch(url);
    // A failed look (offline, rate limit) is not remembered: tried again next time.
    if (r == null) return null;
    all[url] = {'at': DateTime.now().toIso8601String(), 'version': r.version, 'page': r.page, 'assets': r.assets};
    await save(all);
    return r;
  }
}
