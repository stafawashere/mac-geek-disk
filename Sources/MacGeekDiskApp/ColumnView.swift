import AppKit

private final class ColumnNode: NSObject {
   let item: FileItem?
   let path: String
   var children: [ColumnNode]?

   init(path: String, item: FileItem?) {
      self.path = path
      self.item = item
   }
}

/// The icon travels in `representedObject`, because AppKit copies cells without retaining Swift properties.
final class ColumnCell: NSTextFieldCell {
   private let iconSide: CGFloat = 16
   private let leading: CGFloat = 6
   private let gap: CGFloat = 5

   private func textFrame(in frame: NSRect) -> NSRect {
      let offset = leading + iconSide + gap
      let textHeight = min(super.cellSize.height, frame.height)
      let top = frame.minY + (frame.height - textHeight) / 2
      return NSRect(x: frame.minX + offset, y: top, width: max(0, frame.width - offset), height: textHeight)
   }

   override var cellSize: NSSize {
      let text = super.cellSize
      return NSSize(width: text.width + leading + iconSide + gap, height: max(text.height, iconSide))
   }

   override func drawInterior(withFrame frame: NSRect, in view: NSView) {
      let iconFrame = NSRect(
         x: frame.minX + leading, y: (frame.midY - iconSide / 2).rounded(), width: iconSide, height: iconSide)
      (representedObject as? NSImage)?.draw(
         in: iconFrame, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
      super.drawInterior(withFrame: textFrame(in: frame), in: view)
   }
}

final class FileColumnsView: NSBrowser {
   weak var owner: Browser?

   override func keyDown(with event: NSEvent) {
      if owner?.handleKey(event) == true { return }
      super.keyDown(with: event)
   }
}

final class ColumnViewController: NSViewController, FileViewing, NSBrowserDelegate, NSMenuDelegate {
   private weak var owner: Browser?
   private let columns = FileColumnsView()
   private var root = ColumnNode(path: "/", item: nil)

   init(browser: Browser) {
      owner = browser
      super.init(nibName: nil, bundle: nil)
   }

   required init?(coder: NSCoder) { nil }

   override func loadView() {
      columns.owner = owner
      columns.setCellClass(ColumnCell.self)
      columns.delegate = self
      columns.isTitled = false
      columns.hasHorizontalScroller = true
      columns.allowsMultipleSelection = true
      columns.allowsEmptySelection = true
      columns.columnResizingType = .userColumnResizing
      columns.setDefaultColumnWidth(230)
      columns.minColumnWidth = 160
      columns.rowHeight = 22
      columns.separatesColumns = true
      columns.backgroundColor = .textBackgroundColor
      columns.target = self
      columns.action = #selector(selected)
      columns.doubleAction = #selector(opened)
      columns.registerForDraggedTypes([.fileURL])
      columns.setDraggingSourceOperationMask([.copy, .move, .link], forLocal: true)
      columns.setDraggingSourceOperationMask([.copy, .move], forLocal: false)
      let menu = NSMenu()
      menu.delegate = self
      columns.menu = menu
      view = columns
   }

   func show(_ items: [FileItem], isNewPlace: Bool) {
      let opened = isNewPlace ? [] : chosenNames()
      root = ColumnNode(path: owner?.place.folder ?? "", item: nil)
      root.children = items.map { ColumnNode(path: $0.path, item: $0) }
      columns.loadColumnZero()

      for (column, name) in opened.enumerated() {
         let siblings = children(of: columns.parentForItems(inColumn: column) as? ColumnNode ?? root)
         guard let row = siblings.firstIndex(where: { $0.item?.name == name }) else { break }
         columns.selectRow(row, inColumn: column)
      }
   }

   private func chosenNames() -> [String] {
      (0...max(0, columns.lastColumn)).compactMap { column in
         let row = columns.selectedRow(inColumn: column)
         return row < 0 ? nil : (columns.item(atRow: row, inColumn: column) as? ColumnNode)?.item?.name
      }
   }

   func isShowing(_ folder: String) -> Bool {
      (0...max(0, columns.lastColumn)).contains { (columns.parentForItems(inColumn: $0) as? ColumnNode)?.path == folder }
   }

   func select(_ paths: [String]) {
      guard let path = paths.first, Set(chosenPaths()) != Set(paths) else { return }

      for column in 0...max(0, columns.lastColumn) {
         let parent = columns.parentForItems(inColumn: column) as? ColumnNode ?? root
         guard let row = children(of: parent).firstIndex(where: { $0.path == path }) else { continue }
         columns.selectRow(row, inColumn: column)
         return
      }
   }

   private func chosenPaths() -> [String] {
      let column = columns.selectedColumn
      guard column >= 0 else { return [] }
      return (columns.selectedRowIndexes(inColumn: column) ?? []).compactMap {
         (columns.item(atRow: $0, inColumn: column) as? ColumnNode)?.path
      }
   }

   @objc private func selected() { owner?.selectionChanged(chosenPaths()) }
   @objc private func opened() { owner?.openSelection() }

   private func children(of node: ColumnNode) -> [ColumnNode] {
      if let known = node.children { return known }
      let loaded = (owner?.itemsNow(in: node.path) ?? []).map { ColumnNode(path: $0.path, item: $0) }
      node.children = loaded
      return loaded
   }

   private func node(_ item: Any?) -> ColumnNode { item as? ColumnNode ?? root }

   func rootItem(for browser: NSBrowser) -> Any? { root }
   func browser(_ browser: NSBrowser, numberOfChildrenOfItem item: Any?) -> Int { children(of: node(item)).count }
   func browser(_ browser: NSBrowser, child index: Int, ofItem item: Any?) -> Any { children(of: node(item))[index] }
   func browser(_ browser: NSBrowser, isLeafItem item: Any?) -> Bool { !(node(item).item?.isBrowsable ?? true) }
   func browser(_ browser: NSBrowser, objectValueForItem item: Any?) -> Any? { node(item).item?.name }

   func browser(_ sender: NSBrowser, willDisplayCell cell: Any, atRow row: Int, column: Int) {
      guard let item = (sender.item(atRow: row, inColumn: column) as? ColumnNode)?.item else { return }
      guard let cell = cell as? ColumnCell else { return }

      cell.representedObject = Icons.icon(for: item)
      cell.font = .systemFont(ofSize: 13)
      cell.lineBreakMode = .byTruncatingMiddle
   }

   func browser(_ browser: NSBrowser, previewViewControllerForLeafItem item: Any) -> NSViewController? {
      guard let item = node(item).item else { return nil }
      let pane = PreviewPane()
      pane.show(item)
      let controller = NSViewController()
      controller.view = pane
      return controller
   }

   func menuNeedsUpdate(_ menu: NSMenu) {
      menu.removeAllItems()
      let row = columns.clickedRow
      let clicked = row < 0 ? nil : columns.item(atRow: row, inColumn: columns.clickedColumn) as? ColumnNode
      if let clicked, !chosenPaths().contains(clicked.path) {
         columns.selectRow(row, inColumn: columns.clickedColumn)
         owner?.selectionChanged([clicked.path])
      }

      let source = clicked == nil ? owner?.backgroundMenu() : owner?.itemMenu()
      for entry in source?.items ?? [] {
         source?.removeItem(entry)
         menu.addItem(entry)
      }
   }

   func browser(
      _ browser: NSBrowser, writeRowsWith rows: IndexSet, inColumn column: Int, to pasteboard: NSPasteboard
   ) -> Bool {
      let urls = rows.compactMap { (browser.item(atRow: $0, inColumn: column) as? ColumnNode)?.item?.url as NSURL? }
      pasteboard.clearContents()
      return pasteboard.writeObjects(urls)
   }

   func browser(
      _ browser: NSBrowser, validateDrop info: NSDraggingInfo, proposedRow row: UnsafeMutablePointer<Int>,
      column: UnsafeMutablePointer<Int>, dropOperation operation: UnsafeMutablePointer<NSBrowser.DropOperation>
   ) -> NSDragOperation {
      let target = dropFolder(row: row.pointee, column: column.pointee)
      if !target.isOnRow { row.pointee = -1 }
      operation.pointee = .on
      return owner?.dropOperation(for: info, into: target.path) ?? []
   }

   func browser(
      _ browser: NSBrowser, acceptDrop info: NSDraggingInfo, atRow row: Int, column: Int,
      dropOperation: NSBrowser.DropOperation
   ) -> Bool {
      owner?.acceptDrop(info, into: dropFolder(row: row, column: column).path) ?? false
   }

   private func dropFolder(row: Int, column: Int) -> (path: String, isOnRow: Bool) {
      guard column >= 0 else { return (root.path, false) }
      let parent = node(columns.parentForItems(inColumn: column))
      let siblings = children(of: parent)
      let isOnFolder = siblings.indices.contains(row) && siblings[row].item?.isBrowsable == true
      return isOnFolder ? (siblings[row].path, true) : (parent.path, false)
   }
}
