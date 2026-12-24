import AppKit
import MacGeekDisk
import MacGeekDiskUI
import Quartz

private nonisolated enum Clash: Sendable { case keepBoth, replace }

private nonisolated struct Transfer: Sendable {
   let from: String
   let to: String
   let isCopy: Bool
   let clash: Clash?
}

extension Browser: NSMenuItemValidation {
   // MARK: Opening

   @objc func openSelection() {
      let chosen = selectedItems
      if chosen.count == 1, chosen[0].isBrowsable {
         go(to: .folder(chosen[0].path))
         return
      }

      for item in chosen {
         if item.isBrowsable && plan == nil { AppDelegate.shared.openWindow(at: .folder(item.path), beside: self) }
         else if !item.isBrowsable { NSWorkspace.shared.open(item.diskURL) }
      }
   }

   @objc func openWith(_ sender: NSMenuItem) {
      guard let app = sender.representedObject as? URL else { return }
      NSWorkspace.shared.open(selectedItems.map(\.diskURL), withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
   }

   @objc func showInFinder(_ sender: Any?) {
      let urls = selectedItems.isEmpty ? [activeFolder].compactMap(\.self).map { URL(fileURLWithPath: $0) } : selectedItems.map(\.diskURL)
      NSWorkspace.shared.activateFileViewerSelecting(urls)
   }

   @objc func getInfo(_ sender: Any?) {
      let chosen = selectedItems.isEmpty ? [activeFolder.flatMap(FileReader.item)].compactMap(\.self) : selectedItems
      for item in chosen.prefix(10) { InfoWindow.show(item) }
   }

   // MARK: Changing files

   private func perform(_ name: String, select: Bool = true, _ work: @escaping @Sendable () -> ([FileChange], String?)) {
      Task {
         let (changes, problem) = await Task.detached(operation: work).value
         registerUndo(changes, name: name)
         let made = changes.compactMap { change -> String? in
            switch change {
            case .moved(_, let to), .created(let to): to
            case .trashed: nil
            }
         }
         if select { reveal(made) }
         finished(changes)
         if let problem { say("The operation could not be completed.", problem) }
      }
   }

   private nonisolated static func collect<Input>(_ inputs: [Input], _ work: (Input) throws -> [FileChange]) -> ([FileChange], String?) {
      var changes: [FileChange] = []
      for input in inputs {
         do { changes += try work(input) } catch { return (changes, error.localizedDescription) }
      }
      return (changes, nil)
   }

   func rename(_ item: FileItem, to name: String) {
      let typed = name.replacingOccurrences(of: ":", with: "-")
      let target = ((item.path as NSString).deletingLastPathComponent as NSString).appendingPathComponent(typed)

      if plan != nil {
         let isUsable = !typed.isEmpty && !typed.contains("/")
         if !isUsable { report(FileChangeError.badName(typed)) }
         else { changePlan { try $0.apply([.move(from: item.path, to: target)]) } }
         return
      }

      perform("Rename") { Self.collect([item.path]) { [try FileChanger.rename($0, to: typed)] } }
   }

   @objc func newFolder(_ sender: Any?) {
      guard let folder = activeFolder else { return }

      if let plan {
         let taken = Set(plan.items(in: folder).map { $0.name.lowercased() })
         var name = "untitled folder"
         var number = 2
         while taken.contains(name) {
            name = "untitled folder \(number)"
            number += 1
         }
         let path = folder + "/" + name
         changePlan { try $0.apply([.makeFolder(path)]) }
         reveal([path])
         beginRename()
         return
      }

      Task {
         do {
            let change = try FileChanger.makeFolder(FileChanger.freePath(in: folder, for: "untitled folder"))
            registerUndo([change], name: "New Folder")
            guard case .created(let path) = change else { return }
            reveal([path])
            finished([change])
            try await Task.sleep(for: .milliseconds(250))
            reveal([path])
            beginRename()
         } catch { report(error) }
      }
   }

   @objc func moveToTrash(_ sender: Any?) {
      let paths = selectedPaths
      if paths.isEmpty { return }

      if plan != nil {
         changePlan { try $0.apply(paths.map(PlanStep.trash)) }
         return
      }

      reveal([])
      perform("Move to Trash", select: false) { Self.collect(paths) { [try FileChanger.trash($0)] } }
   }

   @objc func duplicate(_ sender: Any?) {
      guard plan == nil else { return say("A plan can only move things.", "Copies are made on the disk itself, after the plan is applied.") }
      let paths = selectedPaths
      perform("Duplicate") {
         Self.collect(paths) { path in
            let folder = (path as NSString).deletingLastPathComponent
            let target = FileChanger.freePath(in: folder, for: (path as NSString).lastPathComponent, suffix: "copy")
            return [try FileChanger.copy(path, to: target)]
         }
      }
   }

   @objc func makeAlias(_ sender: Any?) {
      guard plan == nil else { return }
      let paths = selectedPaths
      perform("Make Alias") {
         Self.collect(paths) { path in
            let folder = (path as NSString).deletingLastPathComponent
            let target = FileChanger.freePath(in: folder, for: (path as NSString).lastPathComponent + " alias")
            let data = try URL(fileURLWithPath: path).bookmarkData(options: .suitableForBookmarkFile)
            try URL.writeBookmarkData(data, to: URL(fileURLWithPath: target))
            return [.created(target)]
         }
      }
   }

   @objc func setTag(_ sender: NSMenuItem) {
      guard plan == nil, let tag = sender.representedObject as? String else { return }
      for item in selectedItems {
         let tags = item.tags.contains(tag) ? item.tags.filter { $0 != tag } : item.tags + [tag]
         do { try (item.url as NSURL).setResourceValue(tags, forKey: .tagNamesKey) } catch { return report(error) }
      }
      load(isNewPlace: false)
   }

   /// Moves or copies items into a folder, asking first when a name is taken.
   func transfer(_ paths: [String], into folder: String, copying: Bool) {
      let moving = paths.filter { copying || ($0 as NSString).deletingLastPathComponent != folder }
      if moving.isEmpty { return }

      if let plan {
         let areAllPlanned = !copying && moving.allSatisfy(plan.contains) && plan.contains(folder)
         guard areAllPlanned else { return say("A plan can only move things.", "Items from outside the plan cannot be added to it.") }
         let base = folder == "/" ? "/" : folder + "/"
         changePlan { try $0.apply(moving.map { .move(from: $0, to: base + ($0 as NSString).lastPathComponent) }) }
         return
      }

      var transfers: [Transfer] = []
      for path in moving {
         let name = (path as NSString).lastPathComponent
         let target = (folder as NSString).appendingPathComponent(name)
         let isDuplicate = target == path
         var clash: Clash? = isDuplicate ? .keepBoth : nil

         if !isDuplicate && FileChanger.exists(target) {
            guard let answer = askAboutClash(name) else { return }
            clash = answer
         }
         transfers.append(Transfer(from: path, to: target, isCopy: copying || !isSameVolume(path, folder), clash: clash))
      }

      let work = transfers
      perform(copying ? "Copy" : "Move", select: place.folder == folder) {
         Self.collect(work) { try Self.carryOut($0) }
      }
   }

   private nonisolated static func carryOut(_ transfer: Transfer) throws -> [FileChange] {
      let isInsideItself = transfer.to.hasPrefix(transfer.from + "/")
      if isInsideItself { throw FileChangeError.intoItself(transfer.from) }

      var changes: [FileChange] = []
      var target = transfer.to
      switch transfer.clash {
      case .replace: changes.append(try FileChanger.trash(target))
      case .keepBoth:
         target = FileChanger.freePath(in: (target as NSString).deletingLastPathComponent, for: (target as NSString).lastPathComponent)
      case nil: break
      }

      do {
         changes.append(transfer.isCopy ? try FileChanger.copy(transfer.from, to: target) : try FileChanger.move(transfer.from, to: target))
      } catch {
         for change in changes.reversed() { try FileChanger.undo(change) }
         throw error
      }
      return changes
   }

   private func askAboutClash(_ name: String) -> Clash? {
      let alert = NSAlert()
      alert.messageText = "An item named \"\(name)\" already exists in this location."
      alert.informativeText = "Do you want to replace it with the one you are moving? The replaced item goes to the Trash."
      for title in ["Keep Both", "Stop", "Replace"] { alert.addButton(withTitle: title) }
      switch alert.runModal() {
      case .alertFirstButtonReturn: return .keepBoth
      case .alertThirdButtonReturn: return .replace
      default: return nil
      }
   }

   private func isSameVolume(_ left: String, _ right: String) -> Bool {
      var first = stat(), second = stat()
      return lstat(left, &first) == 0 && stat(right, &second) == 0 && first.st_dev == second.st_dev
   }

   // MARK: Dragging

   private func paths(from info: NSDraggingInfo) -> [String] {
      let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
      let urls = info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL]
      return (urls ?? []).map(\.path)
   }

   func dropOperation(for info: NSDraggingInfo, into folder: String?) -> NSDragOperation {
      guard let folder else { return [] }
      let dragged = paths(from: info)
      let isInsideItself = dragged.contains { folder == $0 || folder.hasPrefix($0 + "/") }
      if dragged.isEmpty || isInsideItself { return [] }

      let isAlreadyThere = dragged.allSatisfy { ($0 as NSString).deletingLastPathComponent == folder }
      let mask = info.draggingSourceOperationMask
      if plan != nil { return isAlreadyThere ? [] : mask.intersection(.move) }
      if mask == .copy { return .copy }
      if isAlreadyThere { return [] }
      return isSameVolume(dragged[0], folder) && mask.contains(.move) ? .move : .copy
   }

   func acceptDrop(_ info: NSDraggingInfo, into folder: String?) -> Bool {
      let operation = dropOperation(for: info, into: folder)
      guard let folder, !operation.isEmpty else { return false }

      let dragged = paths(from: info)
      DispatchQueue.main.async { self.transfer(dragged, into: folder, copying: operation == .copy) }
      return true
   }

   // MARK: Pasteboard

   @objc func copy(_ sender: Any?) {
      let chosen = selectedItems
      if chosen.isEmpty { return }
      NSPasteboard.general.clearContents()
      NSPasteboard.general.writeObjects(chosen.map { $0.diskURL as NSURL })
   }

   @objc func copyPath(_ sender: Any?) {
      NSPasteboard.general.clearContents()
      NSPasteboard.general.setString(selectedPaths.joined(separator: "\n"), forType: .string)
   }

   private var pasteboardPaths: [String] {
      let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
      return (NSPasteboard.general.readObjects(forClasses: [NSURL.self], options: options) as? [URL] ?? []).map(\.path)
   }

   @objc func paste(_ sender: Any?) {
      if let folder = activeFolder { transfer(pasteboardPaths, into: folder, copying: true) }
   }

   @objc func pasteMoving(_ sender: Any?) {
      if let folder = activeFolder { transfer(pasteboardPaths, into: folder, copying: false) }
   }

   @objc override func selectAll(_ sender: Any?) { reveal(items.map(\.path)) }

   @objc func undo(_ sender: Any?) {
      if plan != nil { changePlan { $0.undo() } } else { window?.undoManager?.undo() }
   }

   @objc func redo(_ sender: Any?) {
      if plan != nil { changePlan { $0.redo() } } else { window?.undoManager?.redo() }
   }

   // MARK: Menus

   func validateMenuItem(_ entry: NSMenuItem) -> Bool {
      let hasSelection = !selectedPaths.isEmpty
      let undoManager = window?.undoManager

      switch entry.action {
      case #selector(goBack): return canGoBack
      case #selector(goForward): return canGoForward
      case #selector(goUp): return place.folder != nil && place.folder != "/"
      case #selector(newFolder): return activeFolder != nil
      case #selector(paste), #selector(pasteMoving): return plan == nil && activeFolder != nil && !pasteboardPaths.isEmpty
      case #selector(duplicate), #selector(makeAlias), #selector(setTag): return hasSelection && plan == nil
      case #selector(openSelection), #selector(moveToTrash), #selector(copy(_:)), #selector(copyPath), #selector(togglePreview):
         return hasSelection
      case #selector(chooseMode): entry.state = entry.tag == mode.rawValue ? .on : .off
      case #selector(chooseSort): entry.state = SortKey.allCases[entry.tag] == sort.key ? .on : .off
      case #selector(toggleHidden): entry.title = showsHidden ? "Hide Hidden Files" : "Show Hidden Files"
      case #selector(togglePlan): entry.title = plan == nil ? "Plan Changes to This Folder" : "Discard Plan"
      case #selector(undo(_:)):
         entry.title = plan != nil ? "Undo Planned Change" : undoManager?.undoMenuItemTitle ?? "Undo"
         return plan?.canUndo ?? undoManager?.canUndo ?? false
      case #selector(redo(_:)):
         entry.title = plan != nil ? "Redo Planned Change" : undoManager?.redoMenuItemTitle ?? "Redo"
         return plan?.canRedo ?? undoManager?.canRedo ?? false
      default: break
      }
      return true
   }

   func itemMenu() -> NSMenu {
      let menu = NSMenu()
      let add = { (title: String, action: Selector) in
         let entry = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
         entry.target = self
      }

      add("Open", #selector(openSelection))
      if let first = selectedItems.first, !first.isBrowsable, plan == nil {
         let holder = menu.addItem(withTitle: "Open With", action: nil, keyEquivalent: "")
         holder.submenu = openWithMenu(for: first)
      }
      menu.addItem(.separator())
      add("Move to Trash", #selector(moveToTrash))
      menu.addItem(.separator())
      add("Get Info", #selector(getInfo))
      add("Rename", #selector(renameFromMenu))
      add("Duplicate", #selector(duplicate))
      add("Make Alias", #selector(makeAlias))
      add("Quick Look", #selector(togglePreview))
      menu.addItem(.separator())
      add("Copy", #selector(copy(_:)))
      add("Copy Path", #selector(copyPath))
      add("Show in Finder", #selector(showInFinder))
      menu.addItem(.separator())

      let tags = menu.addItem(withTitle: "Tags", action: nil, keyEquivalent: "")
      tags.submenu = NSMenu()
      for tag in Tags.standard {
         let entry = NSMenuItem(title: tag.name, action: #selector(setTag), keyEquivalent: "")
         entry.target = self
         entry.image = Tags.dot(tag.color)
         entry.representedObject = tag.name
         entry.state = selectedItems.allSatisfy { $0.tags.contains(tag.name) } ? .on : .off
         tags.submenu?.addItem(entry)
      }
      return menu
   }

   private func openWithMenu(for item: FileItem) -> NSMenu {
      let menu = NSMenu()
      for app in NSWorkspace.shared.urlsForApplications(toOpen: item.diskURL).prefix(16) {
         let entry = NSMenuItem(title: FileManager.default.displayName(atPath: app.path), action: #selector(openWith), keyEquivalent: "")
         entry.target = self
         entry.representedObject = app
         let icon = NSWorkspace.shared.icon(forFile: app.path)
         icon.size = NSSize(width: 16, height: 16)
         entry.image = icon
         menu.addItem(entry)
      }
      return menu
   }

   func backgroundMenu() -> NSMenu {
      let menu = NSMenu()
      for (title, action) in [("New Folder", #selector(newFolder)), ("Get Info", #selector(getInfo)), ("Paste", #selector(paste))] {
         menu.addItem(withTitle: title, action: action, keyEquivalent: "").target = self
      }
      menu.addItem(.separator())
      let sorting = menu.addItem(withTitle: "Sort By", action: nil, keyEquivalent: "")
      sorting.submenu = Menus.sortMenu(target: self)
      return menu
   }

   @objc func renameFromMenu(_ sender: Any?) { beginRename() }
}

// MARK: Quick Look

extension Browser: QLPreviewPanelDataSource, QLPreviewPanelDelegate {
   @objc func togglePreview(_ sender: Any?) {
      guard let panel = QLPreviewPanel.shared() else { return }
      if panel.isVisible { panel.orderOut(nil) } else if !selectedPaths.isEmpty { panel.makeKeyAndOrderFront(nil) }
   }

   nonisolated override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }

   nonisolated override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
      MainActor.assumeIsolated {
         QLPreviewPanel.shared().dataSource = self
         QLPreviewPanel.shared().delegate = self
      }
   }

   nonisolated override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
      MainActor.assumeIsolated {
         QLPreviewPanel.shared().dataSource = nil
         QLPreviewPanel.shared().delegate = nil
      }
   }

   func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { selectedItems.count }

   func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! {
      let chosen = selectedItems
      return chosen.indices.contains(index) ? chosen[index].diskURL as NSURL : nil
   }
}
