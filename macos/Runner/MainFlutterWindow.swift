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

  // Closing only hides the window, as in other menu-bar apps: tunnels and
  // copies keep running, the menu-bar icon or the Dock brings the window
  // back, and Quit (menu-bar icon, Cmd-Q) ends the app. Caught at -close:
  // on current macOS the title bar's close button calls -close directly,
  // not performClose: (Cmd-W ends there too), and a close request reaches
  // Dart only after the window has gone.
  override func close() {
    orderOut(nil)
  }
}
