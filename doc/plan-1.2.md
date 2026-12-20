# BellottiConnect 1.2: plan

Rules kept from 1.1: the source is only read; nothing on a destination is
replaced or deleted; a DAQ is never a destination; nothing heavy runs on a
DAQ while it takes data.

## 1. Places (replaces the experiment scan, owner 2026-12-20: keep it simple)

- The file browser opens where the person was last on that computer.
- A star saves the folder as a button on the computer's card.
- A sync is made from what is chosen in the file browser (Raw / ROOT / All
  per folder in the sync).

## 4. Checks

- Runs: the sync's list shows what is missing, partly there, or different.
- Checksums: after each copy and on "Verify": sha256 on both sides over SSH
  (Linux `nice -n 19 ionice -c3 sha256sum`, Windows `certutil -hashfile`),
  only the sums travel. Skips the run being taken and anything changed in the
  last 10 min. A mismatch is shown, the file kept. Results kept on the device.

## 5. LNGS VPN

- The LNGS profile (CA + server addresses, `auth-user-pass`, no client key)
  ships with the app; each user's LNGS user name and password go in the
  keychain.
- Hosts get `vpn: 'lngs'`; connecting to one starts the VPN first when it is
  off. A VPN toggle on the home screen.
- Android: the app's own VPN (openvpn_flutter). Linux: NetworkManager
  (`nmcli`, profile imported once). Windows: OpenVPN GUI (`--command
  connect`). macOS: Tunnelblick. iOS: hand the profile to OpenVPN Connect.

## 6. Updates

- WebDAQ already updates itself (Settings → updates: check, install, go back;
  refused during a run, closed to API tokens). The app shows "update
  available" on a DAQ's status and opens that page; it does not install.
- The app: checks the latest release on start (once a day) and offers it:
  Android downloads and opens the APK; Windows/Linux download the installer
  or archive and open it; macOS opens the download; iOS links. Needs a place
  colleagues can download from (the repository is private): to be decided.

## 7. Release

- Version 1.2.0, tests for each part, screenshots of each new screen,
  push and tag after the owner's go.
