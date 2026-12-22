import Cocoa
import FlutterMacOS
import ServiceManagement

/// Native services for Quick Drop's Dart engine, on the "quickdrop/native" channel.
final class NativeServices: NSObject {
  static let shared = NativeServices()

  private var channel: FlutterMethodChannel?
  weak var window: NSWindow?
  private var dartReady = false
  private var pendingOpenPaths: [String] = []

  // Bonjour
  private var publishedService: NetService?
  private var browser: NetServiceBrowser?
  private var resolving: [String: NetService] = [:]

  // Menu bar extra
  private var statusItem: NSStatusItem?

  // Destination folder access
  private var accessedFolder: URL?

  private static let serviceType = "_FC9F5ED42C8A._tcp."
  private static let bookmarkKey = "QuickDropDestinationBookmark"

  func attach(messenger: FlutterBinaryMessenger) {
    let ch = FlutterMethodChannel(name: "quickdrop/native", binaryMessenger: messenger)
    ch.setMethodCallHandler { [weak self] call, result in
      self?.handle(call, result: result)
    }
    channel = ch
    // Finder: Services → "Send with Quick Drop".
    NSApp.servicesProvider = self
    NSUpdateDynamicServices()
    setUpStatusItem()
  }

  // MARK: - Dart → native

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any] ?? [:]
    switch call.method {
    case "ready":
      dartReady = true
      if !pendingOpenPaths.isEmpty {
        channel?.invokeMethod("openFiles", arguments: ["paths": pendingOpenPaths])
        pendingOpenPaths.removeAll()
      }
      result(nil)
    case "computerName":
      result(Host.current().localizedName ?? "Mac")
    case "downloadsDirectory":
      // Inside the sandbox this is the container's Downloads link, which the
      // Downloads entitlement lets us write through without any prompt.
      let url = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
      result(url?.path)
    case "publish":
      publish(name: args["name"] as? String ?? "", port: args["port"] as? Int ?? 0,
              txt: args["txt"] as? [String: String] ?? [:])
      result(nil)
    case "unpublish":
      unpublish()
      result(nil)
    case "startBrowse":
      startBrowse()
      result(nil)
    case "stopBrowse":
      stopBrowse()
      result(nil)
    case "updateStatusItem":
      updateStatusItem(visible: args["visible"] as? Bool ?? true,
                       pending: args["pending"] as? Bool ?? false,
                       progress: args["progress"] as? Double,
                       transfers: args["transfers"] as? [[String: Any]] ?? [])
      result(nil)
    case "isAppActive":
      result(NSApp.isActive && (window?.isVisible ?? false))
    case "showWindow":
      showWindow()
      result(nil)
    case "closeWindow":
      window?.performClose(nil)
      result(nil)
    case "revealInFinder":
      let urls = (args["paths"] as? [String] ?? []).map { URL(fileURLWithPath: $0).resolvingSymlinksInPath() }
      if !urls.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(urls) }
      result(nil)
    case "openPath":
      if let path = args["path"] as? String {
        NSWorkspace.shared.open(URL(fileURLWithPath: path))
      }
      result(nil)
    case "openURL":
      if let s = args["url"] as? String, let url = URL(string: s),
         ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
        NSWorkspace.shared.open(url)
      }
      result(nil)
    case "chooseFolder":
      chooseFolder(result: result)
    case "savedFolder":
      result(restoreFolder()?.path)
    case "clearSavedFolder":
      accessedFolder?.stopAccessingSecurityScopedResource()
      accessedFolder = nil
      UserDefaults.standard.removeObject(forKey: NativeServices.bookmarkKey)
      result(nil)
    case "launchAtLogin":
      result(SMAppService.mainApp.status == .enabled)
    case "setLaunchAtLogin":
      do {
        if args["enabled"] as? Bool ?? false {
          try SMAppService.mainApp.register()
        } else {
          try SMAppService.mainApp.unregister()
        }
        result(SMAppService.mainApp.status == .enabled)
      } catch {
        result(FlutterError(code: "login_item", message: error.localizedDescription, details: nil))
      }
    case "bounceDock":
      NSApp.requestUserAttention(.informationalRequest)
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  // MARK: - Files opened from the Dock or "Open With"

  func openFiles(_ paths: [String]) {
    if dartReady, let channel {
      channel.invokeMethod("openFiles", arguments: ["paths": paths])
    } else {
      pendingOpenPaths.append(contentsOf: paths)
    }
    showWindow()
  }

  /// The "Send with Quick Drop" service (Finder right-click → Services).
  @objc func sendWithQuickDrop(_ pboard: NSPasteboard, userData: String?,
                               error: AutoreleasingUnsafeMutablePointer<NSString?>) {
    let urls = pboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    if urls.isEmpty { error.pointee = "No files to send." as NSString; return }
    openFiles(urls.map(\.path))
  }

  func showWindow() {
    NSApp.activate()
    window?.makeKeyAndOrderFront(nil)
  }

  // MARK: - Bonjour

  private func publish(name: String, port: Int, txt: [String: String]) {
    unpublish()
    let service = NetService(domain: "", type: NativeServices.serviceType, name: name, port: Int32(port))
    var record: [String: Data] = [:]
    for (k, v) in txt { record[k] = v.data(using: .utf8) }
    service.setTXTRecord(NetService.data(fromTXTRecord: record))
    service.delegate = self
    service.publish()
    publishedService = service
  }

  private func unpublish() {
    publishedService?.stop()
    publishedService = nil
  }

  private func startBrowse() {
    stopBrowse()
    let b = NetServiceBrowser()
    b.delegate = self
    b.searchForServices(ofType: NativeServices.serviceType, inDomain: "local.")
    browser = b
  }

  private func stopBrowse() {
    browser?.stop()
    browser = nil
    for s in resolving.values { s.stop(); s.stopMonitoring() }
    resolving.removeAll()
  }

  private func report(_ service: NetService) {
    guard let host = service.hostName, service.port > 0 else { return }
    var n: String?
    if let data = service.txtRecordData() {
      let dict = NetService.dictionary(fromTXTRecord: data)
      if let v = dict["n"] { n = String(data: v, encoding: .utf8) }
    }
    var ipv4: [String] = []
    var ipv6: [String] = []
    for addr in service.addresses ?? [] {
      addr.withUnsafeBytes { raw in
        guard let sa = raw.baseAddress?.assumingMemoryBound(to: sockaddr.self) else { return }
        var buf = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        if getnameinfo(sa, socklen_t(addr.count), &buf, socklen_t(buf.count), nil, 0, NI_NUMERICHOST) == 0 {
          let s = String(cString: buf)
          if sa.pointee.sa_family == sa_family_t(AF_INET) { ipv4.append(s) } else { ipv6.append(s) }
        }
      }
    }
    channel?.invokeMethod("serviceFound", arguments: [
      "name": service.name,
      "host": host,
      "port": service.port,
      "addresses": ipv4 + ipv6,
      "n": n as Any,
    ])
  }

  // MARK: - Menu bar extra

  private var statusVisible = true
  private var statusProgress: Double?
  private var statusPending = false
  private var statusTransfers: [[String: Any]] = []

  private func setUpStatusItem() {
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    item.button?.setAccessibilityLabel("Quick Drop")
    statusItem = item
    rebuildStatusItem()
    // Drop files on the menu bar icon to send them.
    if let window = item.button?.window {
      statusDrop.button = item.button
      window.registerForDraggedTypes([.fileURL] + NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) })
      window.delegate = statusDrop
      DropTray.shared.watchForFileDrags()
    }
  }

  private let statusDrop = StatusItemDropTarget()
  var statusButton: NSStatusBarButton? { statusItem?.button }

  /// Files handed over without picking a phone: open the Send sheet.
  func sendDroppedFiles(_ urls: [URL]) {
    let paths = urls.filter(\.isFileURL).map(\.path)
    if !paths.isEmpty { openFiles(paths) }
  }

  private func updateStatusItem(visible: Bool, pending: Bool, progress: Double?, transfers: [[String: Any]]) {
    statusVisible = visible
    statusPending = pending
    statusProgress = progress
    statusTransfers = transfers
    rebuildStatusItem()
  }

  private func rebuildStatusItem() {
    guard let item = statusItem else { return }
    item.button?.image = statusIcon(progress: statusProgress, dimmed: !statusVisible, badge: statusPending)
    item.button?.setAccessibilityLabel(statusPending ? "Quick Drop, request waiting" : "Quick Drop")

    let menu = NSMenu()
    menu.autoenablesItems = false

    // Requests waiting for an answer come first, with Accept / Decline.
    for t in statusTransfers where t["needsDecision"] as? Bool == true {
      let id = t["id"] as? String ?? ""
      let peer = t["peer"] as? String ?? "A device"
      let header = NSMenuItem(title: "\(peer) wants to send", action: nil, keyEquivalent: "")
      header.isEnabled = false
      if #available(macOS 14.4, *) { header.subtitle = t["title"] as? String }
      header.image = NSImage(systemSymbolName: "arrow.down.circle.fill", accessibilityDescription: nil)
      menu.addItem(header)
      let accept = NSMenuItem(title: "Accept", action: #selector(acceptFromMenu(_:)), keyEquivalent: "")
      accept.target = self
      accept.representedObject = id
      accept.indentationLevel = 1
      menu.addItem(accept)
      let decline = NSMenuItem(title: "Decline", action: #selector(declineFromMenu(_:)), keyEquivalent: "")
      decline.target = self
      decline.representedObject = id
      decline.indentationLevel = 1
      menu.addItem(decline)
      menu.addItem(.separator())
    }

    menu.addItem(NSMenuItem.sectionHeader(title: "Allow me to be discovered by"))
    let everyone = NSMenuItem(title: "Everyone", action: #selector(discoverEveryone), keyEquivalent: "")
    everyone.target = self
    everyone.state = statusVisible ? .on : .off
    menu.addItem(everyone)
    let noOne = NSMenuItem(title: "No One", action: #selector(discoverNoOne), keyEquivalent: "")
    noOne.target = self
    noOne.state = statusVisible ? .off : .on
    menu.addItem(noOne)

    menu.addItem(.separator())
    let send = NSMenuItem(title: "Send Files…", action: #selector(sendFiles), keyEquivalent: "")
    send.target = self
    menu.addItem(send)

    if !statusTransfers.isEmpty {
      if statusTransfers.contains(where: { $0["needsDecision"] as? Bool != true }) {
        menu.addItem(.separator())
        menu.addItem(NSMenuItem.sectionHeader(title: "Recent"))
      }
      for (index, t) in statusTransfers.enumerated() where t["needsDecision"] as? Bool != true {
        let title = t["title"] as? String ?? ""
        let detail = t["detail"] as? String ?? ""
        let incoming = t["incoming"] as? Bool ?? true
        let entry = NSMenuItem(title: title, action: #selector(openTransfer(_:)), keyEquivalent: "")
        entry.target = self
        entry.tag = index
        if #available(macOS 14.4, *) { entry.subtitle = detail } else { entry.toolTip = detail }
        entry.image = NSImage(systemSymbolName: incoming ? "arrow.down.circle" : "arrow.up.circle",
                              accessibilityDescription: incoming ? "Received" : "Sent")
        if let progress = t["progress"] as? Double {
          entry.view = StatusProgressRow.make(title: title, detail: detail, incoming: incoming, progress: progress)
        }
        menu.addItem(entry)
      }
    }

    menu.addItem(.separator())
    let open = NSMenuItem(title: "Open Quick Drop", action: #selector(openMainWindow), keyEquivalent: "")
    open.target = self
    menu.addItem(open)
    menu.addItem(NSMenuItem(title: "Quit Quick Drop", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
    item.menu = menu
  }

  /// Template icon; while a transfer runs, a progress ring surrounds it.
  private func statusIcon(progress: Double?, dimmed: Bool, badge: Bool) -> NSImage {
    if badge {
      // Not a template image, so the dot can be colored. The drawing handler
      // runs at draw time, so labelColor follows the menu bar's appearance.
      let image = NSImage(size: NSSize(width: 20, height: 20), flipped: false) { rect in
        let config = NSImage.SymbolConfiguration(pointSize: 14, weight: .semibold)
          .applying(.init(paletteColors: [NSColor.labelColor]))
        if let sym = NSImage(systemSymbolName: "arrow.left.arrow.right", accessibilityDescription: nil)?
          .withSymbolConfiguration(config) {
          let s = sym.size
          sym.draw(in: NSRect(x: 1, y: rect.midY - s.height / 2, width: s.width, height: s.height))
        }
        NSColor.systemRed.setFill()
        NSBezierPath(ovalIn: NSRect(x: rect.maxX - 7, y: rect.maxY - 7, width: 7, height: 7)).fill()
        return true
      }
      image.isTemplate = false
      return image
    }
    return templateStatusIcon(progress: progress, dimmed: dimmed)
  }

  /// Template icon. While anything is sending or receiving, a ring around
  /// the arrows fills with the combined progress (empty while connecting).
  private func templateStatusIcon(progress: Double?, dimmed: Bool) -> NSImage {
    let size = NSSize(width: 20, height: 20)
    let image = NSImage(size: size, flipped: false) { rect in
      let config = NSImage.SymbolConfiguration(pointSize: progress == nil ? 14 : 9, weight: progress == nil ? .semibold : .bold)
      if let p = progress {
        let lineWidth: CGFloat = 2.2
        let inset = rect.insetBy(dx: lineWidth / 2 + 0.5, dy: lineWidth / 2 + 0.5)
        let track = NSBezierPath(ovalIn: inset)
        track.lineWidth = lineWidth
        NSColor.black.withAlphaComponent(0.3).setStroke()
        track.stroke()
        if p > 0 {
          let arc = NSBezierPath()
          arc.appendArc(withCenter: NSPoint(x: rect.midX, y: rect.midY), radius: inset.width / 2, startAngle: 90,
                        endAngle: 90 - 360 * CGFloat(max(0.03, min(1, p))), clockwise: true)
          arc.lineWidth = lineWidth
          arc.lineCapStyle = .round
          NSColor.black.setStroke()
          arc.stroke()
        }
      }
      if let sym = NSImage(systemSymbolName: "arrow.left.arrow.right", accessibilityDescription: nil)?
        .withSymbolConfiguration(config) {
        let s = sym.size
        sym.draw(in: NSRect(x: rect.midX - s.width / 2, y: rect.midY - s.height / 2, width: s.width, height: s.height),
                 from: .zero, operation: .sourceOver, fraction: dimmed ? 0.45 : 1)
      }
      return true
    }
    image.isTemplate = true
    image.accessibilityDescription = progress.map { "Quick Drop, \(Int(($0 * 100).rounded())) percent" } ?? "Quick Drop"
    return image
  }

  @objc func acceptFromMenu(_ sender: NSMenuItem) {
    if let id = sender.representedObject as? String { QuickDropCore.shared.model.accept(id) }
  }

  @objc func declineFromMenu(_ sender: NSMenuItem) {
    if let id = sender.representedObject as? String { QuickDropCore.shared.model.decline(id) }
  }

  /// The menu and icon as currently built (used by debug checks).
  var statusMenu: NSMenu? { statusItem?.menu }
  var statusButtonImage: NSImage? { statusItem?.button?.image }

  @objc private func discoverEveryone() { QuickDropCore.shared.model.setVisible(true) }
  @objc private func discoverNoOne() { QuickDropCore.shared.model.setVisible(false) }

  @objc private func sendFiles() {
    showWindow()
    QuickDropCore.shared.model.chooseFilesToSend()
  }

  @objc private func openMainWindow() { showWindow() }

  @objc private func openTransfer(_ sender: NSMenuItem) {
    guard sender.tag < statusTransfers.count else { return }
    let paths = statusTransfers[sender.tag]["paths"] as? [String] ?? []
    let urls = paths.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath() }
      .filter { FileManager.default.fileExists(atPath: $0.path) }
    if urls.isEmpty {
      showWindow()
    } else {
      NSWorkspace.shared.activateFileViewerSelecting(urls)
    }
  }

  // MARK: - Destination folder

  private func chooseFolder(result: @escaping FlutterResult) {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.allowsMultipleSelection = false
    panel.canCreateDirectories = true
    panel.prompt = "Choose"
    panel.message = "Choose where Quick Drop saves files you receive."
    let completion: (NSApplication.ModalResponse) -> Void = { response in
      guard response == .OK, let url = panel.url else { result(nil); return }
      do {
        let data = try url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
        UserDefaults.standard.set(data, forKey: NativeServices.bookmarkKey)
        self.accessedFolder?.stopAccessingSecurityScopedResource()
        _ = url.startAccessingSecurityScopedResource()
        self.accessedFolder = url
        result(url.path)
      } catch {
        result(FlutterError(code: "bookmark", message: error.localizedDescription, details: nil))
      }
    }
    if let window = NSApp.keyWindow ?? window { panel.beginSheetModal(for: window, completionHandler: completion) }
    else { completion(panel.runModal()) }
  }

  private func restoreFolder() -> URL? {
    if let accessedFolder { return accessedFolder }
    guard let data = UserDefaults.standard.data(forKey: NativeServices.bookmarkKey) else { return nil }
    var stale = false
    guard let url = try? URL(resolvingBookmarkData: data, options: .withSecurityScope,
                             relativeTo: nil, bookmarkDataIsStale: &stale) else { return nil }
    guard url.startAccessingSecurityScopedResource() else { return nil }
    if stale, let fresh = try? url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil) {
      UserDefaults.standard.set(fresh, forKey: NativeServices.bookmarkKey)
    }
    accessedFolder = url
    return url
  }
}

// MARK: - NetService delegates

extension NativeServices: NetServiceDelegate, NetServiceBrowserDelegate {
  func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
    if service.name == publishedService?.name { return }
    resolving[service.name] = service
    service.delegate = self
    service.resolve(withTimeout: 10)
    service.startMonitoring()
  }

  func netServiceBrowser(_ browser: NetServiceBrowser, didRemove service: NetService, moreComing: Bool) {
    resolving[service.name]?.stop()
    resolving[service.name]?.stopMonitoring()
    resolving.removeValue(forKey: service.name)
    channel?.invokeMethod("serviceLost", arguments: ["name": service.name])
  }

  func netServiceDidResolveAddress(_ sender: NetService) {
    guard resolving[sender.name] === sender else { return }
    report(sender)
  }

  func netService(_ sender: NetService, didUpdateTXTRecord data: Data) {
    guard resolving[sender.name] === sender else { return }
    report(sender)
  }

  func netService(_ sender: NetService, didNotPublish errorDict: [String: NSNumber]) {
    channel?.invokeMethod("publishFailed", arguments: ["error": errorDict.description])
  }
}

// MARK: - Menu bar drop target

/// The status item's window forwards drags to its delegate. Highlights the
/// icon while files hover over it and hands dropped files to the Send sheet.
final class StatusItemDropTarget: NSObject, NSWindowDelegate, NSDraggingDestination {
  weak var button: NSStatusBarButton?
  private let promiseQueue = OperationQueue()

  private func accepts(_ info: NSDraggingInfo) -> Bool {
    let pb = info.draggingPasteboard
    return pb.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
      || pb.canReadObject(forClasses: [NSFilePromiseReceiver.self], options: nil)
  }

  func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
    guard accepts(sender) else { return [] }
    button?.highlight(true)
    DropTray.shared.dragEntered(anchor: button)
    return .copy
  }

  func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
    accepts(sender) ? .copy : []
  }

  func draggingExited(_ sender: NSDraggingInfo?) {
    button?.highlight(false)
  }

  func draggingEnded(_ sender: NSDraggingInfo) {
    button?.highlight(false)
  }

  func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
    button?.highlight(false)
    let pb = sender.draggingPasteboard
    let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    if !urls.isEmpty {
      DropTray.shared.noteDrop()
      DropTray.shared.stage(urls)
      return true
    }
    // File promises (for example photos dragged from Photos).
    let receivers = pb.readObjects(forClasses: [NSFilePromiseReceiver.self], options: nil) as? [NSFilePromiseReceiver] ?? []
    guard !receivers.isEmpty else { return false }
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("Dropped-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let group = DispatchGroup()
    var received: [URL] = []
    let lock = NSLock()
    for r in receivers {
      group.enter()
      r.receivePromisedFiles(atDestination: dir, options: [:], operationQueue: promiseQueue) { url, error in
        if error == nil { lock.lock(); received.append(url); lock.unlock() }
        group.leave()
      }
    }
    DropTray.shared.noteDrop()
    group.notify(queue: .main) { DropTray.shared.stage(received) }
    return true
  }
}
