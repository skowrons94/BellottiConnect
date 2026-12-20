/// Alarm notifications: while switched on, each new alarm of a DAQ this
/// device is connected to (read every minute) becomes a notification, once.
/// So does a board error, and a watched DAQ that disconnects: silence must
/// not be taken for a quiet night. Pure Dart.
library;

import 'webdaq.dart';

typedef Notify = void Function(String title, String body);

class AlarmWatch {
  AlarmWatch(this.notify);
  final Notify notify;

  bool on = false;

  /// What was already said, by host: alarm titles and "board error".
  final _said = <String, Set<String>>{};

  /// The DAQs read while on (a disconnect of one is said).
  final _watched = <String>{};

  void reset() {
    _said.clear();
    _watched.clear();
  }

  /// A fresh reading of [host] (called [name]).
  void update(String host, String name, Status s) {
    if (!on) return;
    _watched.add(host);
    final now = <String>{
      for (final a in s.alarms)
        if (!a.acknowledged) a.title,
      if (s.boardsFailed > 0) 'board error',
    };
    final before = _said[host] ?? <String>{};
    for (final a in s.alarms) {
      if (!a.acknowledged && !before.contains(a.title)) notify('$name: ${a.title}', a.lines.join('\n'));
    }
    if (s.boardsFailed > 0 && !before.contains('board error')) {
      notify('$name: board error', '${s.boardsFailed} board${s.boardsFailed > 1 ? 's' : ''} not taking data');
    }
    // One that ends and comes back is said again.
    _said[host] = now;
  }

  /// [host] is no longer connected: said once, if it was watched.
  void lost(String host, String name) {
    if (!on || !_watched.remove(host)) return;
    _said.remove(host);
    notify('$name: not watched', 'Disconnected. Connect again to get its alarms.');
  }

  bool watching(String host) => _watched.contains(host);
}
