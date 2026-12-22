import Cocoa
import FlutterMacOS
import SwiftUI

/// Quick Drop's main window (the window object comes from MainMenu.xib).
/// Content is native SwiftUI; the Flutter engine runs headless behind it.
class MainFlutterWindow: NSWindow, NSToolbarDelegate, MainWindowActions {
  private static let sendItem = NSToolbarItem.Identifier("send")

  override func awakeFromNib() {
    let core = QuickDropCore.shared
    NativeServices.shared.window = self

    let host = NSHostingController(rootView: MainView(model: core.model))
    host.sizingOptions = []
    contentViewController = host

    title = "Quick Drop"
    styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
    titleVisibility = .visible
    let toolbar = NSToolbar(identifier: "QuickDropMain")
    toolbar.delegate = self
    toolbar.displayMode = .iconOnly
    toolbar.allowsUserCustomization = false
    self.toolbar = toolbar
    toolbarStyle = .unified

    isReleasedWhenClosed = false
    minSize = NSSize(width: 400, height: 420)
    setContentSize(NSSize(width: 440, height: 500))
    center()
    setFrameAutosaveName("QuickDropMainWindow")

    DispatchQueue.main.async {
      NSApp.mainMenu = MainMenu.build(target: self)
    }
    #if DEBUG
    DebugSnapshots.install()
    #endif
    super.awakeFromNib()
  }

  // MARK: Toolbar

  func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
    [.flexibleSpace, Self.sendItem]
  }

  func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
    [.flexibleSpace, Self.sendItem]
  }

  func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
               willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
    guard id == Self.sendItem else { return nil }
    let item = NSToolbarItem(itemIdentifier: id)
    item.label = "Send Files"
    item.toolTip = "Send Files"
    item.image = NSImage(systemSymbolName: "square.and.arrow.up", accessibilityDescription: "Send Files")
    item.isBordered = true
    item.target = self
    item.action = #selector(sendFiles)
    return item
  }

  // MARK: Actions

  @objc func sendFiles() {
    NativeServices.shared.showWindow()
    QuickDropCore.shared.model.chooseFilesToSend()
  }

  @objc func showSettings() {
    SettingsWindowController.shared.show()
  }
}
