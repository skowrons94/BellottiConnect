# Bellotti Connect

Connect to the computers of the Bellotti (IBF) network with a click: open a
terminal, browse and copy files, open WebDAQ, Grafana and other pages
through SSH tunnels, see every DAQ's state and logbook, and copy run folders
to the LUNA drives. No `ssh` commands, no config files. Runs on Windows,
macOS, Linux, Android and iOS.

## Install

Download the file for your system from the
[latest release](../../releases/latest):

| System  | File | Notes |
|---------|------|-------|
| Windows | `BellottiConnect-windows-x64.zip` | Unzip, run `bellotti_connect.exe`. |
| macOS   | `BellottiConnect-macos.zip` | Unzip, move to Applications. First start: right-click → Open (the app is not notarised). |
| Linux   | `BellottiConnect-linux-x64.tar.gz` | Unpack, run `BellottiConnect/bellotti_connect`. Needs GTK 3 and libsecret (present on most desktops). |
| Android | `BellottiConnect-android.apk` | Open it on the phone and allow installing from this source. |
| iOS     | `BellottiConnect-ios-unsigned.ipa` | Needs signing with an Apple Developer account before it installs. |

## Use

1. Connect to the INFN VPN (or be on the IBF network).
2. The Bellotti computers are already listed. Press **Files**, **Terminal**,
   or a page button such as **WebDAQ**.
3. The first time, the app asks for your user name and password for each
   computer on the way. Tick *Remember on this device* to save the password
   in the system keychain.

**Files** opens the computer's data folder. Tap a folder to enter it; the
download button copies a file or a whole folder. Downloading a folder again
only copies what is new (files already here with the same size are skipped),
so it also keeps a copy of the run data up to date. **Upload** copies files
to the folder shown. There is no delete or rename: the data on these
computers are not changed from here.

On phones, downloads go to the app's own folder (iOS: *Files → On My
iPhone → Bellotti Connect*); the share button sends them anywhere else.

**Page buttons** (WebDAQ, Grafana, …) open an SSH tunnel and the page in your
browser. A running tunnel shows its local port; tap again to reopen the page,
or stop it from the list at the top. On phones, tunnels stop when the app is
closed.

**Status** (on a computer with WebDAQ) shows the run, the rates, the beam
current and charge, alarms, slow control and the open problems, read again
every 10 s. **Logbook** lists the entries and runs, with search, pictures and
threads; **Write** adds an entry, with photos or files. The first time, paste
your WebDAQ API token (WebDAQ → Settings → My account → API tokens): a
read-only one shows everything, writing entries needs one that may write.
The token stays in the system keychain. **Overview** (top bar) shows every
WebDAQ at once; the state read last also appears at the top of the list, in
the tray menu and on the Android widget.

**Sync runs** (top bar) copies a DAQ's data to a drive, for example from
*12C+12C DAQ* to *LUNA login* (luna03, luna04). A sync copies:
- the runs folder (one folder per run),
- other folders, entry by entry (for example the ROOT files),
- single files (for example a database).

**From WebDAQ** fills in the runs and ROOT folders from the DAQ's own
WebDAQ settings. Each goes into its own folder at the destination (`data/`,
`root/`).

The list shows every run or file as new, copied, or with files missing.
Choose one, several or all new ones and press **Copy**. It works this way:
- Only what is missing is sent, so a sync can be repeated at any time.
- The DAQ's files are only read.
- At the destination nothing is deleted or replaced. A file that is there
  and differs is shown as such and left alone.
- A copy is renamed into place only once complete, and only if the source
  did not change meanwhile.
- The run being taken cannot be chosen. When the DAQ's state is not known,
  the newest run is not chosen by itself.

A DAQ is never a destination. A sync can also repeat every 10, 30 or 60
minutes while the app is open and both computers are connected.

The data pass through the device running the app, so for large runs use a
computer at the lab or on the INFN network. Where a copy keeps going:
- **Computer**: closing the window only hides it while connected, and the
  copy goes on (the tray icon brings it back). Quit asks first.
- **Android**: the app keeps running in the background while a copy runs,
  with a *Copying runs* notification.
- **iPhone**: iOS stops a copy soon after the app leaves the screen. Keep
  it open until the copy ends (the screen stays on meanwhile).

A copy cut short leaves nothing under a real name, and its temporary file
is removed the next time the drive is reached.

Uploads from **Files** never replace a file that is there, and a DAQ's
folders offer no upload or new folder.

**Remote desktop**: *Remote Desktop*, *NoMachine* and *VNC* buttons open a
tunnel and the desktop program (Windows App or mstsc for RDP, the NoMachine
client, a VNC viewer). If no program takes the link, the address
(`127.0.0.1:port`) is copied for it. The 12C+12C Windows PC has no SSH: its
card has only these buttons, through *Bellotti data*.

**Add a computer** with **Add computer**: its address, your user name, and
the computer it is reached through (e.g. *Bellotti data*). Add buttons for
its web pages under *Buttons*: the remote port, and the address to open
(`{port}` is the local port). Edit or delete it from its ⋮ menu. It stays on
this device only.

**On a computer**, the app has an icon in the menu bar (macOS) or the
taskbar tray (Windows, Linux). Its menu opens every computer's pages, files
and terminal, and lists the running tunnels. Closing the window while
something is connected only hides it, so tunnels keep running; *Quit* in that
menu ends everything. (GNOME shows tray icons only with the AppIndicator
extension, which Ubuntu has.)

**On a phone**, long-press the app icon for the first four pages (e.g.
*WebDAQ · SHADES DAQ*). On Android there is also a home screen widget with up
to six (⋮ → *Add a widget to the home screen*). A tap opens the app and the
page.

**Light or dark**: as the system, or chosen in ⋮.

## When the Bellotti computers change

The Bellotti computers are built into the app (`lib/defaults.dart`, their
host keys in `assets/known_hosts`). To add or change one, edit those two
files and publish a new release; everyone installs it, and on its first start
the app updates the built-in computers. Passwords, user names typed for them
and the computers someone added themselves stay.

## Security

- Passwords and keys stay on the device, in the system keychain (Keychain,
  Credential Manager, libsecret, Android Keystore).
- The host keys of the Bellotti computers are built in. Any other
  computer's key is shown on the first connection and checked on every later
  one. A changed key stops the connection.
- Tunnels listen on this device only (127.0.0.1), as `ssh -L` does.
- WebDAQ is read inside the SSH connection: no port is opened, and the API
  token never leaves it. The app writes only logbook entries there.

## Build

Flutter 3.50 (`flutter pub get`, `flutter run`). Linux builds and tests
need clang, GTK 3, X11 and Xi development files (the tray plug-in builds
native code). Each push to `main` builds
all five platforms in GitHub Actions; a tag `v*` publishes them as a release.
`tool/live_check.dart` tests the SSH layer against the real hosts,
`tool/webdaq_check.dart` reads a WebDAQ, `tool/sync_check.dart` syncs runs
between two hosts, and `tool/screenshots_test.dart` renders the screens with
real data.
