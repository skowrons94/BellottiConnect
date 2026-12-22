# Bellotti Connect

The computers of the Bellotti (IBF) and LUNA 400kV labs with a click: a
terminal, the files, WebDAQ and other pages through SSH tunnels, the state of
every DAQ, alarm notifications, and copies of runs to the LUNA drives. No
`ssh` commands, no config files. Windows, macOS, Linux and Android.

## Install

From the [latest release](../../releases/latest):

| System  | File | Notes |
|---------|------|-------|
| Windows | `BellottiConnect-windows-x64.zip` | Unzip, run `bellotti_connect.exe`. |
| macOS   | `BellottiConnect-macos.zip` | Unzip, move to Applications. First start: right-click → Open (not notarised). |
| Linux   | `BellottiConnect-linux-x64.tar.gz` | Unpack, run `BellottiConnect/bellotti_connect`. Needs GTK 3 and libsecret. |
| Android | `BellottiConnect-android.apk` | Open it on the phone and allow installing from this source. |

iPhone: not supported (it needs a paid Apple developer account to install).

A new version installs over the old one and keeps your logins.

## Use

1. **LNGS network.** The computers need the LNGS VPN (or the lab network).
   When one does not answer, the app offers to start the VPN:
   - Linux: through NetworkManager (needs `NetworkManager-openvpn`); your
     LNGS user name and password are asked once.
   - Windows: through OpenVPN GUI; macOS: through Tunnelblick. Each needs an
     administrator once, to install.
   - Android: connect in the OpenVPN app with the profile LNGS gives you.
2. The lab computers are listed. Press **Files**, **Terminal** or a page
   button such as **WebDAQ**. The computer icon connects; a second press
   disconnects.
3. The first time, the app asks for your user name and password on each
   computer on the way. *Remember on this device* keeps the password in the
   system keychain. ⋮ → **Login** changes them; ⋮ → **Test connection** shows
   where a connection stops (VPN, a computer on the way, the login).

**Files** opens where you were last on that computer. The star saves the
folder as a button on the computer's card. Tap a file to download it, a
folder to enter it; long press (or right click) chooses several, to download
them or **sync** them to another computer. Nothing can be deleted or renamed
from here, and uploads never replace a file.

**Page buttons** open a tunnel and the page in your browser; a second press
stops it. The list at the top shows the tunnels running.

**Overview** (top bar) shows every WebDAQ: the run, rates, beam current,
alarms. It needs your WebDAQ API token once (WebDAQ → Settings → My account →
API tokens; a read-only one is enough). The state read last also shows at the
top of the list, in the tray menu and on the Android widget.

**Alarm notifications** (⋮): the DAQs this device is connected to are read
every minute, and each new alarm or board error is a notification. A watched
DAQ that disconnects is notified too. For a shift phone or laptop; DAQs with
internet can also send alarms themselves (WebDAQ → Notifications: Telegram,
e-mail, ntfy).

**Sync runs** (top bar) copies a DAQ's data to a drive (luna03, luna04):
- runs (one folder per run), other folders (e.g. ROOT files) or single files
  (a database), each into its own folder at the destination;
- per folder: all files, raw only, or ROOT only.

The list shows each run as new, copied, or with files missing; choose and
press **Copy**. The rules:
- only what is missing is sent, so a sync can be repeated at any time;
- the DAQ's files are only read; a DAQ is never a destination;
- nothing at the destination is deleted or replaced (a file that differs is
  shown and kept);
- the run being taken, and anything changed in the last 10 minutes, waits;
- after a copy, each file's checksum is compared on both computers (only the
  sums travel). ⋮ → **Verify copies** checks again later.

The data pass through the device running the app: for large runs use a
computer at the lab. On a computer, closing the window only hides it: the
app keeps running in the menu bar (macOS) or tray (Windows, Linux), whose icon
brings the window back, and *Quit* in the icon's menu ends it (on Linux only while
connected, after asking); on Android the app keeps going in the background
with a notification.

**Remote desktop** buttons (Remote Desktop, NoMachine, VNC) open a tunnel and
the desktop program; if none takes the link, `127.0.0.1:port` is copied.

On Windows, **Remote Desktop** on **12C+12C DAQ** (`192.168.100.14`) opens the
separate GNOME session inside Bellotti Connect. It requires Microsoft Edge
WebView2 Runtime and the DAQ's `bellotti-desktop.service` user unit. The app
starts the service over SSH, reads its temporary VNC credential from
`$XDG_RUNTIME_DIR/bellotti-desktop/vnc-password`, and forwards RFB to TigerVNC
on the DAQ's loopback port `5900`. The noVNC viewer is bundled with the app.
Click inside the desktop to focus the remote keyboard.

In **Terminal** on Windows, use **Ctrl+Shift+V** or the toolbar's **Paste**
button to paste into the active SSH session.

**Add a computer**: its address, your user name and the computer it is
reached through; buttons for its pages under *Buttons*. It stays on this
device.

## When the lab computers change

They are built in (`lib/defaults.dart`, host keys in `assets/known_hosts`):
edit those and publish a release. A reinstalled computer has a new host key;
until a release has it, ⋮ → **Forget host key** sets the old one aside (check
the new fingerprint with its admin).

## Security

- Passwords and keys stay on the device, in the system keychain.
- Host keys of the lab computers are built in; others are shown once and
  checked on every connection. A changed key stops the connection.
- Tunnels listen on this device only (127.0.0.1).
- WebDAQ is read inside the SSH connection; the app only reads there.
- Lost device: revoke its WebDAQ tokens and change your passwords.

## Build

Flutter 3.50 (`flutter pub get`, `flutter run`); Linux builds and tests need
clang, GTK 3, X11 and Xi. Each push to `main` builds the platforms in GitHub
Actions; a tag `v*` publishes a release. Android releases are signed with
the key in the repository secrets `BC_KEYSTORE_B64`, `BC_KEYSTORE_PASSWORD`,
`BC_KEY_ALIAS`, `BC_KEY_PASSWORD` (without them, a debug key that changes).
`tool/live_check.dart`, `tool/webdaq_check.dart` and `tool/sync_check.dart`
check against the real computers; `tool/screenshots_test.dart` renders the
screens.
