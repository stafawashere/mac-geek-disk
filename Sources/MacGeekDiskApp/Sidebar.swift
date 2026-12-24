import AppKit

private final class SidebarSection: NSObject {
   let title: String
   let entries: [SidebarEntry]

   init(_ title: String, _ entries: [SidebarEntry]) {
      self.title = title
      self.entries = entries
   }
}

private final class SidebarEntry: NSObject {
   let title: String
   let image: NSImage?
   let place: Place
   let canEject: Bool

   init(_ title: String, symbol: String, place: Place, canEject: Bool = false) {
      self.title = title
      self.place = place
      self.canEject = canEject
      image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
   }

   init(tag: String, color: NSColor) {
      title = tag
      place = .tag(tag)
      canEject = false
      image = Tags.dot(color)
   }
}

final class SidebarViewController: NSViewController, NSOutlineViewDataSource, NSOutlineViewDelegate {
   private weak var browser: Browser?
   private let outline = NSOutlineView()
   private var sections: [SidebarSection] = []
   private var isUpdating = false

   init(browser: Browser) {
      self.browser = browser
      super.init(nibName: nil, bundle: nil)
   }

   required init?(coder: NSCoder) { nil }

   override func loadView() {
      let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("place"))
      outline.addTableColumn(column)
      outline.outlineTableColumn = column
      outline.headerView = nil
      outline.style = .sourceList
      outline.rowSizeStyle = .default
      outline.floatsGroupRows = false
      outline.indentationPerLevel = 0
      outline.dataSource = self
      outline.delegate = self
      outline.registerForDraggedTypes([.fileURL])
      outline.setAccessibilityLabel("Sidebar")

      let scroll = NSScrollView()
      scroll.documentView = outline
      scroll.hasVerticalScroller = true
      scroll.drawsBackground = false
      view = scroll

      for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification, NSWorkspace.didRenameVolumeNotification] {
         NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(reload), name: name, object: nil)
      }
      reload()
   }

   @objc private func reload() {
      let home = NSHomeDirectory()
      let userFolder = { (name: String, symbol: String) in
         SidebarEntry(name, symbol: symbol, place: .folder(home + "/" + name))
      }
      var favorites = [
         SidebarEntry("Recents", symbol: "clock", place: .recents),
         SidebarEntry("Applications", symbol: "app.badge.checkmark", place: .folder("/Applications")),
         userFolder("Desktop", "menubar.dock.rectangle"), userFolder("Documents", "doc"),
         userFolder("Downloads", "arrow.down.circle"), userFolder("Pictures", "photo"),
      ]
      favorites.append(SidebarEntry((home as NSString).lastPathComponent, symbol: "house", place: .folder(home)))

      let keys: [URLResourceKey] = [.volumeLocalizedNameKey, .volumeIsEjectableKey, .volumeIsRemovableKey, .volumeIsInternalKey]
      let volumes = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: .skipHiddenVolumes) ?? []
      var locations = volumes.map { url in
         let values = try? url.resourceValues(forKeys: Set(keys))
         let isExternal = values?.volumeIsInternal != true && url.path != "/"
         return SidebarEntry(
            values?.volumeLocalizedName ?? url.lastPathComponent, symbol: isExternal ? "externaldrive" : "internaldrive",
            place: .folder(url.path), canEject: isExternal)
      }
      locations.append(SidebarEntry("Trash", symbol: "trash", place: .folder(home + "/.Trash")))

      let cloud = home + "/Library/Mobile Documents/com~apple~CloudDocs"
      sections = [SidebarSection("Favorites", favorites)]
      if access(cloud, F_OK) == 0 {
         sections.append(SidebarSection("iCloud", [SidebarEntry("iCloud Drive", symbol: "icloud", place: .folder(cloud))]))
      }
      sections.append(SidebarSection("Locations", locations))
      sections.append(SidebarSection("Tags", Tags.standard.map { SidebarEntry(tag: $0.name, color: $0.color) }))

      outline.reloadData()
      outline.expandItem(nil, expandChildren: true)
      if let place = browser?.place { mark(place) }
   }

   func mark(_ place: Place) {
      let row = (0..<outline.numberOfRows).first { (outline.item(atRow: $0) as? SidebarEntry)?.place == place }
      isUpdating = true
      if let row { outline.selectRowIndexes([row], byExtendingSelection: false) } else { outline.deselectAll(nil) }
      isUpdating = false
   }

   func outlineView(_ view: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
      (item as? SidebarSection)?.entries.count ?? (item == nil ? sections.count : 0)
   }

   func outlineView(_ view: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
      (item as? SidebarSection)?.entries[index] ?? sections[index]
   }

   func outlineView(_ view: NSOutlineView, isItemExpandable item: Any) -> Bool { item is SidebarSection }
   func outlineView(_ view: NSOutlineView, isGroupItem item: Any) -> Bool { item is SidebarSection }
   func outlineView(_ view: NSOutlineView, shouldSelectItem item: Any) -> Bool { item is SidebarEntry }

   func outlineView(_ view: NSOutlineView, viewFor column: NSTableColumn?, item: Any) -> NSView? {
      let cell = NSTableCellView()
      let field = NSTextField(labelWithString: (item as? SidebarSection)?.title ?? (item as? SidebarEntry)?.title ?? "")
      field.lineBreakMode = .byTruncatingTail
      field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
      field.translatesAutoresizingMaskIntoConstraints = false
      cell.addSubview(field)
      cell.textField = field
      field.centerYAnchor.constraint(equalTo: cell.centerYAnchor).isActive = true

      guard let entry = item as? SidebarEntry else {
         field.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2).isActive = true
         return cell
      }

      let icon = NSImageView(image: entry.image ?? NSImage())
      icon.translatesAutoresizingMaskIntoConstraints = false
      cell.addSubview(icon)
      cell.imageView = icon
      NSLayoutConstraint.activate([
         icon.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
         icon.widthAnchor.constraint(equalToConstant: 20),
         icon.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
         field.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 6),
         field.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor, constant: entry.canEject ? -22 : -2),
      ])

      if entry.canEject, let path = entry.place.folder {
         let image = NSImage(systemSymbolName: "eject.fill", accessibilityDescription: "Eject \(entry.title)") ?? NSImage()
         let eject = NSButton(image: image, target: self, action: #selector(eject(_:)))
         eject.isBordered = false
         eject.identifier = NSUserInterfaceItemIdentifier(path)
         eject.translatesAutoresizingMaskIntoConstraints = false
         cell.addSubview(eject)
         NSLayoutConstraint.activate([
            eject.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -2),
            eject.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
         ])
      }
      return cell
   }

   @objc private func eject(_ sender: NSButton) {
      guard let path = sender.identifier?.rawValue else { return }
      do { try NSWorkspace.shared.unmountAndEjectDevice(at: URL(fileURLWithPath: path)) } catch { browser?.report(error) }
   }

   func outlineViewSelectionDidChange(_ notification: Notification) {
      guard !isUpdating, let entry = outline.item(atRow: outline.selectedRow) as? SidebarEntry else { return }
      browser?.go(to: entry.place)
   }

   func outlineView(
      _ view: NSOutlineView, validateDrop info: NSDraggingInfo, proposedItem item: Any?, proposedChildIndex index: Int
   ) -> NSDragOperation {
      let isOnFolder = index == NSOutlineViewDropOnItemIndex
      guard isOnFolder, let folder = (item as? SidebarEntry)?.place.folder else { return [] }
      return browser?.dropOperation(for: info, into: folder) ?? []
   }

   func outlineView(_ view: NSOutlineView, acceptDrop info: NSDraggingInfo, item: Any?, childIndex index: Int) -> Bool {
      browser?.acceptDrop(info, into: (item as? SidebarEntry)?.place.folder) ?? false
   }
}
