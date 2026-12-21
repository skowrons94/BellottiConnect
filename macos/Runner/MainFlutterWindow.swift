import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)

    super.awakeFromNib()
  }

  // The close button (and Cmd-W) only hides the window, as in other menu-bar
  // apps: tunnels and copies keep running, the menu-bar icon or the Dock
  // brings the window back, and Quit (menu-bar icon, Cmd-Q) ends the app.
  // Done here because a close request reaches Dart only after the window has
  // already closed.
  override func performClose(_ sender: Any?) {
    orderOut(sender)
  }
}
