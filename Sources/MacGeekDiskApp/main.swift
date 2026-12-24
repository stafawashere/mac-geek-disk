import AppKit
import MacGeekDisk

final class AppDelegate: NSObject, NSApplicationDelegate {
   static let shared = AppDelegate()
   private var browsers: [Browser] = []

   func applicationDidFinishLaunching(_ notification: Notification) {
      NSApp.mainMenu = Menus.main()
      #if DEBUG
      let environment = ProcessInfo.processInfo.environment
      if let folder = environment["MAC_GEEK_DISK_PICTURES"] {
         Snapshot.run(into: folder, showing: environment["MAC_GEEK_DISK_FOLDER"] ?? NSHomeDirectory())
         return
      }
      if let folder = environment["MAC_GEEK_DISK_EXERCISE"] {
         Exercise.run(in: folder)
         return
      }
      #endif

      if browsers.isEmpty { openWindow(at: startPlace, mode: startMode) }
      if !staysBehind { NSApp.activate() }
   }

   private func argument(_ name: String) -> String? {
      let words = CommandLine.arguments
      guard let place = words.firstIndex(of: name), place + 1 < words.count else { return nil }
      return words[place + 1]
   }

   private let staysBehind = CommandLine.arguments.contains("--behind")
   private var startPlace: Place { .folder(argument("--folder") ?? NSHomeDirectory()) }

   private var startMode: ViewMode {
      ViewMode.allCases.first { "\($0)" == argument("--view") } ?? .icons
   }

   @discardableResult
   func openWindow(at place: Place, mode: ViewMode = .icons, beside other: Browser? = nil, asTab: Bool = false) -> Browser {
      let browser = Browser(place: place, mode: other?.mode ?? mode)
      browsers.append(browser)
      guard let window = browser.window else { return browser }

      if asTab, let host = other?.window {
         host.addTabbedWindow(window, ordered: .above)
      } else {
         window.tabbingMode = .disallowed
         if let host = other?.window { window.setFrameOrigin(NSPoint(x: host.frame.minX + 24, y: host.frame.minY - 24)) }
         else { window.center() }
      }

      if staysBehind { window.orderBack(nil) } else { window.makeKeyAndOrderFront(nil) }
      window.tabbingMode = .preferred
      return browser
   }

   func forget(_ browser: Browser) { browsers.removeAll { $0 === browser } }

   private var front: Browser? { NSApp.keyWindow?.windowController as? Browser ?? NSApp.mainWindow?.windowController as? Browser }

   @objc func newWindow(_ sender: Any?) { openWindow(at: .folder(NSHomeDirectory()), beside: front) }
   @objc func newTab(_ sender: Any?) { openWindow(at: front?.place ?? .folder(NSHomeDirectory()), beside: front, asTab: true) }
   @objc func newWindowForTab(_ sender: Any?) { newTab(sender) }

   @objc func goToPlace(_ sender: NSMenuItem) {
      guard let path = sender.representedObject as? String else { return }
      if let front { front.go(to: .folder(path)) } else { openWindow(at: .folder(path)) }
   }

   @objc func goToFolder(_ sender: Any?) {
      let alert = NSAlert()
      alert.messageText = "Go to the folder:"
      alert.addButton(withTitle: "Go")
      alert.addButton(withTitle: "Cancel")
      let field = NSTextField(string: front?.place.folder ?? "~/")
      field.frame = NSRect(x: 0, y: 0, width: 300, height: 24)
      alert.accessoryView = field
      alert.window.initialFirstResponder = field
      let browser = front
      guard alert.runModal() == .alertFirstButtonReturn else { return }

      let path = URL(fileURLWithPath: (field.stringValue as NSString).expandingTildeInPath).standardizedFileURL.path
      if let browser { browser.go(to: .folder(path)) } else { openWindow(at: .folder(path)) }
   }

   func applicationShouldHandleReopen(_ app: NSApplication, hasVisibleWindows: Bool) -> Bool {
      if !hasVisibleWindows { openWindow(at: .folder(NSHomeDirectory())) }
      return true
   }

   func application(_ application: NSApplication, open urls: [URL]) {
      for url in urls {
         if url.isFileURL {
            if url.hasDirectoryPath { openWindow(at: .folder(url.path)) }
         } else if let plan = plan(in: url) {
            openWindow(at: .folder(plan.root), mode: .map).start(plan)
            NSApp.activate()
         } else if let (folder, mode) = request(in: url) {
            openWindow(at: .folder(folder), mode: mode)
            NSApp.activate()
         }
      }
   }

   /// The steps are only drawn. Carrying them out takes the Apply button and its question.
   private func plan(in url: URL) -> Plan? {
      let parts = URLComponents(url: url, resolvingAgainstBaseURL: false)
      guard parts?.host == "plan", let text = parts?.queryItems?.first(where: { $0.name == "steps" })?.value else { return nil }
      return try? JSONDecoder().decode(Plan.self, from: Data(text.utf8))
   }

   private func request(in url: URL) -> (folder: String, mode: ViewMode)? {
      let parts = URLComponents(url: url, resolvingAgainstBaseURL: false)
      guard let mode = ViewMode.allCases.first(where: { "\($0)" == parts?.host }),
            let folder = parts?.queryItems?.first(where: { $0.name == "folder" })?.value else { return nil }

      var isFolder: ObjCBool = false
      let isThere = FileManager.default.fileExists(atPath: folder, isDirectory: &isFolder)
      return isThere && isFolder.boolValue ? (folder, mode) : nil
   }

   func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }
}

let app = NSApplication.shared
app.setActivationPolicy(ProcessInfo.processInfo.environment["MAC_GEEK_DISK_PICTURES"] == nil ? .regular : .prohibited)
app.delegate = AppDelegate.shared
app.run()
