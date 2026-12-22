import Cocoa
import CoreImage.CIFilterBuiltins
import FlutterMacOS
import SwiftUI
import UniformTypeIdentifiers

// Quick Drop's interface: native SwiftUI in an AirDrop-like layout. The Dart
// engine (lib/main.dart) runs headless and owns discovery and transfers; it
// sends state snapshots over "quickdrop/ui" and receives user actions back.

// MARK: - Engine

final class QuickDropCore {
  static let shared = QuickDropCore()

  let engine: FlutterEngine
  let model: AppModel

  private init() {
    engine = FlutterEngine(name: "quickdrop", project: nil, allowHeadlessExecution: true)
    let channel = FlutterMethodChannel(name: "quickdrop/ui", binaryMessenger: engine.binaryMessenger)
    model = AppModel(channel: channel)
    channel.setMethodCallHandler { [model] call, result in
      if call.method == "state", let state = call.arguments as? [String: Any] {
        model.apply(state)
      }
      result(nil)
    }
    NativeServices.shared.attach(messenger: engine.binaryMessenger)
    RegisterGeneratedPlugins(registry: engine)
    engine.run(withEntrypoint: nil)
  }
}

// MARK: - Model

struct Device: Identifiable, Equatable {
  let id: String
  let name: String
  let type: String

  var symbol: String {
    switch type {
    case "tablet": return "ipad.landscape"
    case "laptop": return "laptopcomputer"
    default: return "smartphone"
    }
  }
}

struct SharedText: Hashable {
  let text: String
  let isUrl: Bool
}

struct TransferItem: Identifiable, Equatable {
  let id: String
  let incoming: Bool
  let state: String
  let active: Bool
  let title: String
  let subtitle: String
  let peer: String
  let progress: Double?
  let mime: String
  let count: Int
  let size: String
  let names: [String]
  let paths: [String]
  let texts: [SharedText]

  var needsDecision: Bool { state == "waitingForYou" }
  var failed: Bool { state == "failed" }
  var finished: Bool { !active }

  var symbol: String {
    if mime == "multiple" { return "doc.on.doc" }
    if mime.hasPrefix("image/") { return "photo" }
    if mime.hasPrefix("video/") { return "film" }
    if mime.hasPrefix("audio/") { return "music.note" }
    if mime == "application/pdf" { return "doc.richtext" }
    if mime.hasPrefix("text/") { return texts.contains(where: \.isUrl) ? "link" : "doc.text" }
    if mime.contains("zip") || mime.contains("archive") { return "doc.zipper" }
    return "doc"
  }
}

struct SendInfo: Equatable {
  let count: Int
  let title: String
  let detail: String
  let paths: [String]
  let qr: String?
}

final class AppModel: ObservableObject {
  @Published var name = ""
  @Published var visible = true
  @Published var autoAccept = false
  @Published var launchAtLogin = false
  @Published var folderName = "Downloads"
  @Published var usesCustomFolder = false
  @Published var devices: [Device] = []
  @Published var transfers: [TransferItem] = []
  @Published var send: SendInfo?
  /// The incoming request currently shown as an alert.
  @Published var decision: TransferItem?
  @Published var notice: String?

  private let channel: FlutterMethodChannel
  private var askedAbout: Set<String> = []

  init(channel: FlutterMethodChannel) {
    self.channel = channel
  }

  func apply(_ s: [String: Any]) {
    name = s["name"] as? String ?? ""
    visible = s["visible"] as? Bool ?? true
    autoAccept = s["autoAccept"] as? Bool ?? false
    launchAtLogin = s["launchAtLogin"] as? Bool ?? false
    folderName = s["folderName"] as? String ?? "Downloads"
    usesCustomFolder = s["usesCustomFolder"] as? Bool ?? false
    let newDevices = (s["devices"] as? [[String: Any]] ?? []).map {
      Device(id: $0["id"] as? String ?? "", name: $0["name"] as? String ?? "", type: $0["type"] as? String ?? "")
    }
    if newDevices != devices { devices = newDevices }
    let newTransfers = (s["transfers"] as? [[String: Any]] ?? []).map { t in
      TransferItem(
        id: t["id"] as? String ?? "",
        incoming: t["incoming"] as? Bool ?? true,
        state: t["state"] as? String ?? "",
        active: t["active"] as? Bool ?? false,
        title: t["title"] as? String ?? "",
        subtitle: t["subtitle"] as? String ?? "",
        peer: t["peer"] as? String ?? "",
        progress: t["progress"] as? Double,
        mime: t["mime"] as? String ?? "",
        count: t["count"] as? Int ?? 0,
        size: t["size"] as? String ?? "",
        names: t["names"] as? [String] ?? [],
        paths: t["paths"] as? [String] ?? [],
        texts: (t["texts"] as? [[String: Any]] ?? []).map {
          SharedText(text: $0["text"] as? String ?? "", isUrl: $0["isUrl"] as? Bool ?? false)
        })
    }
    if newTransfers != transfers { transfers = newTransfers }
    if let d = s["send"] as? [String: Any] {
      let info = SendInfo(count: d["count"] as? Int ?? 0, title: d["title"] as? String ?? "",
                          detail: d["detail"] as? String ?? "", paths: d["paths"] as? [String] ?? [],
                          qr: d["qr"] as? String)
      if info != send { send = info }
    } else if send != nil {
      send = nil
    }
    updateDecision()
  }

  /// Shows an alert for the oldest request waiting for an answer, while the
  /// window is on screen. (When it isn't, a notification asks instead.)
  private func updateDecision() {
    if let current = decision, transfers.first(where: { $0.id == current.id })?.needsDecision != true {
      decision = nil
    }
    guard decision == nil, NativeServices.shared.window?.isVisible == true else { return }
    if let next = transfers.last(where: { $0.needsDecision && !askedAbout.contains($0.id) }) {
      askedAbout.insert(next.id)
      decision = next
    }
  }

  // Actions -------------------------------------------------------------------

  private func call(_ method: String, _ args: [String: Any] = [:], done: ((Any?) -> Void)? = nil) {
    channel.invokeMethod(method, arguments: args) { done?($0) }
  }

  func setVisible(_ v: Bool) { visible = v; call("setVisible", ["value": v]) }
  func setName(_ v: String) { call("setName", ["value": v]) }
  func setAutoAccept(_ v: Bool) { autoAccept = v; call("setAutoAccept", ["value": v]) }
  func setLaunchAtLogin(_ v: Bool) { call("setLaunchAtLogin", ["value": v]) }
  func chooseFolder() { call("chooseFolder") }
  func useDownloads() { call("useDownloads") }
  func accept(_ id: String) { call("accept", ["id": id]) }
  func decline(_ id: String) { call("decline", ["id": id]) }
  func cancel(_ id: String) { call("cancel", ["id": id]) }
  func remove(_ id: String) { call("remove", ["id": id]) }
  func clearFinished() { call("clearFinished") }
  func cancelSend() { send = nil; call("cancelSend") }
  func sendPending(to device: String) { call("sendPending", ["device": device]) }

  func reveal(_ t: TransferItem) {
    let urls = t.paths.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath() }
    if !urls.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(urls) }
  }

  func open(_ t: TransferItem) {
    if t.paths.count == 1 { NSWorkspace.shared.open(URL(fileURLWithPath: t.paths[0])) } else { reveal(t) }
  }

  private func pickFiles(_ done: @escaping ([URL]) -> Void) {
    let panel = NSOpenPanel()
    panel.canChooseFiles = true
    panel.canChooseDirectories = false
    panel.allowsMultipleSelection = true
    panel.prompt = "Choose"
    if let w = NativeServices.shared.window, w.isVisible {
      panel.beginSheetModal(for: w) { if $0 == .OK { done(panel.urls) } }
    } else {
      NSApp.activate()
      if panel.runModal() == .OK { done(panel.urls) }
    }
  }

  /// Toolbar / menu: choose files, then pick a device in the Send sheet.
  func chooseFilesToSend() {
    guard send == nil else { return }
    pickFiles { [weak self] urls in self?.prepareSend(urls) }
  }

  /// Files dropped on the window or chosen: open the Send sheet for them.
  func prepareSend(_ urls: [URL]) {
    guard !urls.isEmpty else { return }
    call("prepareSend", ["paths": urls.map(\.path)]) { [weak self] result in
      let r = result as? [String: Any]
      if (r?["count"] as? Int ?? 0) == 0 { self?.notice = "Folders can’t be sent. Compress the folder first, then send the .zip file." }
    }
  }

  /// Clicking a device: choose files and send them straight to it.
  func chooseFiles(for device: Device) {
    pickFiles { [weak self] urls in self?.send(urls, to: device) }
  }

  func send(_ urls: [URL], to device: Device) {
    guard !urls.isEmpty else { return }
    call("sendFiles", ["paths": urls.map(\.path), "device": device.id]) { [weak self] result in
      if result as? Bool != true { self?.notice = "Couldn’t send to \(device.name). Folders can’t be sent, and the device must still be nearby." }
    }
  }
}

// MARK: - Helpers

func qrCode(_ text: String) -> NSImage? {
  let filter = CIFilter.qrCodeGenerator()
  filter.message = Data(text.utf8)
  filter.correctionLevel = "M"
  guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 10, y: 10)) else { return nil }
  let rep = NSCIImageRep(ciImage: output)
  let image = NSImage(size: rep.size)
  image.addRepresentation(rep)
  return image
}

func loadFileURLs(_ providers: [NSItemProvider], _ done: @escaping ([URL]) -> Void) -> Bool {
  let group = DispatchGroup()
  var urls: [URL] = []
  let lock = NSLock()
  for p in providers where p.canLoadObject(ofClass: URL.self) {
    group.enter()
    _ = p.loadObject(ofClass: URL.self) { url, _ in
      if let url, url.isFileURL { lock.lock(); urls.append(url); lock.unlock() }
      group.leave()
    }
  }
  group.notify(queue: .main) { done(urls) }
  return !providers.isEmpty
}

/// A nearby device, AirDrop style: a round icon with the name below.
struct DeviceBubble: View {
  let device: Device
  var selected = false
  var size: CGFloat = 64
  @State private var targeted = false

  var body: some View {
    VStack(spacing: 6) {
      Image(systemName: device.symbol)
        .font(.system(size: size * 0.4))
        .foregroundStyle(.secondary)
        .frame(width: size, height: size)
        .background(Circle().fill(.quaternary))
        .overlay(Circle().strokeBorder(Color.accentColor, lineWidth: (selected || targeted) ? 3 : 0))
      Text(device.name)
        .font(.callout)
        .lineLimit(2)
        .multilineTextAlignment(.center)
        .frame(width: 96)
    }
    .contentShape(Rectangle())
    .accessibilityElement(children: .combine)
    .accessibilityAddTraits(.isButton)
  }
}

// MARK: - Main window

struct MainView: View {
  @ObservedObject var model: AppModel

  var body: some View {
    VStack(spacing: 0) {
      devicesArea
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      if !model.transfers.isEmpty {
        RecentList(model: model)
          .padding(.horizontal, 16)
          .padding(.bottom, 12)
      }
      Divider()
      footer
    }
    .frame(minWidth: 400, idealWidth: 440, minHeight: 420, idealHeight: 500)
    .onDrop(of: [.fileURL], isTargeted: nil) { providers in
      loadFileURLs(providers) { model.prepareSend($0) }
    }
    .sheet(isPresented: Binding(get: { model.send != nil }, set: { if !$0 { model.cancelSend() } })) {
      SendSheet(model: model)
    }
    .alert(item: $model.decision) { t in
      Alert(
        title: Text("\(t.peer) wants to send you \(itemsLabel(t))"),
        message: Text(([t.names.prefix(3).joined(separator: "\n")] + (t.size.isEmpty ? [] : [t.size])).joined(separator: "\n")),
        primaryButton: .default(Text("Accept")) { model.accept(t.id) },
        secondaryButton: .cancel(Text("Decline")) { model.decline(t.id) })
    }
    .alert(model.notice ?? "", isPresented: Binding(get: { model.notice != nil }, set: { if !$0 { model.notice = nil } })) {
      Button("OK") { model.notice = nil }
    }
  }

  private func itemsLabel(_ t: TransferItem) -> String {
    t.count == 1 ? (t.texts.isEmpty && t.mime != "text/plain" ? "a file" : "an item") : "\(t.count) items"
  }

  @ViewBuilder private var devicesArea: some View {
    if model.devices.isEmpty {
      VStack(spacing: 10) {
        ProgressView().controlSize(.small)
        Text("Looking for nearby devices…")
          .foregroundStyle(.secondary)
        Text("Phones appear here when Quick Share is open on them.")
          .font(.caption)
          .foregroundStyle(.tertiary)
          .multilineTextAlignment(.center)
      }
      .padding()
    } else {
      GeometryReader { geo in
        ScrollView {
          CenteredFlow(spacing: 12, lineSpacing: 20) {
            ForEach(model.devices) { d in
              DeviceDropTarget(device: d, model: model)
            }
          }
          .padding(24)
          .frame(width: geo.size.width)
          .frame(minHeight: geo.size.height)
        }
        .scrollBounceBehavior(.basedOnSize)
      }
    }
  }

  private var footer: some View {
    VStack(spacing: 6) {
      HStack(spacing: 6) {
        Text("Allow me to be discovered by:")
        Picker("Allow me to be discovered by:", selection: Binding(get: { model.visible }, set: { model.setVisible($0) })) {
          Text("Everyone").tag(true)
          Text("No One").tag(false)
        }
        .labelsHidden()
        .fixedSize()
      }
      Text(model.visible ? "Nearby Android devices see this Mac as “\(model.name)”." : "Android devices can’t see this Mac.")
        .font(.caption)
        .foregroundStyle(.secondary)
    }
    .padding(.vertical, 14)
    .frame(maxWidth: .infinity)
  }
}

/// Lays children out in rows, each row centered, like AirDrop's device grid.
struct CenteredFlow: Layout {
  var spacing: CGFloat = 8
  var lineSpacing: CGFloat = 8

  private func rows(_ sizes: [CGSize], width: CGFloat) -> [[Int]] {
    var rows: [[Int]] = [[]]
    var x: CGFloat = 0
    for (i, s) in sizes.enumerated() {
      if !rows[rows.count - 1].isEmpty, x + spacing + s.width > width {
        rows.append([])
        x = 0
      }
      x += (rows[rows.count - 1].isEmpty ? 0 : spacing) + s.width
      rows[rows.count - 1].append(i)
    }
    return rows
  }

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
    let width = proposal.width ?? sizes.reduce(0) { $0 + $1.width + spacing }
    let rs = rows(sizes, width: width)
    let height = rs.reduce(CGFloat(0)) { h, row in h + (row.map { sizes[$0].height }.max() ?? 0) } +
      lineSpacing * CGFloat(max(rs.count - 1, 0))
    return CGSize(width: width, height: height)
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
    var y = bounds.minY
    for row in rows(sizes, width: bounds.width) {
      let rowWidth = row.reduce(CGFloat(0)) { $0 + sizes[$1].width } + spacing * CGFloat(row.count - 1)
      let rowHeight = row.map { sizes[$0].height }.max() ?? 0
      var x = bounds.minX + (bounds.width - rowWidth) / 2
      for i in row {
        subviews[i].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(sizes[i]))
        x += sizes[i].width + spacing
      }
      y += rowHeight + lineSpacing
    }
  }
}

/// A device in the main window: click to choose files for it, or drop files on it.
struct DeviceDropTarget: View {
  let device: Device
  @ObservedObject var model: AppModel
  @State private var targeted = false

  var body: some View {
    Button { model.chooseFiles(for: device) } label: {
      DeviceBubble(device: device, selected: targeted)
    }
    .buttonStyle(.plain)
    .help("Click to choose files to send to \(device.name), or drop files here")
    .onDrop(of: [.fileURL], isTargeted: $targeted) { providers in
      loadFileURLs(providers) { model.send($0, to: device) }
    }
  }
}

struct RecentList: View {
  @ObservedObject var model: AppModel

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack {
        Text("Recent").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
        Spacer()
        if model.transfers.contains(where: \.finished) {
          Button("Clear") { model.clearFinished() }
            .buttonStyle(.borderless)
            .font(.subheadline)
        }
      }
      .padding(.horizontal, 4)
      ScrollView {
        VStack(spacing: 6) {
          ForEach(model.transfers) { t in
            TransferRow(transfer: t, model: model)
          }
        }
      }
      .frame(maxHeight: min(CGFloat(model.transfers.count) * 64, 200))
      .scrollBounceBehavior(.basedOnSize)
    }
  }
}

struct TransferRow: View {
  let transfer: TransferItem
  @ObservedObject var model: AppModel

  private var icon: some View {
    Group {
      if transfer.state == "completed", transfer.paths.count == 1 {
        Image(nsImage: NSWorkspace.shared.icon(forFile: transfer.paths[0]))
          .resizable()
      } else {
        Image(systemName: transfer.symbol)
          .font(.system(size: 15))
          .foregroundStyle(Color.accentColor)
          .frame(width: 32, height: 32)
          .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.accentColor.opacity(0.12)))
      }
    }
    .frame(width: 32, height: 32)
  }

  var body: some View {
    let t = transfer
    HStack(spacing: 10) {
      icon
      VStack(alignment: .leading, spacing: 2) {
        Text(t.title).lineLimit(1).truncationMode(.middle)
        Text(t.subtitle)
          .font(.caption)
          .foregroundStyle(t.failed ? AnyShapeStyle(Color.red) : AnyShapeStyle(.secondary))
          .lineLimit(1)
        if let p = t.progress {
          ProgressView(value: p).controlSize(.small)
        }
        ForEach(t.texts, id: \.self) { x in
          HStack {
            Text(x.text).font(.caption).lineLimit(2).textSelection(.enabled)
            Spacer()
            if x.isUrl, let url = URL(string: x.text.trimmingCharacters(in: .whitespacesAndNewlines)) {
              Button("Open") { NSWorkspace.shared.open(url) }.controlSize(.small)
            }
            Button("Copy") {
              NSPasteboard.general.clearContents()
              NSPasteboard.general.setString(x.text, forType: .string)
            }
            .controlSize(.small)
          }
        }
      }
      Spacer(minLength: 8)
      actions
    }
    .padding(10)
    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.quinary))
    .contentShape(Rectangle())
    .onTapGesture(count: 2) { if t.state == "completed", !t.paths.isEmpty { model.open(t) } }
    .contextMenu {
      if t.state == "completed", !t.paths.isEmpty {
        Button("Open") { model.open(t) }
        Button("Show in Finder") { model.reveal(t) }
      }
      if t.finished { Button("Remove") { model.remove(t.id) } }
      if t.active { Button("Cancel") { model.cancel(t.id) } }
    }
  }

  @ViewBuilder private var actions: some View {
    let t = transfer
    if t.needsDecision {
      Button("Decline") { model.decline(t.id) }.controlSize(.small)
      Button("Accept") { model.accept(t.id) }.controlSize(.small).buttonStyle(.borderedProminent)
    } else if t.active {
      if t.progress == nil { ProgressView().controlSize(.small) }
      Button { model.cancel(t.id) } label: { Image(systemName: "xmark.circle.fill") }
        .buttonStyle(.borderless)
        .foregroundStyle(.secondary)
        .help("Cancel")
        .accessibilityLabel("Cancel")
    } else if t.state == "completed", !t.paths.isEmpty {
      Button("Show in Finder") { model.reveal(t) }.controlSize(.small)
    } else if t.state == "completed" {
      Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).accessibilityLabel("Done")
    } else {
      Button { model.remove(t.id) } label: { Image(systemName: "xmark.circle.fill") }
        .buttonStyle(.borderless)
        .foregroundStyle(.tertiary)
        .help("Remove")
        .accessibilityLabel("Remove")
    }
  }
}

// MARK: - Send sheet

struct SendSheet: View {
  @ObservedObject var model: AppModel
  @State private var selected: String?

  private var fileIcon: NSImage {
    guard let info = model.send else { return NSWorkspace.shared.icon(for: .data) }
    if info.paths.count == 1 { return NSWorkspace.shared.icon(forFile: info.paths[0]) }
    return NSWorkspace.shared.icon(forFiles: info.paths) ?? NSWorkspace.shared.icon(for: .data)
  }

  var body: some View {
    let info = model.send
    VStack(spacing: 0) {
      HStack(spacing: 12) {
        Image(nsImage: fileIcon).resizable().frame(width: 44, height: 44)
        VStack(alignment: .leading, spacing: 2) {
          Text(info?.title ?? "").font(.headline).lineLimit(1).truncationMode(.middle)
          Text(info?.detail ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
        Spacer()
      }
      .padding(20)

      Divider()

      HStack(alignment: .top, spacing: 20) {
        Group {
          if model.devices.isEmpty {
            VStack(spacing: 8) {
              ProgressView().controlSize(.small)
              Text("Looking for devices…").font(.callout).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, minHeight: 100)
          } else {
            ScrollView(.horizontal) {
              HStack(spacing: 8) {
                ForEach(model.devices) { d in
                  DeviceBubble(device: d, selected: selected == d.id)
                    .onTapGesture { selected = d.id }
                    .simultaneousGesture(TapGesture(count: 2).onEnded { model.sendPending(to: d.id) })
                }
              }
              .containerRelativeFrame(.horizontal, alignment: .center)
            }
            .scrollIndicators(.never)
          }
        }
        .frame(maxWidth: .infinity)

        if let qr = info?.qr, let image = qrCode(qr) {
          Divider().frame(height: 110)
          VStack(spacing: 6) {
            Image(nsImage: image)
              .interpolation(.none)
              .resizable()
              .frame(width: 88, height: 88)
              .padding(6)
              .background(Color.white, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
              .accessibilityLabel("Quick Share code")
            Text("Not listed? Scan\nwith the phone")
              .font(.caption)
              .foregroundStyle(.secondary)
              .multilineTextAlignment(.center)
          }
        }
      }
      .padding(20)

      HStack {
        Spacer()
        Button("Cancel", role: .cancel) { model.cancelSend() }
          .keyboardShortcut(.cancelAction)
        Button("Send") { if let s = selected { model.sendPending(to: s) } }
          .keyboardShortcut(.defaultAction)
          .disabled(selected == nil || !model.devices.contains { $0.id == selected })
      }
      .padding([.horizontal, .bottom], 20)
    }
    .frame(width: 460)
    .onAppear { if model.devices.count == 1 { selected = model.devices[0].id } }
    .onChange(of: model.devices) { _, devices in
      if selected == nil, devices.count == 1 { selected = devices[0].id }
    }
  }
}

// MARK: - Settings

struct SettingsView: View {
  @ObservedObject var model: AppModel
  @State private var name = ""

  var body: some View {
    Form {
      TextField("Name", text: $name)
        .onSubmit { model.setName(name) }
      LabeledContent("Save received files to") {
        HStack {
          Text(model.folderName).foregroundStyle(.secondary)
          Button("Change…") { model.chooseFolder() }
          if model.usesCustomFolder {
            Button("Use Downloads") { model.useDownloads() }
          }
        }
      }
      Toggle("Accept files automatically", isOn: Binding(get: { model.autoAccept }, set: { model.setAutoAccept($0) }))
      Toggle("Open at login", isOn: Binding(get: { model.launchAtLogin }, set: { model.setLaunchAtLogin($0) }))
    }
    .formStyle(.grouped)
    .frame(width: 440)
    .fixedSize(horizontal: false, vertical: true)
    .onAppear { name = model.name }
    .onDisappear { if name != model.name { model.setName(name) } }
  }
}

final class SettingsWindowController {
  static let shared = SettingsWindowController()
  private var window: NSWindow?

  func show() {
    if window == nil {
      let host = NSHostingController(rootView: SettingsView(model: QuickDropCore.shared.model))
      host.sizingOptions = .preferredContentSize
      let w = NSWindow(contentViewController: host)
      w.title = "Settings"
      w.styleMask = [.titled, .closable]
      w.isReleasedWhenClosed = false
      w.center()
      window = w
    }
    NSApp.activate()
    window?.makeKeyAndOrderFront(nil)
  }
}

// MARK: - Menu bar progress row

enum StatusProgressRow {
  static func make(title: String, detail: String, incoming: Bool, progress: Double) -> NSView {
    let view = NSHostingView(rootView:
      HStack(alignment: .top, spacing: 8) {
        Image(systemName: incoming ? "arrow.down.circle" : "arrow.up.circle").font(.system(size: 14))
        VStack(alignment: .leading, spacing: 2) {
          Text(title).font(.system(size: 13)).lineLimit(1)
          Text(detail).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
          ProgressView(value: progress).controlSize(.small)
        }
      }
      .padding(.leading, 24).padding(.trailing, 14).padding(.vertical, 4)
      .frame(width: 280, alignment: .leading))
    view.frame = NSRect(x: 0, y: 0, width: 280, height: 56)
    return view
  }
}

// MARK: - Main menu

enum MainMenu {
  static func build(target: AnyObject) -> NSMenu {
    let main = NSMenu()
    let app = NSMenu(title: "Quick Drop")
    app.addItem(withTitle: "About Quick Drop", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
    app.addItem(.separator())
    let settings = app.addItem(withTitle: "Settings…", action: #selector(MainWindowActions.showSettings), keyEquivalent: ",")
    settings.target = target
    app.addItem(.separator())
    let services = NSMenu(title: "Services")
    app.addItem(withTitle: "Services", action: nil, keyEquivalent: "").submenu = services
    NSApp.servicesMenu = services
    app.addItem(.separator())
    app.addItem(withTitle: "Hide Quick Drop", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
    let others = app.addItem(withTitle: "Hide Others", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
    others.keyEquivalentModifierMask = [.command, .option]
    app.addItem(withTitle: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
    app.addItem(.separator())
    app.addItem(withTitle: "Quit Quick Drop", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    main.addItem(withTitle: "Quick Drop", action: nil, keyEquivalent: "").submenu = app

    let file = NSMenu(title: "File")
    let send = file.addItem(withTitle: "Send Files…", action: #selector(MainWindowActions.sendFiles), keyEquivalent: "o")
    send.target = target
    file.addItem(.separator())
    file.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
    main.addItem(withTitle: "File", action: nil, keyEquivalent: "").submenu = file

    let edit = NSMenu(title: "Edit")
    edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
    let redo = edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
    redo.keyEquivalentModifierMask = [.command, .shift]
    edit.addItem(.separator())
    edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
    edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
    edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
    edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
    main.addItem(withTitle: "Edit", action: nil, keyEquivalent: "").submenu = edit

    let window = NSMenu(title: "Window")
    window.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
    window.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
    window.addItem(.separator())
    window.addItem(withTitle: "Bring All to Front", action: #selector(NSApplication.arrangeInFront(_:)), keyEquivalent: "")
    main.addItem(withTitle: "Window", action: nil, keyEquivalent: "").submenu = window
    NSApp.windowsMenu = window
    return main
  }
}

@objc protocol MainWindowActions {
  func showSettings()
  func sendFiles()
}

// MARK: - Debug snapshots

#if DEBUG
/// Debug builds only: on the distributed notification "QuickDropSnapshot",
/// render each visible window (including sheets) to PNG in the app's temp
/// folder, so the UI can be checked without screen-recording permission.
enum DebugSnapshots {
  static func install() {
    DistributedNotificationCenter.default().addObserver(forName: Notification.Name("QuickDropSnapshot"),
                                                        object: nil, queue: .main) { note in
      let tag = (note.object as? String) ?? "snap"
      if tag == "acceptAll" {
        let model = QuickDropCore.shared.model
        model.decision = nil
        for t in model.transfers where t.needsDecision { model.accept(t.id) }
        return
      }
      var index = 0
      for w in NSApp.windows where w.isVisible {
        guard let frameView = w.contentView?.superview ?? w.contentView else { continue }
        guard let rep = frameView.bitmapImageRepForCachingDisplay(in: frameView.bounds) else { continue }
        frameView.cacheDisplay(in: frameView.bounds, to: rep)
        let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("\(tag)-\(index).png")
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
        index += 1
      }
    }
  }
}
#endif
