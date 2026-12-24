import AppKit
import MacGeekDisk
import MacGeekDiskUI
import Quartz

/// One Finder window: where it is, what it shows and what is selected.
final class Browser: NSWindowController, NSWindowDelegate {
   private(set) var place: Place
   private(set) var mode: ViewMode
   private(set) var items: [FileItem] = []
   private(set) var selectedPaths: [String] = []
   private(set) var plan: PlanSession?
   var sort = SortOrder() { didSet { if sort != oldValue { present(isNewPlace: false) } } }
   var showsHidden = false { didSet { present(isNewPlace: false) } }
   var iconSide: CGFloat = 64 { didSet { (current as? IconViewController)?.updateSize() } }

   private var back: [Place] = []
   private var forward: [Place] = []
   private var all: [FileItem] = []
   private var watcher: FolderWatcher?
   private var search: SpotlightSearch?
   private var loading: Task<Void, Never>?
   private var current: FileViewing?
   private let files = UndoManager()

   private let split = NSSplitViewController()
   private let content = NSViewController()
   private let holder = NSView()
   private let message = NSTextField(labelWithString: "")
   private let pathBar = NSPathControl()
   private let status = NSTextField(labelWithString: "")
   private let slider = NSSlider(value: 64, minValue: 16, maxValue: 256, target: nil, action: nil)
   private let previewPane = PreviewPane()
   private var previewItem: NSSplitViewItem!
   private lazy var sidebar = SidebarViewController(browser: self)
   private lazy var planBar = PlanBar(
      target: self, discard: #selector(discardPlan), save: #selector(savePlan), applying: #selector(applyPlan))
   let toolbar = BrowserToolbar()

   init(place: Place, mode: ViewMode = .icons) {
      self.place = place
      self.mode = mode
      let window = NSWindow(
         contentRect: NSRect(x: 0, y: 0, width: 1120, height: 680),
         styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
      super.init(window: window)
      build(window)
      setMode(mode)
      load(isNewPlace: true)
   }

   required init?(coder: NSCoder) { nil }

   private func build(_ window: NSWindow) {
      buildContent()
      let side = NSSplitViewItem(sidebarWithViewController: sidebar)
      side.minimumThickness = 190
      side.maximumThickness = 320
      let middle = NSSplitViewItem(viewController: content)
      middle.minimumThickness = 380
      let pane = NSViewController()
      pane.view = previewPane
      previewItem = NSSplitViewItem(inspectorWithViewController: pane)
      previewItem.minimumThickness = 220
      previewItem.maximumThickness = 360
      previewItem.isCollapsed = true
      split.splitViewItems = [side, middle, previewItem]

      window.contentViewController = split
      window.setContentSize(NSSize(width: 1120, height: 680))
      window.minSize = NSSize(width: 640, height: 360)
      window.delegate = self
      window.tabbingIdentifier = "browser"
      window.tabbingMode = .preferred
      window.toolbarStyle = .unified
      window.isReleasedWhenClosed = false
      toolbar.attach(to: self, window: window)
   }

   private func buildContent() {
      pathBar.pathStyle = .standard
      pathBar.controlSize = .small
      pathBar.font = .systemFont(ofSize: 11)
      pathBar.target = self
      pathBar.action = #selector(pathClicked)
      pathBar.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
      status.font = .systemFont(ofSize: 11)
      status.textColor = .secondaryLabelColor
      status.alignment = .center
      message.textColor = .secondaryLabelColor
      message.font = .systemFont(ofSize: 15)
      slider.controlSize = .mini
      slider.target = self
      slider.action = #selector(sliderMoved)
      slider.setAccessibilityLabel("Icon size")

      let bottom = NSView()
      let line = NSBox()
      line.boxType = .separator
      for part in [line, pathBar, status, slider] {
         part.translatesAutoresizingMaskIntoConstraints = false
         bottom.addSubview(part)
      }

      planBar.isHidden = true
      let stack = NSStackView(views: [planBar, holder, bottom])
      stack.orientation = .vertical
      stack.spacing = 0
      stack.translatesAutoresizingMaskIntoConstraints = false
      let back = NSView()
      back.addSubview(stack)
      message.translatesAutoresizingMaskIntoConstraints = false
      back.addSubview(message)

      NSLayoutConstraint.activate([
         stack.leadingAnchor.constraint(equalTo: back.leadingAnchor),
         stack.trailingAnchor.constraint(equalTo: back.trailingAnchor),
         stack.topAnchor.constraint(equalTo: back.safeAreaLayoutGuide.topAnchor),
         stack.bottomAnchor.constraint(equalTo: back.bottomAnchor),
         holder.widthAnchor.constraint(equalTo: stack.widthAnchor),
         planBar.widthAnchor.constraint(equalTo: stack.widthAnchor),
         bottom.widthAnchor.constraint(equalTo: stack.widthAnchor),
         bottom.heightAnchor.constraint(equalToConstant: 48),
         line.topAnchor.constraint(equalTo: bottom.topAnchor),
         line.leadingAnchor.constraint(equalTo: bottom.leadingAnchor),
         line.trailingAnchor.constraint(equalTo: bottom.trailingAnchor),
         pathBar.topAnchor.constraint(equalTo: bottom.topAnchor, constant: 4),
         pathBar.leadingAnchor.constraint(equalTo: bottom.leadingAnchor, constant: 10),
         pathBar.trailingAnchor.constraint(lessThanOrEqualTo: bottom.trailingAnchor, constant: -10),
         status.centerXAnchor.constraint(equalTo: bottom.centerXAnchor),
         status.bottomAnchor.constraint(equalTo: bottom.bottomAnchor, constant: -5),
         slider.trailingAnchor.constraint(equalTo: bottom.trailingAnchor, constant: -14),
         slider.centerYAnchor.constraint(equalTo: status.centerYAnchor),
         slider.widthAnchor.constraint(equalToConstant: 90),
         message.centerXAnchor.constraint(equalTo: holder.centerXAnchor),
         message.centerYAnchor.constraint(equalTo: holder.centerYAnchor),
      ])
      content.view = back
   }

   // MARK: Places

   var canGoBack: Bool { !back.isEmpty }
   var canGoForward: Bool { !forward.isEmpty }

   /// The folder that new items go into. In column view it is the last opened column.
   var activeFolder: String? {
      let openedColumn = mode == .columns ? selectedItems.first : nil
      if let openedColumn { return openedColumn.isBrowsable ? openedColumn.path : (openedColumn.path as NSString).deletingLastPathComponent }
      return place.folder
   }

   func go(to next: Place) {
      if next == place { return }
      guard isAllowed(next) else { return }
      back.append(place)
      forward = []
      move(to: next)
   }

   private func isAllowed(_ next: Place) -> Bool {
      guard let plan else { return true }
      let isInPlan = next.folder.map(plan.contains) ?? false
      if !isInPlan { say("This place is outside the plan.", "Apply or discard the plan before you leave \"\(Place.name(of: plan.root))\".") }
      return isInPlan
   }

   private func move(to next: Place) {
      let previous = place
      place = next
      let isParent = next.folder.map { previous.folder?.hasPrefix($0 == "/" ? "/" : $0 + "/") == true } ?? false
      selectedPaths = isParent ? childOnPath(from: next.folder ?? "", to: previous.folder ?? "") : []
      load(isNewPlace: true)
   }

   private func childOnPath(from folder: String, to deeper: String) -> [String] {
      let base = folder == "/" ? "/" : folder + "/"
      return deeper.dropFirst(base.count).split(separator: "/").first.map { [base + $0] } ?? []
   }

   @objc func goBack(_ sender: Any?) {
      guard let last = back.last, isAllowed(last) else { return }
      back.removeLast()
      forward.append(place)
      move(to: last)
   }

   @objc func goForward(_ sender: Any?) {
      guard let next = forward.last, isAllowed(next) else { return }
      forward.removeLast()
      back.append(place)
      move(to: next)
   }

   @objc func goUp(_ sender: Any?) {
      guard let folder = place.folder, folder != "/" else { return }
      go(to: .folder((folder as NSString).deletingLastPathComponent))
   }

   @objc private func pathClicked() {
      guard let url = pathBar.clickedPathItem?.url else { return }
      var isFolder: ObjCBool = false
      FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder)
      if isFolder.boolValue { go(to: .folder(url.path)) }
   }

   // MARK: Loading

   func load(isNewPlace: Bool) {
      if isNewPlace {
         watcher?.stop()
         search?.stop()
         watcher = nil
         search = nil
         all = []
      }
      loading?.cancel()

      if let plan, let folder = place.folder {
         all = plan.items(in: folder)
         planBar.show(plan)
         present(isNewPlace: isNewPlace)
         return
      }

      guard let folder = place.folder else {
         if isNewPlace {
            present(isNewPlace: true)
            search = SpotlightSearch(place) { [weak self] paths in self?.showFound(paths) }
         }
         return
      }

      loading = Task {
         let result = await Task.detached { Result { try FileReader.items(in: folder) } }.value
         if Task.isCancelled { return }

         switch result {
         case .success(let found):
            all = found
            present(isNewPlace: isNewPlace)
         case .failure(let error):
            all = []
            present(isNewPlace: isNewPlace)
            message.stringValue = error.localizedDescription
            message.isHidden = false
         }

         if isNewPlace { watch(folder) }
      }
   }

   private func watch(_ folder: String) {
      watcher = FolderWatcher(folder) { [weak self] changed in
         guard let self, plan == nil else { return }
         let real = URL(fileURLWithPath: folder).resolvingSymlinksInPath().path
         let isVisible = changed.contains { name in
            let path = name.count > 1 && name.hasSuffix("/") ? String(name.dropLast()) : name
            let isHere = path == folder || path == real || path == "/private" + folder
            return isHere || current?.isShowing(path) == true
         }
         if isVisible { load(isNewPlace: false) }
      }
   }

   private func showFound(_ paths: [String]) {
      loading?.cancel()
      loading = Task {
         let found = await Task.detached { paths.compactMap(FileReader.item(at:)) }.value
         if Task.isCancelled { return }
         all = found
         present(isNewPlace: false)
      }
   }

   func itemsNow(in folder: String) -> [FileItem] {
      let found = plan?.items(in: folder) ?? (try? FileReader.items(in: folder)) ?? []
      return arranged(found)
   }

   private func arranged(_ found: [FileItem]) -> [FileItem] {
      let visible = showsHidden ? found : found.filter { !$0.isHidden }
      return place == .recents ? visible : sort.sorted(visible)
   }

   private func present(isNewPlace: Bool) {
      items = arranged(all)
      current?.show(items, isNewPlace: isNewPlace)
      let isEmptySearch = items.isEmpty && place.folder == nil
      message.stringValue = isEmptySearch ? "No items" : ""
      message.isHidden = !isEmptySearch
      current?.select(selectedPaths)
      sidebar.mark(place)
      updateSurroundings()
   }

   private func updateSurroundings() {
      let shownFolder = activeFolder
      window?.title = shownFolder.map(Place.name) ?? place.title
      window?.representedURL = shownFolder.map { URL(fileURLWithPath: $0) }
      let marked = selectedPaths.count == 1 ? selectedPaths[0] : shownFolder
      pathBar.url = marked.map { URL(fileURLWithPath: $0) }
      pathBar.isHidden = marked == nil
      slider.isHidden = current?.canZoomIcons != true

      let chosen = selectedPaths.isEmpty ? "" : "\(selectedPaths.count) of "
      let noun = items.count == 1 && selectedPaths.isEmpty ? "item" : "items"
      var text = "\(chosen)\(items.count.formatted()) \(noun)\(selectedPaths.isEmpty ? "" : " selected")"
      let volume = place.folder.map { URL(fileURLWithPath: $0) }
      let free = try? volume?.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage
      if let free, free > 0 { text += ", \(SizeText.short(free)) available" }
      status.stringValue = text
      if !previewItem.isCollapsed { previewPane.show(selectedItems.first) }
      toolbar.update()
   }

   // MARK: Views

   func setMode(_ next: ViewMode) {
      mode = next
      let made: FileViewing = switch next {
      case .icons: IconViewController(browser: self)
      case .list: ListViewController(browser: self)
      case .columns: ColumnViewController(browser: self)
      case .gallery: GalleryViewController(browser: self)
      case .map: MapViewController(browser: self)
      }

      current?.leave()
      current?.view.removeFromSuperview()
      current?.removeFromParent()
      current = made
      content.addChild(made)
      made.view.translatesAutoresizingMaskIntoConstraints = false
      holder.addSubview(made.view)
      NSLayoutConstraint.activate([
         made.view.leadingAnchor.constraint(equalTo: holder.leadingAnchor),
         made.view.trailingAnchor.constraint(equalTo: holder.trailingAnchor),
         made.view.topAnchor.constraint(equalTo: holder.topAnchor),
         made.view.bottomAnchor.constraint(equalTo: holder.bottomAnchor),
      ])
      present(isNewPlace: true)
      window?.makeFirstResponder(made.view)
   }

   @objc func chooseMode(_ sender: NSMenuItem) {
      if let next = ViewMode(rawValue: sender.tag) { setMode(next) }
   }

   @objc func chooseSort(_ sender: NSMenuItem) {
      let key = SortKey.allCases[sender.tag]
      sort = SortOrder(key: key, isAscending: sort.key == key ? !sort.isAscending : key.startsAscending)
   }

   @objc func toggleHidden(_ sender: Any?) { showsHidden.toggle() }
   @objc private func sliderMoved() { iconSide = CGFloat(slider.doubleValue).rounded() }

   @objc func togglePreviewPane(_ sender: Any?) {
      previewItem.animator().isCollapsed.toggle()
      previewPane.show(selectedItems.first)
   }

   // MARK: Selection

   var selectedItems: [FileItem] {
      selectedPaths.compactMap { path in
         items.first { $0.path == path } ?? itemElsewhere(path)
      }
   }

   private func itemElsewhere(_ path: String) -> FileItem? {
      guard let plan else { return FileReader.item(at: path) }
      return plan.items(in: (path as NSString).deletingLastPathComponent).first { $0.path == path }
   }

   func selectionChanged(_ paths: [String]) {
      if paths == selectedPaths { return }
      selectedPaths = paths
      updateSurroundings()
      if QLPreviewPanel.sharedPreviewPanelExists() && QLPreviewPanel.shared().isVisible { QLPreviewPanel.shared().reloadData() }
   }

   func reveal(_ paths: [String]) {
      selectedPaths = paths
      current?.select(paths)
      updateSurroundings()
   }

   func beginRename() {
      guard selectedItems.count == 1, let item = selectedItems.first else { return }
      if current?.beginRename(item) == true { return }

      let alert = NSAlert()
      alert.messageText = "Rename \"\(item.name)\""
      alert.addButton(withTitle: "Rename")
      alert.addButton(withTitle: "Cancel")
      let field = NSTextField(string: item.name)
      field.frame = NSRect(x: 0, y: 0, width: 260, height: 24)
      alert.accessoryView = field
      alert.window.initialFirstResponder = field
      guard let window else { return }
      alert.beginSheetModal(for: window) { [weak self] answer in
         if answer == .alertFirstButtonReturn { self?.rename(item, to: field.stringValue) }
      }
   }

   func handleKey(_ event: NSEvent) -> Bool {
      let hasModifier = !event.modifierFlags.isDisjoint(with: [.command, .option, .control])
      if hasModifier { return false }
      if event.charactersIgnoringModifiers == " " {
         togglePreview(nil)
         return true
      }

      let isReturn = event.specialKey == .carriageReturn || event.specialKey == .enter
      if isReturn && selectedPaths.count == 1 {
         beginRename()
         return true
      }
      return false
   }

   func windowWillReturnUndoManager(_ window: NSWindow) -> UndoManager? { files }

   func windowWillClose(_ notification: Notification) {
      watcher?.stop()
      search?.stop()
      loading?.cancel()
      current?.leave()
      AppDelegate.shared.forget(self)
   }

   func windowShouldClose(_ sender: NSWindow) -> Bool {
      guard let plan, plan.steps > 0 else { return true }
      return confirm("Close without applying the plan?", "The \(plan.steps) planned changes will be lost.", button: "Close")
   }

   // MARK: Plans

   @objc func togglePlan(_ sender: Any?) {
      if plan != nil {
         discardPlan()
         return
      }

      guard let folder = place.folder else {
         say("Open a folder first.", "A plan covers one folder and everything inside it.")
         return
      }

      Task {
         ScanStore.shared.forget(folder)
         do {
            let tree = try await ScanStore.shared.scan(folder)
            guard place.folder == folder, plan == nil else { return }
            let root = tree.rootPath
            plan = PlanSession(tree)
            planBar.isHidden = false
            selectedPaths = []
            if folder != root { place = .folder(root) }
            load(isNewPlace: true)
         } catch { report(error) }
      }
   }

   func changePlan(_ change: (PlanSession) throws -> Void) {
      guard let plan else { return }
      do {
         try change(plan)
         let isStillThere = place.folder.map(plan.contains) ?? false
         if !isStillThere { place = .folder(plan.root) }
         selectedPaths = selectedPaths.filter(plan.contains)
         load(isNewPlace: !isStillThere)
      } catch { report(error) }
   }

   @objc func discardPlan() {
      guard let plan else { return }
      let canDiscard = plan.steps == 0
         || confirm("Discard the plan?", "The \(plan.steps) planned changes will be lost. Nothing on disk has changed.", button: "Discard")
      if canDiscard { endPlan(at: plan.root) }
   }

   private func endPlan(at folder: String) {
      plan = nil
      planBar.isHidden = true
      selectedPaths = []
      place = .folder(folder)
      back = []
      forward = []
      load(isNewPlace: true)
   }

   @objc func savePlan() {
      guard let plan, let window else { return }
      let panel = NSSavePanel()
      panel.nameFieldStringValue = "\(Place.name(of: plan.root)) plan.json"
      panel.allowedContentTypes = [.json]
      panel.beginSheetModal(for: window) { [weak self] answer in
         guard answer == .OK, let url = panel.url else { return }
         do { try plan.tree.plan.save(url.path) } catch { self?.report(error) }
      }
   }

   @objc func openPlan(_ sender: Any?) {
      guard let window else { return }
      let panel = NSOpenPanel()
      panel.allowedContentTypes = [.json]
      panel.beginSheetModal(for: window) { [weak self] answer in
         guard answer == .OK, let url = panel.url else { return }
         do { self?.start(try Plan.load(url.path)) } catch { self?.report(error) }
      }
   }

   func start(_ saved: Plan) {
      if plan != nil {
         changePlan { try $0.load(saved) }
         return
      }

      Task {
         do {
            let session = PlanSession(try await ScanStore.shared.scan(saved.root))
            try session.load(saved)
            plan = session
            planBar.isHidden = false
            selectedPaths = []
            place = .folder(session.root)
            load(isNewPlace: true)
         } catch { report(error) }
      }
   }

   @objc func applyPlan() {
      guard let plan, plan.steps > 0 else { return }
      let detail = "This moves files on disk. Nothing is overwritten, removed items go to the Trash, and Undo takes it all back."
      guard confirm("Apply \(plan.steps) changes to \"\(Place.name(of: plan.root))\"?", detail, button: "Apply") else { return }
      carryOutPlan()
   }

   func carryOutPlan() {
      guard let plan else { return }
      let steps = plan.tree.plan
      Task {
         let journal = PlanJournal.newFile()
         let result = await Task.detached { () -> PlanResult in
            (try? PlanRunner.apply(steps) { try PlanJournal.write($0, to: journal) }) ?? PlanResult(done: [], problem: "The plan could not be started.")
         }.value
         ScanStore.shared.apply(result.done)
         endPlan(at: plan.root)
         registerUndo(result.done, name: "Apply Plan")
         if let problem = result.problem {
            say("The plan stopped after \(result.done.count) of \(steps.steps.count) changes.", problem + " Undo takes back what was done.")
         }
      }
   }

   // MARK: Messages

   func say(_ title: String, _ detail: String) {
      let alert = NSAlert()
      alert.messageText = title
      alert.informativeText = detail
      if let window, window.isVisible { alert.beginSheetModal(for: window) } else { alert.runModal() }
   }

   func report(_ error: Error) { say("The operation could not be completed.", error.localizedDescription) }

   func confirm(_ title: String, _ detail: String, button: String) -> Bool {
      let alert = NSAlert()
      alert.messageText = title
      alert.informativeText = detail
      alert.addButton(withTitle: button)
      alert.addButton(withTitle: "Cancel")
      return alert.runModal() == .alertFirstButtonReturn
   }

   func registerUndo(_ changes: [FileChange], name: String) {
      if changes.isEmpty { return }
      files.registerUndo(withTarget: self) { browser in
         MainActor.assumeIsolated { browser.takeBack(changes, name: name) }
      }
      if !files.isUndoing && !files.isRedoing { files.setActionName(name) }
   }

   private func takeBack(_ changes: [FileChange], name: String) {
      var made: [FileChange] = []
      var problem: Error?
      for change in changes.reversed() {
         do { made.append(try FileChanger.undo(change)) } catch { problem = problem ?? error }
      }
      registerUndo(made, name: name)
      files.setActionName(name)
      finished(made)
      if let problem { report(problem) }
   }

   func finished(_ changes: [FileChange]) {
      ScanStore.shared.apply(changes)
      load(isNewPlace: mode == .map)
   }
}
