import AppKit
import MacGeekDisk
import MacGeekDiskUI

final class BrowserToolbar: NSObject, NSToolbarDelegate, NSSearchFieldDelegate, NSSharingServicePickerToolbarItemDelegate {
   private weak var browser: Browser?
   private var steps: NSToolbarItemGroup?
   private var modes: NSToolbarItemGroup?
   private var planItem: NSToolbarItem?

   private static let stepsID = NSToolbarItem.Identifier("steps")
   private static let modesID = NSToolbarItem.Identifier("modes")
   private static let sortID = NSToolbarItem.Identifier("sort")
   private static let planID = NSToolbarItem.Identifier("plan")
   private static let shareID = NSToolbarItem.Identifier("share")
   private static let searchID = NSToolbarItem.Identifier("search")

   func attach(to browser: Browser, window: NSWindow) {
      self.browser = browser
      let toolbar = NSToolbar(identifier: "browser")
      toolbar.delegate = self
      toolbar.displayMode = .iconOnly
      toolbar.allowsUserCustomization = true
      window.toolbar = toolbar
   }

   func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
      [
         .toggleSidebar, .sidebarTrackingSeparator, Self.stepsID, .flexibleSpace, Self.modesID, Self.sortID, .space,
         Self.planID, Self.shareID, Self.searchID,
      ]
   }

   func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
      toolbarDefaultItemIdentifiers(toolbar)
   }

   func toolbar(
      _ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool
   ) -> NSToolbarItem? {
      let image = { (name: String, title: String) in
         NSImage(systemSymbolName: name, accessibilityDescription: title) ?? NSImage()
      }

      switch identifier {
      case Self.stepsID:
         let group = NSToolbarItemGroup(
            itemIdentifier: identifier, images: [image("chevron.left", "Back"), image("chevron.right", "Forward")],
            selectionMode: .momentary, labels: ["Back", "Forward"], target: self, action: #selector(stepped))
         group.isNavigational = true
         group.label = "Back/Forward"
         steps = group
         return group

      case Self.modesID:
         let group = NSToolbarItemGroup(
            itemIdentifier: identifier, images: ViewMode.allCases.map { image($0.symbol, $0.title) },
            selectionMode: .selectOne, labels: ViewMode.allCases.map(\.title), target: self, action: #selector(modeChosen))
         group.label = "View"
         group.selectedIndex = browser?.mode.rawValue ?? 0
         modes = group
         return group

      case Self.sortID:
         let item = NSMenuToolbarItem(itemIdentifier: identifier)
         item.image = image("arrow.up.arrow.down", "Sort")
         item.label = "Sort"
         if let browser { item.menu = Menus.sortMenu(target: browser) }
         return item

      case Self.planID:
         let item = NSToolbarItem(itemIdentifier: identifier)
         item.image = image("pencil.and.outline", "Plan")
         item.label = "Plan"
         item.toolTip = "Plan a new layout for this folder without changing it"
         item.target = browser
         item.action = #selector(Browser.togglePlan)
         planItem = item
         return item

      case Self.shareID:
         let item = NSSharingServicePickerToolbarItem(itemIdentifier: identifier)
         item.delegate = self
         return item

      case Self.searchID:
         let item = NSSearchToolbarItem(itemIdentifier: identifier)
         item.searchField.delegate = self
         item.searchField.target = self
         item.searchField.action = #selector(searched)
         item.searchField.sendsSearchStringImmediately = false
         return item

      default: return nil
      }
   }

   func update() {
      guard let browser else { return }
      modes?.selectedIndex = browser.mode.rawValue
      steps?.subitems.first?.isEnabled = browser.canGoBack
      steps?.subitems.last?.isEnabled = browser.canGoForward
      planItem?.style = browser.plan == nil ? .plain : .prominent
   }

   @objc private func stepped(_ group: NSToolbarItemGroup) {
      if group.selectedIndex == 0 { browser?.goBack(nil) } else { browser?.goForward(nil) }
   }

   @objc private func modeChosen(_ group: NSToolbarItemGroup) {
      if let mode = ViewMode(rawValue: group.selectedIndex) { browser?.setMode(mode) }
   }

   @objc private func searched(_ field: NSSearchField) {
      let text = field.stringValue.trimmingCharacters(in: .whitespaces)
      guard let browser else { return }

      if text.isEmpty {
         if case .search = browser.place { browser.goBack(nil) }
         return
      }

      var folder = browser.place.folder
      if case .search(_, let earlier) = browser.place { folder = earlier }
      browser.go(to: .search(text, in: folder))
   }

   func items(for picker: NSSharingServicePickerToolbarItem) -> [Any] { browser?.selectedItems.map(\.diskURL) ?? [] }
}

enum Menus {
   static func sortMenu(target: Browser) -> NSMenu {
      let menu = NSMenu()
      for (index, key) in SortKey.allCases.enumerated() {
         let entry = NSMenuItem(title: key.title, action: #selector(Browser.chooseSort), keyEquivalent: "")
         entry.tag = index
         entry.target = target
         menu.addItem(entry)
      }
      return menu
   }

   static func main() -> NSMenu {
      let bar = NSMenu()
      let app = add("Mac Geek Disk", to: bar)
      item("About Mac Geek Disk", #selector(NSApplication.orderFrontStandardAboutPanel(_:)), "", app)
      app.addItem(.separator())
      item("Hide Mac Geek Disk", #selector(NSApplication.hide(_:)), "h", app)
      item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", app, [.command, .option])
      app.addItem(.separator())
      item("Quit Mac Geek Disk", #selector(NSApplication.terminate(_:)), "q", app)

      let file = add("File", to: bar)
      item("New Window", #selector(AppDelegate.newWindow), "n", file)
      item("New Folder", #selector(Browser.newFolder), "n", file, [.command, .shift])
      item("New Tab", #selector(AppDelegate.newTab), "t", file)
      item("Open", #selector(Browser.openSelection), "o", file)
      item("Close Window", #selector(NSWindow.performClose(_:)), "w", file)
      file.addItem(.separator())
      item("Get Info", #selector(Browser.getInfo), "i", file)
      item("Rename", #selector(Browser.renameFromMenu), "", file)
      item("Duplicate", #selector(Browser.duplicate), "d", file)
      item("Make Alias", #selector(Browser.makeAlias), "a", file, [.command, .control])
      item("Quick Look", #selector(Browser.togglePreview), "y", file)
      item("Show in Finder", #selector(Browser.showInFinder), "r", file)
      file.addItem(.separator())
      item("Move to Trash", #selector(Browser.moveToTrash), "\u{8}", file)
      file.addItem(.separator())
      item("Plan Changes to This Folder", #selector(Browser.togglePlan), "p", file, [.command, .option])
      item("Open Plan...", #selector(Browser.openPlan), "", file)

      let edit = add("Edit", to: bar)
      item("Undo", #selector(Browser.undo(_:)), "z", edit)
      item("Redo", #selector(Browser.redo(_:)), "z", edit, [.command, .shift])
      edit.addItem(.separator())
      item("Copy", #selector(NSText.copy(_:)), "c", edit)
      item("Copy Path", #selector(Browser.copyPath), "c", edit, [.command, .option])
      item("Paste Item", #selector(NSText.paste(_:)), "v", edit)
      item("Move Item Here", #selector(Browser.pasteMoving), "v", edit, [.command, .option])
      item("Select All", #selector(NSText.selectAll(_:)), "a", edit)

      let view = add("View", to: bar)
      for mode in ViewMode.allCases {
         item(mode == .map ? "as Disk Map" : "as \(mode.title)", #selector(Browser.chooseMode), "\(mode.rawValue + 1)", view).tag = mode.rawValue
      }
      view.addItem(.separator())
      let sorting = add("Sort By", to: view)
      for (index, key) in SortKey.allCases.enumerated() { item(key.title, #selector(Browser.chooseSort), "", sorting).tag = index }
      view.addItem(.separator())
      item("Show Sidebar", #selector(NSSplitViewController.toggleSidebar(_:)), "s", view, [.command, .control])
      item("Show Preview", #selector(Browser.togglePreviewPane), "p", view, [.command, .shift])
      item("Show Hidden Files", #selector(Browser.toggleHidden), ".", view, [.command, .shift])

      let go = add("Go", to: bar)
      item("Back", #selector(Browser.goBack), "[", go)
      item("Forward", #selector(Browser.goForward), "]", go)
      item("Enclosing Folder", #selector(Browser.goUp), String(UnicodeScalar(NSUpArrowFunctionKey)!), go)
      item("Open Selection", #selector(Browser.openSelection), String(UnicodeScalar(NSDownArrowFunctionKey)!), go)
      go.addItem(.separator())
      let home = NSHomeDirectory()
      let places = [
         ("Documents", home + "/Documents", "o"), ("Desktop", home + "/Desktop", "d"), ("Downloads", home + "/Downloads", "l"),
         ("Home", home, "h"), ("Computer", "/", "c"), ("Applications", "/Applications", "a"), ("Utilities", "/Applications/Utilities", "u"),
      ]
      for (title, path, key) in places {
         let modifiers: NSEvent.ModifierFlags = key == "l" ? [.command, .option] : [.command, .shift]
         item(title, #selector(AppDelegate.goToPlace), key, go, modifiers).representedObject = path
      }
      go.addItem(.separator())
      item("Go to Folder...", #selector(AppDelegate.goToFolder), "g", go, [.command, .shift])

      let window = add("Window", to: bar)
      item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m", window)
      item("Zoom", #selector(NSWindow.performZoom(_:)), "", window)
      NSApp.windowsMenu = window
      return bar
   }

   private static func add(_ title: String, to menu: NSMenu) -> NSMenu {
      let holder = NSMenuItem(title: title, action: nil, keyEquivalent: "")
      let made = NSMenu(title: title)
      holder.submenu = made
      menu.addItem(holder)
      return made
   }

   @discardableResult
   private static func item(
      _ title: String, _ action: Selector, _ key: String, _ menu: NSMenu, _ modifiers: NSEvent.ModifierFlags = .command
   ) -> NSMenuItem {
      let entry = NSMenuItem(title: title, action: action, keyEquivalent: key)
      entry.keyEquivalentModifierMask = modifiers
      menu.addItem(entry)
      return entry
   }
}

/// Finder's Get Info window.
final class InfoWindow {
   private static var open: [String: NSWindow] = [:]

   static func show(_ item: FileItem) {
      if let known = open[item.path], known.isVisible {
         known.makeKeyAndOrderFront(nil)
         return
      }

      let icon = NSImageView(image: Icons.icon(for: item))
      let title = NSTextField(labelWithString: item.name)
      title.font = .systemFont(ofSize: 13, weight: .semibold)
      title.lineBreakMode = .byTruncatingMiddle
      let size = NSTextField(labelWithString: item.size.map(SizeText.short) ?? "Calculating")
      let grid = NSGridView()
      grid.rowSpacing = 6
      grid.columnSpacing = 8
      grid.addColumn(with: [])
      grid.addColumn(with: [])
      grid.column(at: 0).xPlacement = .trailing

      let isLocked = (try? item.diskURL.resourceValues(forKeys: [.isUserImmutableKey]).isUserImmutable) ?? false
      let where_ = (item.path as NSString).deletingLastPathComponent
      let rows: [(String, NSTextField)] = [
         ("Kind:", NSTextField(labelWithString: item.kind)), ("Size:", size), ("Where:", NSTextField(labelWithString: where_)),
         ("Created:", NSTextField(labelWithString: Dates.text(item.created))),
         ("Modified:", NSTextField(labelWithString: Dates.text(item.modified))),
         ("Tags:", NSTextField(labelWithString: item.tags.isEmpty ? "--" : item.tags.joined(separator: ", "))),
         ("Locked:", NSTextField(labelWithString: isLocked ? "Yes" : "No")),
      ]
      for (label, value) in rows {
         let name = NSTextField(labelWithString: label)
         name.textColor = .secondaryLabelColor
         for part in [name, value] { part.font = .systemFont(ofSize: 11) }
         value.lineBreakMode = .byTruncatingMiddle
         value.isSelectable = true
         value.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
         grid.addRow(with: [name, value])
      }

      let heading = NSStackView(views: [icon, title])
      heading.spacing = 10
      let stack = NSStackView(views: [heading, grid])
      stack.orientation = .vertical
      stack.alignment = .leading
      stack.spacing = 14
      stack.edgeInsets = NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
      NSLayoutConstraint.activate([
         icon.widthAnchor.constraint(equalToConstant: 32), icon.heightAnchor.constraint(equalToConstant: 32),
         stack.widthAnchor.constraint(equalToConstant: 300),
      ])

      let window = NSPanel(contentRect: .zero, styleMask: [.titled, .closable, .utilityWindow], backing: .buffered, defer: false)
      window.title = "\(item.name) Info"
      window.contentView = stack
      window.setContentSize(stack.fittingSize)
      window.isReleasedWhenClosed = false
      window.hidesOnDeactivate = false
      window.center()
      window.makeKeyAndOrderFront(nil)
      open[item.path] = window

      if !item.isFolder { return }
      Task {
         let tree = try? await DiskTree.scanInBackground(item.diskPath)
         size.stringValue = tree.map { "\(SizeText.short($0.size(of: $0.root))) for \($0.fileCount(of: $0.root).formatted()) items" } ?? "--"
      }
   }
}
