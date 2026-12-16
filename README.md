# Bellotti Connect

Connect to the computers of the Bellotti (IBF) network with a click: open a
terminal, browse and copy files, and open WebDAQ, Grafana and other pages
through SSH tunnels. No `ssh` commands, no config files. Runs on Windows,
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

## Build

Flutter 3.50 (`flutter pub get`, `flutter run`). Linux builds and tests
need clang, GTK 3, X11 and Xi development files (the tray plug-in builds
native code). Each push to `main` builds
all five platforms in GitHub Actions; a tag `v*` publishes them as a release.
`tool/live_check.dart` tests the SSH layer against the real hosts.
