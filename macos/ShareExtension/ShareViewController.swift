import Cocoa
import UniformTypeIdentifiers

/// "Quick Drop" in the system Share menu. It has no UI of its own: it hands
/// the shared files to Quick Drop (like Open With, which also gives the
/// sandboxed app access to them), Quick Drop shows its Send sheet, and the
/// extension finishes.
final class ShareViewController: NSViewController {
  override func loadView() {
    view = NSView(frame: NSRect(x: 0, y: 0, width: 1, height: 1))
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    collectFiles { [weak self] urls in
      self?.handOff(urls)
    }
  }

  private func collectFiles(_ done: @escaping ([URL]) -> Void) {
    let items = extensionContext?.inputItems as? [NSExtensionItem] ?? []
    let providers = items.flatMap { $0.attachments ?? [] }
    let group = DispatchGroup()
    let lock = NSLock()
    var urls: [URL] = []

    func add(_ url: URL?) {
      guard let url else { return }
      lock.lock(); urls.append(url); lock.unlock()
    }

    for provider in providers {
      group.enter()
      if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
        provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier) { item, _ in
          if let data = item as? Data { add(URL(dataRepresentation: data, relativeTo: nil)) }
          else if let url = item as? URL { add(url) }
          group.leave()
        }
      } else if let type = provider.registeredTypeIdentifiers.first(where: {
        UTType($0)?.conforms(to: .data) == true
      }) {
        // Data without a file (for example an image from an app): keep a copy.
        provider.loadFileRepresentation(forTypeIdentifier: type) { url, _ in
          if let url {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let name = provider.suggestedName.map { name -> String in
              (name as NSString).pathExtension.isEmpty
                ? name + "." + (url.pathExtension.isEmpty ? (UTType(type)?.preferredFilenameExtension ?? "") : url.pathExtension)
                : name
            } ?? url.lastPathComponent
            let copy = dir.appendingPathComponent(name)
            if (try? FileManager.default.copyItem(at: url, to: copy)) != nil { add(copy) }
          }
          group.leave()
        }
      } else {
        group.leave()
      }
    }
    group.notify(queue: .main) { done(urls.filter(\.isFileURL)) }
  }

  private func handOff(_ urls: [URL]) {
    // This extension lives in Quick Drop.app/Contents/PlugIns/.
    let app = Bundle.main.bundleURL
      .deletingLastPathComponent()   // PlugIns
      .deletingLastPathComponent()   // Contents
      .deletingLastPathComponent()   // Quick Drop.app
    guard !urls.isEmpty else {
      extensionContext?.cancelRequest(withError: NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError))
      return
    }
    let config = NSWorkspace.OpenConfiguration()
    config.activates = true
    NSWorkspace.shared.open(urls, withApplicationAt: app, configuration: config) { [weak self] _, _ in
      DispatchQueue.main.async {
        self?.extensionContext?.completeRequest(returningItems: nil)
      }
    }
  }
}
