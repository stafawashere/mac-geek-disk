import AppKit

/// What the browser needs from each of its views.
protocol FileViewing: NSViewController {
   func show(_ items: [FileItem], isNewPlace: Bool)
   func select(_ paths: [String])
   func beginRename(_ item: FileItem) -> Bool
   var canZoomIcons: Bool { get }
   func isShowing(_ folder: String) -> Bool
   func leave()
}

extension FileViewing {
   func beginRename(_ item: FileItem) -> Bool { false }
   var canZoomIcons: Bool { false }
   func isShowing(_ folder: String) -> Bool { false }
   func leave() {}
}

final class FileCollectionView: NSCollectionView {
   weak var browser: Browser?
   var pathAt: ((IndexPath) -> String?)?

   override func keyDown(with event: NSEvent) {
      if browser?.handleKey(event) == true { return }
      super.keyDown(with: event)
   }

   override func mouseDown(with event: NSEvent) {
      super.mouseDown(with: event)
      let place = convert(event.locationInWindow, from: nil)
      let isOpening = event.clickCount == 2 && indexPathForItem(at: place) != nil
      if isOpening { browser?.openSelection() }
   }

   override func menu(for event: NSEvent) -> NSMenu? {
      guard let index = indexPathForItem(at: convert(event.locationInWindow, from: nil)) else {
         deselectAll(nil)
         browser?.selectionChanged([])
         return browser?.backgroundMenu()
      }

      if !selectionIndexPaths.contains(index), let path = pathAt?(index) {
         selectionIndexPaths = [index]
         browser?.selectionChanged([path])
      }
      return browser?.itemMenu()
   }
}

final class IconCell: NSCollectionViewItem, NSTextFieldDelegate {
   static let identifier = NSUserInterfaceItemIdentifier("icon")
   private let plate = NSView()
   private let label = NSTextField(wrappingLabelWithString: "")
   private let picture = NSImageView()
   private let dots = NSStackView()
   private var sizeConstraint: NSLayoutConstraint!
   private var item: FileItem?
   private var loading: Task<Void, Never>?
   weak var browser: Browser?
   var isDropTarget = false { didSet { updateLook() } }

   override func loadView() {
      view = NSView()
      plate.wantsLayer = true
      plate.layer?.cornerRadius = 8
      picture.imageScaling = .scaleProportionallyUpOrDown
      label.alignment = .center
      label.maximumNumberOfLines = 2
      label.lineBreakMode = .byTruncatingMiddle
      label.cell?.truncatesLastVisibleLine = true
      label.font = .systemFont(ofSize: 12)
      label.isSelectable = false
      label.wantsLayer = true
      label.layer?.cornerRadius = 4
      label.delegate = self
      dots.spacing = -4

      for part in [plate, picture, label, dots] {
         part.translatesAutoresizingMaskIntoConstraints = false
         view.addSubview(part)
      }

      sizeConstraint = picture.widthAnchor.constraint(equalToConstant: 64)
      NSLayoutConstraint.activate([
         sizeConstraint,
         picture.heightAnchor.constraint(equalTo: picture.widthAnchor),
         picture.centerXAnchor.constraint(equalTo: view.centerXAnchor),
         picture.topAnchor.constraint(equalTo: view.topAnchor, constant: 6),
         plate.leadingAnchor.constraint(equalTo: picture.leadingAnchor, constant: -6),
         plate.trailingAnchor.constraint(equalTo: picture.trailingAnchor, constant: 6),
         plate.topAnchor.constraint(equalTo: picture.topAnchor, constant: -6),
         plate.bottomAnchor.constraint(equalTo: picture.bottomAnchor, constant: 6),
         label.topAnchor.constraint(equalTo: plate.bottomAnchor, constant: 4),
         label.centerXAnchor.constraint(equalTo: view.centerXAnchor),
         label.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, constant: -4),
         dots.trailingAnchor.constraint(equalTo: label.leadingAnchor, constant: -2),
         dots.topAnchor.constraint(equalTo: label.topAnchor, constant: 2),
      ])
   }

   func show(_ item: FileItem, side: CGFloat) {
      let isSamePicture = self.item?.diskPath == item.diskPath && sizeConstraint.constant == side
      self.item = item
      label.stringValue = item.name
      sizeConstraint.constant = side
      view.alphaValue = item.isHidden ? 0.5 : 1
      view.toolTip = nil
      dots.setViews(item.tags.compactMap(Tags.color).suffix(3).map { NSImageView(image: Tags.dot($0, side: 10)) }, in: .leading)
      view.setAccessibilityLabel(item.name)
      updateLook()

      if isSamePicture { return }
      loading?.cancel()
      let known = Thumbnails.known(for: item, side: side)
      picture.image = known ?? Icons.icon(for: item)
      if known != nil || item.isFolder { return }

      loading = Task {
         let image = await Thumbnails.load(for: item, side: side)
         let isCurrent = !Task.isCancelled && self.item == item
         if let image, isCurrent { picture.image = image }
      }
   }

   override var isSelected: Bool { didSet { updateLook() } }

   private func updateLook() {
      let isMarked = isSelected || isDropTarget
      view.effectiveAppearance.performAsCurrentDrawingAppearance {
         plate.layer?.backgroundColor = isMarked ? NSColor.unemphasizedSelectedContentBackgroundColor.cgColor : nil
         label.layer?.backgroundColor = isMarked ? NSColor.selectedContentBackgroundColor.cgColor : nil
      }
      let isPlanned = item?.isPlanned ?? false
      label.textColor = isMarked ? .alternateSelectedControlTextColor : isPlanned ? .controlAccentColor : .labelColor
   }

   func beginRename() {
      label.isEditable = true
      label.isSelectable = true
      label.textColor = .labelColor
      label.layer?.backgroundColor = NSColor.textBackgroundColor.cgColor
      view.window?.makeFirstResponder(label)
      let stem = ((item?.name ?? "") as NSString).deletingPathExtension
      label.currentEditor()?.selectedRange = NSRange(location: 0, length: (stem as NSString).length)
   }

   func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
      guard command == #selector(NSResponder.cancelOperation) else { return false }
      label.stringValue = item?.name ?? ""
      view.window?.makeFirstResponder(collectionView)
      return true
   }

   func controlTextDidEndEditing(_ notification: Notification) {
      label.isEditable = false
      label.isSelectable = false
      updateLook()
      guard let item else { return }

      let typed = label.stringValue
      if typed != item.name { browser?.rename(item, to: typed) }
      label.stringValue = item.name
   }
}

final class IconViewController: NSViewController, FileViewing, NSCollectionViewDataSource, NSCollectionViewDelegateFlowLayout {
   private weak var browser: Browser?
   private let collection = FileCollectionView()
   private let layout = NSCollectionViewFlowLayout()
   private var items: [FileItem] = []

   init(browser: Browser) {
      self.browser = browser
      super.init(nibName: nil, bundle: nil)
   }

   required init?(coder: NSCoder) { nil }

   override func loadView() {
      layout.sectionInset = NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
      layout.minimumLineSpacing = 12
      layout.minimumInteritemSpacing = 4
      collection.collectionViewLayout = layout
      collection.browser = browser
      collection.pathAt = { [weak self] index in self?.items[index.item].path }
      collection.dataSource = self
      collection.delegate = self
      collection.isSelectable = true
      collection.allowsMultipleSelection = true
      collection.backgroundColors = [.textBackgroundColor]
      collection.register(IconCell.self, forItemWithIdentifier: IconCell.identifier)
      collection.registerForDraggedTypes([.fileURL])
      collection.setDraggingSourceOperationMask([.copy, .move, .link], forLocal: true)
      collection.setDraggingSourceOperationMask([.copy, .move], forLocal: false)

      let scroll = NSScrollView()
      scroll.documentView = collection
      scroll.hasVerticalScroller = true
      view = scroll
      updateSize()
   }

   var canZoomIcons: Bool { true }

   func updateSize() {
      let side = browser?.iconSide ?? 64
      layout.itemSize = NSSize(width: max(96, side + 36), height: side + 52)
      collection.reloadData()
      select(browser?.selectedPaths ?? [])
   }

   func show(_ items: [FileItem], isNewPlace: Bool) {
      let isUnchanged = !isNewPlace && items.count == self.items.count
         && zip(items, self.items).allSatisfy { $0.hasSameFacts(as: $1) }
      if isUnchanged { return }

      self.items = items
      collection.reloadData()
      if isNewPlace { collection.scroll(.zero) }
   }

   func select(_ paths: [String]) {
      let wanted = Set(paths)
      let indexes = items.indices.filter { wanted.contains(items[$0].path) }.map { IndexPath(item: $0, section: 0) }
      collection.selectionIndexPaths = Set(indexes)
      if let first = indexes.first { collection.scrollToItems(at: [first], scrollPosition: .nearestHorizontalEdge) }
   }

   func beginRename(_ item: FileItem) -> Bool {
      guard let place = items.firstIndex(of: item) else { return false }
      let cell = collection.item(at: IndexPath(item: place, section: 0)) as? IconCell
      cell?.beginRename()
      return cell != nil
   }

   func collectionView(_ view: NSCollectionView, numberOfItemsInSection section: Int) -> Int { items.count }

   func collectionView(_ view: NSCollectionView, itemForRepresentedObjectAt index: IndexPath) -> NSCollectionViewItem {
      let cell = view.makeItem(withIdentifier: IconCell.identifier, for: index)
      (cell as? IconCell)?.browser = browser
      (cell as? IconCell)?.show(items[index.item], side: browser?.iconSide ?? 64)
      return cell
   }

   func collectionView(_ view: NSCollectionView, didSelectItemsAt indexes: Set<IndexPath>) { reportSelection() }
   func collectionView(_ view: NSCollectionView, didDeselectItemsAt indexes: Set<IndexPath>) { reportSelection() }

   private func reportSelection() {
      browser?.selectionChanged(collection.selectionIndexPaths.sorted().map { items[$0.item].path })
   }

   func collectionView(_ view: NSCollectionView, pasteboardWriterForItemAt index: IndexPath) -> NSPasteboardWriting? {
      items[index.item].url as NSURL
   }

   func collectionView(
      _ view: NSCollectionView, validateDrop info: NSDraggingInfo,
      proposedIndexPath index: AutoreleasingUnsafeMutablePointer<NSIndexPath>,
      dropOperation operation: UnsafeMutablePointer<NSCollectionView.DropOperation>
   ) -> NSDragOperation {
      let place = index.pointee.item
      let isOnFolder = operation.pointee == .on && items.indices.contains(place) && items[place].isBrowsable
      operation.pointee = isOnFolder ? .on : .before
      return browser?.dropOperation(for: info, into: isOnFolder ? items[place].path : browser?.place.folder) ?? []
   }

   func collectionView(
      _ view: NSCollectionView, acceptDrop info: NSDraggingInfo, indexPath: IndexPath,
      dropOperation: NSCollectionView.DropOperation
   ) -> Bool {
      let folder = dropOperation == .on ? items[indexPath.item].path : browser?.place.folder
      return browser?.acceptDrop(info, into: folder) ?? false
   }
}
