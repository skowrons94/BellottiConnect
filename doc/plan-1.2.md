# BellottiConnect 1.2: plan

Rules kept from 1.1: the source is only read; nothing on a destination is
replaced or deleted; a DAQ is never a destination; nothing heavy runs on a
DAQ while it takes data.

## 1. Experiments (auto-detected)

- On the first connection to a DAQ (a host with a WebDAQ button), and on
  "Scan again", the app looks for experiments over SFTP, read only, under the
  host's scan folders (default: its start folder and the folder above it;
  400kV NUCLEAR `~/NUCLEAR`, Windows `D:/WebDAQ/experiments`).
- An experiment is a folder with `app.db`, `conf/settings.json`,
  `conf/experiment.json` or `data/runN` (the rule WebDAQ's own discover uses),
  at most two levels down, at most 500 folders, 20 s.
- Each has: name, title (`conf/experiment.json`), runs (folders), the run
  database's runs (app.db read from a copy taken to the device), ROOT folder.
- Kept on the device per host; the user can hide one or add a folder by hand.

## 2. Where each experiment is on luna03 / luna04

- The drives (lunaserver /mnt/nfs/luna03, /mnt/nfs/luna04; luna-login
  /disks/luna/luna03, /disks/luna) are scanned the same way for folders with
  an `app.db`; a copy is matched to an experiment by name, then by the runs
  in its database. The user confirms or picks the folder ("Choose…").
- An experiment with no copy yet gets a proposed folder (drive/<name>).

## 3. Experiment sync screen

- One card per experiment: DAQ, copies on luna03/luna04, what is missing.
- What to copy: Raw, ROOT, or both (+ the database). The sync engine gets a
  filter per source: raw = everything but `*.root`; ROOT = only `*.root`.
- Copy runs the existing engine (hold-back rules unchanged).

## 4. Checks

- Runs: in the database but no folder on the DAQ; on the DAQ but not (or only
  partly) on the copy; on the copy but not in the database.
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
