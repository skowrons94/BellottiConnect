import 'dart:convert';
import 'dart:io';

import 'package:bellotti_connect/store.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('the last folder and the saved ones are kept per computer', () async {
    final dir = Directory.systemTemp.createTempSync('bcplaces');
    final s = AppStore.at(dir, '');
    expect(s.lastPath('daq'), isNull);
    await s.setLastPath('daq', '/data/run12');
    await s.setLastPath('drive', '/mnt/nfs/luna04');
    await s.setPlaces('daq', ['/home/luna/NUCLEAR/LunaDAQ/data']);
    expect(s.lastPath('daq'), '/data/run12');
    expect(s.places('daq'), ['/home/luna/NUCLEAR/LunaDAQ/data']);
    expect(s.places('drive'), isEmpty);
    final back = jsonDecode(File('${dir.path}/prefs.json').readAsStringSync()) as Map;
    expect(back['lastPath'], {'daq': '/data/run12', 'drive': '/mnt/nfs/luna04'});
    dir.deleteSync(recursive: true);
  });
}
