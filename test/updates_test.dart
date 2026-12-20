import 'dart:io';

import 'package:bellotti_connect/updates.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('versions compare by number', () {
    expect(isNewer('7.2', '7.1'), isTrue);
    expect(isNewer('v7.1.1', '7.1'), isTrue);
    expect(isNewer('7.1', '7.1.0'), isFalse);
    expect(isNewer('7.10', '7.9'), isTrue);
    expect(isNewer('7.0', 'unknown'), isFalse);
    expect(isNewer('7.1', '7f3e1a2'), isFalse); // a commit, not a version
    expect(isNewer('7.1', '0abc123-dirty'), isFalse);
    expect(isNewer('7.2', 'v7.1-3-gabc123'), isTrue);
  });

  test('the app version is the one in pubspec.yaml', () {
    final v = RegExp(r'^version: (\S+)\+', multiLine: true).firstMatch(File('pubspec.yaml').readAsStringSync())!.group(1);
    expect(appVersion, v);
  });

  test('a release is asked once a day', () async {
    var asked = 0;
    var stored = <String, dynamic>{};
    final c = ReleaseCache(() => stored, (m) async => stored = m, fetch: (_) async {
      asked++;
      return parseRelease({
        'tag_name': 'v1.3.0',
        'html_url': 'https://x/r',
        'assets': [{'name': assetFor('android'), 'browser_download_url': 'https://x/a.apk'}],
      });
    });
    expect((await c.latest('u'))!.version, '1.3.0');
    final again = await c.latest('u');
    expect(asked, 1);
    expect(again!.assets[assetFor('android')], 'https://x/a.apk');
  });
}
