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
(`{port}` is the local port). Edit or delete a computer from its ⋮ menu.

## When the computers change: the shared host list

Everyone's app follows one list file, kept on a computer of the network (or
at a web address). Set it once in ⋮ → *Shared host list…*.

- **To change the list for everyone**: add or edit the computers in your app,
  then *Shared host list… → Publish this list*. The file gets the computers,
  their page buttons and the host keys your device trusts, so colleagues are
  not asked to trust a new computer.
- **Everyone else** gets the new list the next time they connect to the
  computer that holds it (at most every ten minutes), or with ⋮ → *Update
  the host list*.
- Computers someone added only for themselves stay on their device. A
  personal user name typed on a device is never replaced or published; tick
  *Shared account* on a computer whose user name everyone uses (`shades`,
  `luna`) and it goes into the list.

*Export / Import a host list* still pass a list as a file, without passwords.

## Security

- Passwords and keys stay on the device, in the system keychain (Keychain,
  Credential Manager, libsecret, Android Keystore).
- Host keys of the Bellotti computers are built in, and the shared list
  carries the keys of new computers. Any other computer's key is shown on the
  first connection and checked on every later one; a changed key stops the
  connection. Whoever can write the shared list file decides which keys are
  trusted: keep it where only the group can write.

## Build

Flutter 3.50 (`flutter pub get`, `flutter run`). Each push to `main` builds
all five platforms in GitHub Actions; a tag `v*` publishes them as a release.
`tool/live_check.dart` tests the SSH layer against the real hosts.
