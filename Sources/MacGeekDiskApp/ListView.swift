import AppKit
import MacGeekDiskUI

final class FileOutlineView: NSOutlineView {
   weak var browser: Browser?

   override func keyDown(with event: NSEvent) {
      if browser?.handleKey(event) == true { return }
      super.keyDown(with: event)
   }

   override func menu(for event: NSEvent) -> NSMenu? {
      let row = row(at: convert(event.locationInWindow, from: nil))
      if row < 0 {
         deselectAll(nil)
         return browser?.backgroundMenu()
      }

      if !selectedRowIndexes.contains(row) { selectRowIndexes([row], byExtendingSelection: false) }
      return browser?.itemMenu()
   }
}

private final class Row: NSObject {
   var item: FileItem
   var children: [Row]?

   init(_ item: FileItem) { self.item = item }
}

final class ListViewController: NSViewController, FileViewing, NSOutlineViewDataSource, NSOutlineViewDelegate, NSTextFieldDelegate {
   private weak var browser: Browser?
   private let outline = FileOutlineView()
   private var rows: [Row] = []
   private var expanded: Set<String> = []
   private var isUpdating = false

   init(browser: Browser) {
      self.browser = browser
      super.init(nibName: nil, bundle: nil)
   }

   required init?(coder: NSCoder) { nil }

   override func loadView() {
      let columns: [(SortKey, CGFloat, CGFloat)] = [(.name, 320, 160), (.modified, 180, 90), (.size, 86, 60), (.kind, 150, 70)]
      for (key, width, minimum) in columns {
         let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(key.rawValue))
         column.title = key.title
         column.width = width
         column.minWidth = minimum
         column.headerCell.alignment = key == .size ? .right : .left
         column.sortDescriptorPrototype = NSSortDescriptor(key: key.rawValue, ascending: key.startsAscending)
         outline.addTableColumn(column)
      }

      outline.browser = browser
      outline.outlineTableColumn = outline.tableColumns[0]
      outline.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
      outline.style = .inset
      outline.usesAlternatingRowBackgroundColors = true
      outline.allowsMultipleSelection = true
      outline.rowHeight = 22
      outline.indentationPerLevel = 16
      outline.dataSource = self
      outline.delegate = self
      outline.target = self
      outline.doubleAction = #selector(openClicked)
      outline.registerForDraggedTypes([.fileURL])
      outline.setDraggingSourceOperationMask([.copy, .move, .link], forLocal: true)
      outline.setDraggingSourceOperationMask([.copy, .move], forLocal: false)

      let scroll = NSScrollView()
      scroll.documentView = outline
      scroll.hasVerticalScroller = true
      scroll.hasHorizontalScroller = true
      scroll.autohidesScrollers = true
      view = scroll
   }

   func show(_ items: [FileItem], isNewPlace: Bool) {
      isUpdating = true
      defer { isUpdating = false }

      if isNewPlace { expanded = [] }
      if let order = browser?.sort {
         outline.sortDescriptors = [NSSortDescriptor(key: order.key.rawValue, ascending: order.isAscending)]
      }

      let place = outline.enclosingScrollView?.contentView.bounds.origin ?? .zero
      rows = items.map(Row.init)
      outline.reloadData()
      reopen(rows)
      outline.scroll(isNewPlace ? .zero : place)
   }

   private func reopen(_ rows: [Row]) {
      for row in rows where expanded.contains(row.item.path) {
         outline.expandItem(row)
         reopen(row.children ?? [])
      }
   }

   func isShowing(_ folder: String) -> Bool { expanded.contains(folder) }

   func select(_ paths: [String]) {
      let wanted = Set(paths)
      let indexes = IndexSet((0..<outline.numberOfRows).filter { wanted.contains(item(at: $0)?.path ?? "") })
      if indexes == outline.selectedRowIndexes { return }

      isUpdating = true
      outline.selectRowIndexes(indexes, byExtendingSelection: false)
      isUpdating = false
      if let first = indexes.first { outline.scrollRowToVisible(first) }
   }

   func beginRename(_ item: FileItem) -> Bool {
      let row = (0..<outline.numberOfRows).first { self.item(at: $0) == item }
      guard let row, let cell = outline.view(atColumn: 0, row: row, makeIfNecessary: true) as? NSTableCellView else { return false }
      guard let field = cell.textField else { return false }

      field.isEditable = true
      field.delegate = self
      view.window?.makeFirstResponder(field)
      let stem = (item.name as NSString).deletingPathExtension
      field.currentEditor()?.selectedRange = NSRange(location: 0, length: (stem as NSString).length)
      return true
   }

   func controlTextDidEndEditing(_ notification: Notification) {
      guard let field = notification.object as? NSTextField else { return }
      let row = outline.row(for: field)
      field.isEditable = false
      guard let item = item(at: row) else { return }

      let typed = field.stringValue
      field.stringValue = item.name
      if typed != item.name { browser?.rename(item, to: typed) }
   }

   func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
      guard command == #selector(NSResponder.cancelOperation), let field = control as? NSTextField else { return false }
      field.stringValue = item(at: outline.row(for: field))?.name ?? ""
      view.window?.makeFirstResponder(outline)
      return true
   }

   private func item(at row: Int) -> FileItem? {
      row < 0 ? nil : (outline.item(atRow: row) as? Row)?.item
   }

   @objc private func openClicked() {
      if outline.clickedRow >= 0 { browser?.openSelection() }
   }

   private func children(of row: Row) -> [Row] {
      if let known = row.children { return known }
      let loaded = (browser?.itemsNow(in: row.item.path) ?? []).map(Row.init)
      row.children = loaded
      return loaded
   }

   func outlineView(_ view: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
      (item as? Row).map { children(of: $0).count } ?? rows.count
   }

   func outlineView(_ view: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
      (item as? Row).map { children(of: $0)[index] } ?? rows[index]
   }

   func outlineView(_ view: NSOutlineView, isItemExpandable item: Any) -> Bool {
      (item as? Row)?.item.isBrowsable ?? false
   }

   func outlineViewItemDidExpand(_ notification: Notification) {
      guard let row = notification.userInfo?["NSObject"] as? Row else { return }
      expanded.insert(row.item.path)
   }

   func outlineViewItemDidCollapse(_ notification: Notification) {
      guard let row = notification.userInfo?["NSObject"] as? Row, !isUpdating else { return }
      expanded.remove(row.item.path)
      row.children = nil
   }

   func outlineView(_ view: NSOutlineView, viewFor column: NSTableColumn?, item: Any) -> NSView? {
      guard let column, let item = (item as? Row)?.item, let key = SortKey(rawValue: column.identifier.rawValue) else { return nil }

      let cell = view.makeView(withIdentifier: column.identifier, owner: nil) as? NSTableCellView ?? makeCell(key, column.identifier)
      let field = cell.textField
      cell.alphaValue = item.isHidden ? 0.5 : 1

      switch key {
      case .name:
         field?.stringValue = item.name
         field?.textColor = item.isPlanned ? .controlAccentColor : .labelColor
         cell.imageView?.image = Icons.icon(for: item)
      case .modified: field?.stringValue = Dates.text(item.modified)
      case .created: field?.stringValue = Dates.text(item.created)
      case .size: field?.stringValue = item.size.map(SizeText.short) ?? "--"
      case .kind: field?.stringValue = item.kind
      }
      return cell
   }

   private func makeCell(_ key: SortKey, _ identifier: NSUserInterfaceItemIdentifier) -> NSTableCellView {
      let cell = NSTableCellView()
      cell.identifier = identifier
      let field = NSTextField(labelWithString: "")
      field.lineBreakMode = .byTruncatingMiddle
      field.font = .systemFont(ofSize: key == .name ? 13 : 12)
      field.textColor = key == .name ? .labelColor : .secondaryLabelColor
      field.alignment = key == .size ? .right : .left
      field.translatesAutoresizingMaskIntoConstraints = false
      cell.addSubview(field)
      cell.textField = field

      var leading = field.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2)
      if key == .name {
         let icon = NSImageView()
         icon.translatesAutoresizingMaskIntoConstraints = false
         cell.addSubview(icon)
         cell.imageView = icon
         leading = field.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 6)
         NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
            icon.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 16),
            icon.heightAnchor.constraint(equalToConstant: 16),
         ])
      }

      NSLayoutConstraint.activate([
         leading,
         field.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -2),
         field.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
      ])
      return cell
   }

   func outlineViewSelectionDidChange(_ notification: Notification) {
      if isUpdating { return }
      browser?.selectionChanged(outline.selectedRowIndexes.compactMap { item(at: $0)?.path })
   }

   func outlineView(_ view: NSOutlineView, sortDescriptorsDidChange old: [NSSortDescriptor]) {
      guard !isUpdating, let chosen = view.sortDescriptors.first, let key = SortKey(rawValue: chosen.key ?? "") else { return }
      browser?.sort = SortOrder(key: key, isAscending: chosen.ascending)
   }

   func outlineView(_ view: NSOutlineView, typeSelectStringFor column: NSTableColumn?, item: Any) -> String? {
      column?.identifier.rawValue == SortKey.name.rawValue ? (item as? Row)?.item.name : nil
   }

   func outlineView(_ view: NSOutlineView, pasteboardWriterForItem item: Any) -> NSPasteboardWriting? {
      (item as? Row)?.item.url as NSURL?
   }

   func outlineView(
      _ view: NSOutlineView, validateDrop info: NSDraggingInfo, proposedItem item: Any?, proposedChildIndex index: Int
   ) -> NSDragOperation {
      var target = item as? Row
      while let row = target, !row.item.isBrowsable { target = view.parent(forItem: row) as? Row }
      view.setDropItem(target, dropChildIndex: NSOutlineViewDropOnItemIndex)
      return browser?.dropOperation(for: info, into: target?.item.path ?? browser?.place.folder) ?? []
   }

   func outlineView(_ view: NSOutlineView, acceptDrop info: NSDraggingInfo, item: Any?, childIndex index: Int) -> Bool {
      browser?.acceptDrop(info, into: (item as? Row)?.item.path ?? browser?.place.folder) ?? false
   }
}
