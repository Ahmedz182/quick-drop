import Cocoa
import FlutterMacOS

@main
class AppDelegate: FlutterAppDelegate {
  // Quick Drop keeps running in the menu bar when its window is closed.
  override func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    return false
  }

  override func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
    if !flag { NativeServices.shared.showWindow() }
    return true
  }

  override func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
    return true
  }

  // Files dropped on the Dock icon or opened with "Open With → Quick Drop".
  override func application(_ application: NSApplication, open urls: [URL]) {
    NativeServices.shared.openFiles(urls.filter { $0.isFileURL }.map { $0.path })
  }
}
