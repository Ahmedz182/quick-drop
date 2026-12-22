import Cocoa
import Combine
import SwiftUI
import UniformTypeIdentifiers

/// The tray that drops down from the menu bar icon while files are dragged
/// onto it (AirDrop style): nearby phones as round drop targets plus a QR
/// code target. Any drop only stages the files: the user then clicks a
/// phone (or Show QR code), and the tray shows the send's progress.
final class DropTray: ObservableObject {
  static let shared = DropTray()

  enum Phase: Equatable { case dragging, staged, sending }

  @Published private(set) var phase: Phase = .dragging
  @Published private(set) var stagedCount = 0
  @Published var showQR = false
  @Published var hovered: String?
  /// The send started from the tray: the device, and the transfers that
  /// existed before it so the new one can be found.
  @Published private(set) var sendingTo: Device?
  private var knownTransferIds: Set<String> = []
  private var finishedAt: Date?

  private var panel: NSPanel?
  private weak var anchor: NSStatusBarButton?
  private var timer: Timer?
  private var outsideSince: Date?
  private var mouseUpAt: Date?
  /// Set when a drop lands in the tray, before its files have loaded.
  private var dropPending = false
  private var clickMonitors: [Any] = []
  private var cancellables: Set<AnyCancellable> = []

  var isOpen: Bool { panel?.isVisible == true }
  private var model: AppModel { QuickDropCore.shared.model }

  private init() {}

  // MARK: Opening and closing

  /// Files are being dragged over the menu bar icon.
  func dragEntered(anchor button: NSStatusBarButton?) {
    if let button { anchor = button }
    if isOpen { outsideSince = nil; return }
    phase = .dragging
    stagedCount = 0
    showQR = false
    sendingTo = nil
    dropPending = false
    mouseUpAt = nil
    outsideSince = nil
    open()
  }

  /// Files dropped on the icon itself: keep the tray open with them staged.
  func stage(_ urls: [URL], showQR qr: Bool = false) {
    let files = urls.filter(\.isFileURL)
    dropPending = false
    guard !files.isEmpty else { return }
    if !isOpen { open() }
    stagedCount = files.count
    showQR = qr
    phase = .staged
    model.sendInTray = true
    model.prepareSend(files)
    watchClicksOutside()
    panel?.makeKey()
  }

  func close() {
    guard let panel else { return }
    timer?.invalidate(); timer = nil
    clickMonitors.forEach(NSEvent.removeMonitor); clickMonitors = []
    cancellables.removeAll()
    if phase == .staged, model.send != nil { model.cancelSend() }
    model.sendInTray = false
    NSAnimationContext.runAnimationGroup({ ctx in
      ctx.duration = 0.15
      panel.animator().alphaValue = 0
    }, completionHandler: { [weak self] in
      panel.orderOut(nil)
      panel.alphaValue = 1
      if self?.panel === panel, self?.isOpen == false { self?.reset() }
    })
  }

  private func reset() {
    phase = .dragging
    stagedCount = 0
    showQR = false
    sendingTo = nil
    hovered = nil
    finishedAt = nil
  }

  private func open() {
    let panel = self.panel ?? makePanel()
    self.panel = panel
    position(panel)
    panel.alphaValue = 1
    panel.orderFrontRegardless()
    timer?.invalidate()
    timer = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: true) { [weak self] _ in self?.tick() }
    model.$transfers.receive(on: RunLoop.main).sink { [weak self] _ in self?.transfersChanged() }.store(in: &cancellables)
    model.$send.receive(on: RunLoop.main).sink { [weak self] send in self?.sendChanged(send) }.store(in: &cancellables)
  }

  private func makePanel() -> NSPanel {
    let panel = TrayPanel(contentRect: NSRect(x: 0, y: 0, width: 340, height: 200),
                          styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
    panel.isFloatingPanel = true
    panel.level = .popUpMenu
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
    panel.backgroundColor = .clear
    panel.isOpaque = false
    panel.hasShadow = true
    panel.hidesOnDeactivate = false
    panel.isReleasedWhenClosed = false
    // The panel follows the SwiftUI content's size as the tray changes.
    let host = NSHostingController(rootView: DropTrayView(tray: self, model: model))
    host.sizingOptions = [.preferredContentSize]
    panel.contentViewController = host
    NotificationCenter.default.addObserver(forName: NSWindow.didResizeNotification, object: panel, queue: .main) { [weak self, weak panel] _ in
      if let panel { self?.position(panel) }
    }
    return panel
  }

  /// Just below the menu bar icon, centered on it, kept on screen.
  private func position(_ panel: NSPanel) {
    let size = panel.contentViewController?.preferredContentSize ?? panel.frame.size
    let screen = anchor?.window?.screen ?? NSScreen.main
    let visible = screen?.visibleFrame ?? .zero
    var origin: NSPoint
    if let buttonFrame = anchor?.window?.frame {
      origin = NSPoint(x: buttonFrame.midX - size.width / 2, y: buttonFrame.minY - 6 - size.height)
    } else {
      origin = NSPoint(x: visible.maxX - size.width - 12, y: visible.maxY - 6 - size.height)
    }
    origin.x = min(max(origin.x, visible.minX + 8), visible.maxX - size.width - 8)
    let frame = NSRect(origin: origin, size: size)
    if panel.frame != frame { panel.setFrame(frame, display: true) }
  }

  // MARK: Watching the drag

  private func tick() {
    guard phase == .dragging, let panel else { return }
    let mouse = NSEvent.mouseLocation
    let overTray = panel.frame.insetBy(dx: -16, dy: -16).contains(mouse)
      || (anchor?.window?.frame.insetBy(dx: -4, dy: -4).contains(mouse) ?? false)
    let dragging = NSEvent.pressedMouseButtons & 1 != 0
    if dragging {
      mouseUpAt = nil
      outsideSince = overTray ? nil : (outsideSince ?? Date())
      if let since = outsideSince, Date().timeIntervalSince(since) > 1 { close() }
    } else {
      // Released: if nothing landed in the tray, the drag was cancelled.
      if dropPending { return }
      mouseUpAt = mouseUpAt ?? Date()
      if let up = mouseUpAt, Date().timeIntervalSince(up) > 0.4 { close() }
    }
  }

  private func watchClicksOutside() {
    guard clickMonitors.isEmpty else { return }
    if let m = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: { [weak self] _ in
      self?.close()
    }) { clickMonitors.append(m) }
    if let m = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: { [weak self] event in
      if let self, event.window !== self.panel, event.window !== self.anchor?.window { self.close() }
      return event
    }) { clickMonitors.append(m) }
  }

  // MARK: Sending

  /// A drop landed in the tray; its files are still loading.
  func noteDrop() { dropPending = true }

  /// A phone clicked while files are staged.
  func sendStaged(to device: Device) {
    guard phase == .staged else { return }
    beginSending(to: device)
    model.sendPending(to: device.id)
  }

  private func beginSending(to device: Device) {
    knownTransferIds = Set(model.transfers.map(\.id))
    sendingTo = device
    showQR = false
    finishedAt = nil
    phase = .sending
    watchClicksOutside()
  }

  /// The transfer started from the tray, once it appears.
  var transfer: TransferItem? {
    guard phase == .sending else { return nil }
    return model.transfers.first { !$0.incoming && !knownTransferIds.contains($0.id) }
  }

  private func sendChanged(_ send: SendInfo?) {
    // A phone that scanned the QR code gets the staged files automatically.
    if phase == .staged, send == nil, let t = model.transfers.first(where: { !$0.incoming && $0.active }) {
      knownTransferIds = Set(model.transfers.map(\.id)).subtracting([t.id])
      sendingTo = model.devices.first { $0.name == t.peer } ?? Device(id: "", name: t.peer, type: "phone")
      showQR = false
      phase = .sending
    }
  }

  private func transfersChanged() {
    guard phase == .sending, let t = transfer, !t.active, finishedAt == nil else { return }
    finishedAt = Date()
    let delay: TimeInterval = t.state == "completed" ? 1.5 : 3
    DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
      if self?.phase == .sending, self?.finishedAt != nil { self?.close() }
    }
  }
}

private final class TrayPanel: NSPanel {
  // Key (without activating the app) only so Esc can close it.
  override var canBecomeKey: Bool { true }
  override func cancelOperation(_ sender: Any?) { DropTray.shared.close() }
}

// MARK: - Views

struct DropTrayView: View {
  @ObservedObject var tray: DropTray
  @ObservedObject var model: AppModel

  var body: some View {
    VStack(spacing: 14) {
      header
      switch tray.phase {
      case .sending:
        SendingProgressView(device: tray.sendingTo, transfer: tray.transfer)
      case .dragging:
        DropZoneHint()
      case .staged:
        if tray.showQR {
          qrView
        } else {
          targets
        }
      }
    }
    .padding(18)
    .frame(width: 340)
    .contentShape(Rectangle())
    .onDrop(of: [.fileURL], isTargeted: nil) { providers in
      tray.noteDrop()
      loadDroppedFileURLs(providers) { tray.stage($0) }
      return true
    }
    .modifier(GlassBackground())
    .padding(1)
  }

  @ViewBuilder private var header: some View {
    switch tray.phase {
    case .dragging:
      EmptyView()
    case .staged:
      VStack(spacing: 2) {
        Text(model.send?.title ?? (tray.stagedCount == 1 ? "1 file" : "\(tray.stagedCount) files"))
          .font(.headline)
          .lineLimit(1)
          .truncationMode(.middle)
        Text(tray.showQR ? "Scan with the phone to send" : "Click a phone to send")
          .font(.subheadline)
          .foregroundStyle(.secondary)
      }
    case .sending:
      EmptyView()
    }
  }

  private var targets: some View {
    VStack(spacing: 10) {
      CenteredFlow(spacing: 8, lineSpacing: 12) {
        ForEach(model.devices) { device in
          TrayTarget(id: device.id, title: device.name, symbol: device.symbol, tray: tray,
                     onDrop: { urls in tray.stage(urls) },
                     onClick: { tray.sendStaged(to: device) })
        }
        TrayTarget(id: "qr", title: "Show QR code", symbol: "qrcode", tray: tray,
                   onDrop: { urls in tray.stage(urls, showQR: true) },
                   onClick: { tray.showQR = true })
      }
      if model.devices.isEmpty {
        Text("No phones nearby. Open Quick Share on the phone, or use the QR code.")
          .font(.caption)
          .foregroundStyle(.secondary)
          .multilineTextAlignment(.center)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
  }

  @ViewBuilder private var qrView: some View {
    VStack(spacing: 10) {
      if let qr = model.send?.qr, let image = qrCode(qr) {
        Image(nsImage: image)
          .interpolation(.none)
          .resizable()
          .frame(width: 170, height: 170)
          .padding(10)
          .background(.white, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
          .accessibilityLabel("QR code")
      } else {
        ProgressView().frame(width: 190, height: 190)
      }
      if !model.devices.isEmpty {
        Button("Show Nearby Phones") { tray.showQR = false }
          .buttonStyle(.link)
          .font(.callout)
      }
    }
  }
}

private struct TrayTarget: View {
  let id: String
  let title: String
  let symbol: String
  @ObservedObject var tray: DropTray
  let onDrop: ([URL]) -> Void
  let onClick: () -> Void
  @State private var targeted = false

  var body: some View {
    let lit = targeted || tray.hovered == id
    VStack(spacing: 6) {
      Image(systemName: symbol)
        .font(.system(size: 26))
        .foregroundStyle(lit ? Color.white : Color.secondary)
        .frame(width: 64, height: 64)
        .background(Circle().fill(lit ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.quaternary)))
        .scaleEffect(lit ? 1.08 : 1)
        .animation(.spring(duration: 0.2), value: lit)
      Text(title)
        .font(.callout)
        .lineLimit(2)
        .multilineTextAlignment(.center)
        .frame(width: 92)
    }
    .contentShape(Rectangle())
    .onTapGesture(perform: onClick)
    .onDrop(of: [.fileURL], isTargeted: Binding(get: { targeted }, set: { on in
      targeted = on
      if on { tray.hovered = id } else if tray.hovered == id { tray.hovered = nil }
    })) { providers in
      tray.noteDrop()
      loadDroppedFileURLs(providers, completion: onDrop)
      return true
    }
    .accessibilityElement(children: .combine)
    .accessibilityAddTraits(.isButton)
    .accessibilityLabel(title)
  }
}

/// Reads file URLs from dropped item providers and calls back on the main queue.
func loadDroppedFileURLs(_ providers: [NSItemProvider], completion: @escaping ([URL]) -> Void) {
  let group = DispatchGroup()
  let lock = NSLock()
  var urls: [URL] = []
  for p in providers where p.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
    group.enter()
    _ = p.loadObject(ofClass: URL.self) { url, _ in
      if let url { lock.lock(); urls.append(url); lock.unlock() }
      group.leave()
    }
  }
  group.notify(queue: .main) { completion(urls) }
}

private struct SendingProgressView: View {
  let device: Device?
  let transfer: TransferItem?

  private var status: String {
    guard let t = transfer else { return "Connecting…" }
    switch t.state {
    case "connecting": return "Connecting…"
    case "waitingForPeer": return "Waiting for \(t.peer) to accept…"
    case "transferring": return "Sending… \(Int(((t.progress ?? 0) * 100).rounded()))%"
    case "completed": return "Sent"
    case "declined": return "\(t.peer) declined"
    case "canceled": return "Canceled"
    default: return t.subtitle.isEmpty ? "Couldn’t send" : t.subtitle
    }
  }

  private var progress: Double {
    guard let t = transfer else { return 0 }
    if t.state == "completed" { return 1 }
    return t.state == "transferring" ? (t.progress ?? 0) : 0
  }

  private var done: Bool { transfer?.state == "completed" }
  private var failed: Bool { ["declined", "canceled", "failed"].contains(transfer?.state ?? "") }

  var body: some View {
    VStack(spacing: 8) {
      ZStack {
        Circle().fill(.quaternary)
        Image(systemName: done ? "checkmark" : failed ? "xmark" : (device?.symbol ?? "smartphone"))
          .font(.system(size: 28, weight: done || failed ? .semibold : .regular))
          .foregroundStyle(done ? Color.accentColor : .secondary)
        Circle().stroke(.quaternary, lineWidth: 4).padding(2)
        Circle()
          .trim(from: 0, to: progress)
          .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 4, lineCap: .round))
          .rotationEffect(.degrees(-90))
          .padding(2)
          .animation(.linear(duration: 0.2), value: progress)
      }
      .frame(width: 72, height: 72)
      Text(device?.name ?? transfer?.peer ?? "")
        .font(.headline)
        .lineLimit(1)
      Text(status)
        .font(.subheadline)
        .foregroundStyle(failed ? Color.red : .secondary)
        .multilineTextAlignment(.center)
        .lineLimit(2)
      if let t = transfer {
        Text(t.title)
          .font(.caption)
          .foregroundStyle(.secondary)
          .lineLimit(1)
          .truncationMode(.middle)
      }
    }
    .padding(.vertical, 4)
    .frame(maxWidth: .infinity)
  }
}

/// Shown while files are dragged toward the menu bar icon.
private struct DropZoneHint: View {
  var body: some View {
    VStack(spacing: 8) {
      Image(systemName: "arrow.down.doc")
        .font(.system(size: 30, weight: .regular))
        .foregroundStyle(Color.accentColor)
      Text("Drop files here to send")
        .font(.headline)
    }
    .frame(maxWidth: .infinity, minHeight: 110)
    .background(
      RoundedRectangle(cornerRadius: 14, style: .continuous)
        .strokeBorder(Color.accentColor.opacity(0.6), style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
    )
    .accessibilityElement(children: .combine)
  }
}

// MARK: - Noticing a file drag before it reaches the icon

extension DropTray {
  /// Watches mouse drags anywhere (no special permission needed for mouse
  /// events) and shows the hint when a file drag comes near the menu bar icon.
  func watchForFileDrags() {
    var countAtMouseDown = NSPasteboard(name: .drag).changeCount
    NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown]) { _ in
      countAtMouseDown = NSPasteboard(name: .drag).changeCount
    }
    NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDragged]) { [weak self] _ in
      guard let self, !self.isOpen, let icon = self.anchorFrame else { return }
      let mouse = NSEvent.mouseLocation
      let near = icon.insetBy(dx: -160, dy: -120).contains(mouse)
      guard near else { return }
      let pb = NSPasteboard(name: .drag)
      guard pb.changeCount != countAtMouseDown,
            pb.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) else { return }
      countAtMouseDown = pb.changeCount  // once per drag
      self.dragEntered(anchor: NativeServices.shared.statusButton)
    }
  }

  private var anchorFrame: NSRect? { NativeServices.shared.statusButton?.window?.frame }
}
