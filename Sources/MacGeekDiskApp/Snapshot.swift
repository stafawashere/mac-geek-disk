#if DEBUG
import AppKit

/// Saves a picture of every view without showing a window or taking the keyboard.
enum Snapshot {
   private static var kept: [Browser] = []

   static func run(into folder: String, showing path: String) {
      Task {
         try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)

         for look in [NSAppearance.Name.aqua, .darkAqua] {
            NSApp.appearance = NSAppearance(named: look)
            for mode in ViewMode.allCases {
               let browser = Browser(place: .folder(path), mode: mode)
               kept.append(browser)
               try? await Task.sleep(for: .milliseconds(1200))
               let first = browser.items.first { $0.isBrowsable } ?? browser.items.first
               if let first, mode != .map { browser.reveal([first.path]) }
               try? await Task.sleep(for: .milliseconds(500))
               save(browser, to: "\(folder)/\(mode)-\(look == .aqua ? "light" : "dark").png")
            }
         }
         exit(0)
      }
   }

   private static func save(_ browser: Browser, to file: String) {
      guard let view = browser.window?.contentView?.superview else { return }
      view.layoutSubtreeIfNeeded()
      guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
      view.cacheDisplay(in: view.bounds, to: bitmap)
      try? bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: file))
   }
}
#endif
