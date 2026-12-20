import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../app.dart';
import '../model.dart';
import '../store.dart';
import '../vpn.dart';

const _secret = 'vpn-lngs'; // its password sits with the others ("Forget passwords")

Future<Vpn> lngsVpn() async => Vpn(
  profile: await rootBundle.loadString('assets/vpn/lngs.ovpn'),
  dir: (await getApplicationSupportDirectory()).path,
  env: Platform.environment,
);

/// The LNGS account for the VPN (Linux: NetworkManager asks nothing itself).
Future<({String user, String password})?> _login(BuildContext context, {bool retry = false}) async {
  final store = App.i.store;
  final user = TextEditingController(text: '${store.prefs['vpnUser'] ?? ''}');
  final saved = retry ? null : await store.secrets.password(_secret);
  if (saved != null && user.text.isNotEmpty) return (user: user.text, password: saved);
  final pw = TextEditingController();
  var remember = true;
  if (!context.mounted) return null;
  final ok = await showDialog<bool>(
    context: context,
    builder: (c) => StatefulBuilder(
      builder: (c, set) => AlertDialog(
        title: const Text('LNGS VPN'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(controller: user, autocorrect: false, decoration: const InputDecoration(labelText: 'LNGS user name')),
            TextField(controller: pw, obscureText: true, autofocus: true, decoration: const InputDecoration(labelText: 'Password')),
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              value: remember,
              onChanged: (v) => set(() => remember = v ?? false),
              title: const Text('Remember on this device'),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Connect')),
        ],
      ),
    ),
  );
  if (ok != true || user.text.trim().isEmpty || pw.text.isEmpty) return null;
  await store.setPref('vpnUser', user.text.trim());
  if (remember) await store.secrets.setPassword(_secret, pw.text);
  return (user: user.text.trim(), password: pw.text);
}

/// Starts the LNGS VPN; true when it was started here (not on a phone).
/// [share]: on a phone, hand the profile to OpenVPN again (the menu's).
Future<bool> startLngsVpn(BuildContext context, {bool share = false}) async {
  final vpn = await lngsVpn();
  if (isMobile) {
    // The profile goes to an OpenVPN app once; the person connects there.
    final store = App.i.store;
    if (!share && store.prefs['vpnShared'] == true) {
      toast('Connect "LNGS" in the OpenVPN app, then try again.');
      return false;
    }
    final file = await vpn.profileFile();
    final r = await SharePlus.instance.share(ShareParams(files: [XFile(file)], text: 'Open with OpenVPN and log in with your LNGS account.'));
    if (r.status == ShareResultStatus.success) {
      await store.setPref('vpnShared', true);
    } else if (r.status == ShareResultStatus.unavailable) {
      toast('It needs an OpenVPN app (OpenVPN Connect).');
    }
    return false;
  }
  ({String user, String password})? login;
  if (Platform.isLinux) {
    if (!context.mounted) return false;
    login = await _login(context);
    if (login == null) return false;
  }
  App.i.busy.value = 'Starting the LNGS VPN…';
  try {
    var r = await vpn.connect(user: login?.user, password: login?.password);
    if (!r.ok && Platform.isLinux && r.message.toLowerCase().contains('secret') && context.mounted) {
      await App.i.store.secrets.setPassword(_secret, null); // refused: ask again
      if (!context.mounted) return false;
      login = await _login(context, retry: true);
      if (login == null) return false;
      r = await vpn.connect(user: login.user, password: login.password);
    }
    if (r.message == 'install') {
      toast('Install OpenVPN first (${Platform.isMacOS ? 'Tunnelblick' : 'OpenVPN GUI'}).');
      await launchUrl(Uri.parse(installUrl(Platform.operatingSystem)), mode: LaunchMode.externalApplication);
      return false;
    }
    if (r.message.isNotEmpty) toast(r.message, error: !r.ok);
    return r.ok;
  } finally {
    App.i.busy.value = null;
  }
}

Future<void> stopLngsVpn() async {
  final r = await (await lngsVpn()).disconnect();
  if (r.message.isNotEmpty && r.message != 'phone') toast(r.message, error: !r.ok);
}

/// Before connecting to [first] (the first computer on the way): when it
/// is at LNGS and does not answer, offers to start the VPN and waits for it.
/// False: the person cancelled.
Future<bool> ensureLngsVpn(BuildContext context, Host first) async {
  if (!needsLngsVpn(first.hostname)) return true;
  App.i.busy.value = 'Connecting to ${first.name}…';
  final up = await reachable(first.hostname, port: first.port);
  App.i.busy.value = null;
  if (up) return true;
  if (!context.mounted) return false;
  final go = await showDialog<String>(
    context: context,
    builder: (c) => AlertDialog(
      title: const Text('LNGS not reachable'),
      content: Text('${first.name} needs the LNGS VPN.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c, 'try'), child: const Text('Try anyway')),
        FilledButton(onPressed: () => Navigator.pop(c, 'vpn'), child: const Text('Start the VPN')),
      ],
    ),
  );
  if (go == null) return false;
  if (go == 'try' || !context.mounted) return true;
  if (!await startLngsVpn(context)) return false;
  App.i.busy.value = 'Waiting for the LNGS network…';
  try {
    for (var i = 0; i < 20; i++) {
      if (await reachable(first.hostname, port: first.port)) return true;
      await Future<void>.delayed(const Duration(seconds: 2));
    }
  } finally {
    App.i.busy.value = null;
  }
  toast('LNGS still not reachable.', error: true);
  return false;
}
