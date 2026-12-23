/// Hosts and their port forwards, as saved on the device (no secrets here:
/// passwords and keys live in the system keychain, see store.dart).
library;

class Forward {
  Forward({
    required this.label,
    this.remoteHost = 'localhost',
    required this.remotePort,
    this.localPort = 0,
    this.url = '',
  });

  /// Shown on the button, e.g. "WebDAQ".
  String label;

  bool get isWebDaq => const {'webdaq', 'lunadaq'}.contains(label.toLowerCase());

  /// Where the remote end connects to, as seen from the host.
  String remoteHost;
  int remotePort;

  /// The port on this device; 0 picks a free one.
  int localPort;

  /// Opened in the browser once the tunnel is up. {port} is the local port.
  /// Empty: nothing is opened.
  String url;

  String urlFor(int port) => url.replaceAll('{port}', '$port');

  Map<String, dynamic> toJson() => {
    'label': label,
    'remoteHost': remoteHost,
    'remotePort': remotePort,
    'localPort': localPort,
    'url': url,
  };

  factory Forward.fromJson(Map<String, dynamic> j) => Forward(
    label: j['label'] as String? ?? '',
    remoteHost: j['remoteHost'] as String? ?? 'localhost',
    remotePort: (j['remotePort'] as num?)?.toInt() ?? 0,
    localPort: (j['localPort'] as num?)?.toInt() ?? 0,
    url: j['url'] as String? ?? '',
  );
}

/// A folder with its own button on the host's card (e.g. a network drive).
class Folder {
  Folder({required this.label, required this.path});
  String label;
  String path;

  Map<String, dynamic> toJson() => {'label': label, 'path': path};
  factory Folder.fromJson(Map<String, dynamic> j) =>
      Folder(label: j['label'] as String? ?? '', path: j['path'] as String? ?? '');
}

class Host {
  Host({
    required this.id,
    required this.name,
    required this.hostname,
    this.port = 22,
    this.username = '',
    this.jump,
    this.group = '',
    this.notes = '',
    this.startPath = '',
    List<Forward>? forwards,
    List<Folder>? folders,
    this.shell = true,
    this.builtIn = false,
    this.ownUser = false,
  }) : forwards = forwards ?? [],
       folders = folders ?? [];

  /// Unique, also the name its host key is recorded under (like HostKeyAlias).
  final String id;
  String name;
  String hostname;
  int port;
  String username;

  /// The id of the host this one is reached through, or null.
  String? jump;

  /// Heading the host is listed under.
  String group;
  String notes;

  /// Folder the file browser opens in; empty: the home folder.
  String startPath;
  List<Forward> forwards;

  /// Folders with their own button, opened in the file browser.
  List<Folder> folders;

  /// False for a computer without SSH (a Windows PC): only its buttons, as
  /// tunnels from the computer it is reached through.
  bool shell;

  /// Shipped with the app (defaults.dart): each start resets it to the
  /// installed version's definition, keeping the user name typed here.
  bool builtIn;

  /// A built-in computer's user name changed here: kept over the shipped one.
  bool ownUser;

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'hostname': hostname,
    'port': port,
    'username': username,
    if (jump != null) 'jump': jump,
    'group': group,
    'notes': notes,
    'startPath': startPath,
    'forwards': forwards.map((f) => f.toJson()).toList(),
    if (folders.isNotEmpty) 'folders': folders.map((f) => f.toJson()).toList(),
    if (!shell) 'shell': false,
    if (builtIn) 'builtIn': true,
    if (ownUser) 'ownUser': true,
  };

  factory Host.fromJson(Map<String, dynamic> j) => Host(
    id: j['id'] as String,
    name: j['name'] as String? ?? j['id'] as String,
    hostname: j['hostname'] as String? ?? '',
    port: (j['port'] as num?)?.toInt() ?? 22,
    username: j['username'] as String? ?? '',
    jump: (j['jump'] as String?)?.isEmpty ?? true ? null : j['jump'] as String,
    group: j['group'] as String? ?? '',
    notes: j['notes'] as String? ?? '',
    startPath: j['startPath'] as String? ?? '',
    forwards: [
      for (final f in (j['forwards'] as List? ?? const [])) Forward.fromJson(Map<String, dynamic>.from(f as Map)),
    ],
    folders: [
      for (final f in (j['folders'] as List? ?? const [])) Folder.fromJson(Map<String, dynamic>.from(f as Map)),
    ],
    shell: j['shell'] != false,
    builtIn: j['builtIn'] == true,
    ownUser: j['ownUser'] == true,
  );

  Host copy() => Host.fromJson(toJson());
}

/// A host id: lower case letters, digits, dots and dashes.
String slug(String text) {
  final s = text.toLowerCase().replaceAll(RegExp(r'[^a-z0-9.-]+'), '-');
  final t = s.replaceAll(RegExp(r'^-+|-+$'), '');
  return t.isEmpty ? 'host' : t;
}

/// The hosts between this device and [target], first hop first, target last.
/// Throws on an unknown jump host or a loop.
List<Host> route(Host target, Map<String, Host> hosts) {
  final chain = <Host>[];
  Host? h = target;
  while (h != null) {
    if (chain.any((c) => c.id == h!.id)) {
      throw StateError('${target.name}: its jump hosts form a loop.');
    }
    chain.insert(0, h);
    final next = h.jump;
    if (next == null) break;
    h = hosts[next];
    if (h == null) throw StateError('${chain.first.name}: jump host "$next" is not in the list.');
  }
  return chain;
}
