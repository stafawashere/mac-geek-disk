import AppKit

private final class StripCell: NSCollectionViewItem {
   static let identifier = NSUserInterfaceItemIdentifier("strip")
   private let picture = NSImageView()
   private var loading: Task<Void, Never>?
   private var item: FileItem?

   override func loadView() {
      view = NSView()
      view.wantsLayer = true
      view.layer?.cornerRadius = 6
      picture.imageScaling = .scaleProportionallyUpOrDown
      picture.frame = NSRect(x: 5, y: 5, width: 54, height: 54)
      view.addSubview(picture)
   }

   func show(_ item: FileItem) {
      self.item = item
      view.setAccessibilityLabel(item.name)
      view.toolTip = item.name
      picture.image = Thumbnails.known(for: item, side: 64) ?? Icons.icon(for: item)
      loading?.cancel()
      loading = Task {
         let image = await Thumbnails.load(for: item, side: 64)
         let isCurrent = !Task.isCancelled && self.item == item
         if let image, isCurrent { picture.image = image }
      }
   }

   override var isSelected: Bool {
      didSet {
         view.effectiveAppearance.performAsCurrentDrawingAppearance {
            view.layer?.backgroundColor = isSelected ? NSColor.selectedContentBackgroundColor.cgColor : nil
         }
      }
   }
}

final class GalleryViewController: NSViewController, FileViewing, NSCollectionViewDataSource, NSCollectionViewDelegate {
   private weak var browser: Browser?
   private let picture = NSImageView()
   private let strip = FileCollectionView()
   private let details = PreviewPane(showsPicture: false)
   private var items: [FileItem] = []
   private var loading: Task<Void, Never>?
   private var shown: FileItem?

   init(browser: Browser) {
      self.browser = browser
      super.init(nibName: nil, bundle: nil)
   }

   required init?(coder: NSCoder) { nil }

   override func loadView() {
      let back = NSView()
      let layout = NSCollectionViewFlowLayout()
      layout.scrollDirection = .horizontal
      layout.itemSize = NSSize(width: 64, height: 64)
      layout.minimumLineSpacing = 4
      layout.sectionInset = NSEdgeInsets(top: 8, left: 12, bottom: 8, right: 12)
      strip.collectionViewLayout = layout
      strip.browser = browser
      strip.pathAt = { [weak self] index in self?.items[index.item].path }
      strip.dataSource = self
      strip.delegate = self
      strip.isSelectable = true
      strip.allowsMultipleSelection = true
      strip.backgroundColors = [.clear]
      strip.register(StripCell.self, forItemWithIdentifier: StripCell.identifier)

      picture.imageScaling = .scaleProportionallyUpOrDown
      for direction in [NSLayoutConstraint.Orientation.horizontal, .vertical] {
         picture.setContentCompressionResistancePriority(.init(1), for: direction)
         picture.setContentHuggingPriority(.init(1), for: direction)
      }

      let scroll = NSScrollView()
      scroll.documentView = strip
      scroll.hasHorizontalScroller = true
      scroll.autohidesScrollers = true
      scroll.drawsBackground = false
      let line = NSBox()
      line.boxType = .separator
      let side = NSBox()
      side.boxType = .separator

      for part in [picture, scroll, details, line, side] {
         part.translatesAutoresizingMaskIntoConstraints = false
         back.addSubview(part)
      }

      NSLayoutConstraint.activate([
         picture.topAnchor.constraint(equalTo: back.safeAreaLayoutGuide.topAnchor, constant: 20),
         picture.leadingAnchor.constraint(equalTo: back.leadingAnchor, constant: 20),
         picture.trailingAnchor.constraint(equalTo: side.leadingAnchor, constant: -20),
         picture.bottomAnchor.constraint(equalTo: line.topAnchor, constant: -20),
         side.topAnchor.constraint(equalTo: back.topAnchor),
         side.bottomAnchor.constraint(equalTo: line.topAnchor),
         side.widthAnchor.constraint(equalToConstant: 1),
         side.trailingAnchor.constraint(equalTo: details.leadingAnchor),
         details.topAnchor.constraint(equalTo: back.topAnchor),
         details.trailingAnchor.constraint(equalTo: back.trailingAnchor),
         details.widthAnchor.constraint(equalToConstant: 250),
         details.bottomAnchor.constraint(equalTo: line.topAnchor),
         line.leadingAnchor.constraint(equalTo: back.leadingAnchor),
         line.trailingAnchor.constraint(equalTo: back.trailingAnchor),
         line.bottomAnchor.constraint(equalTo: scroll.topAnchor),
         scroll.leadingAnchor.constraint(equalTo: back.leadingAnchor),
         scroll.trailingAnchor.constraint(equalTo: back.trailingAnchor),
         scroll.bottomAnchor.constraint(equalTo: back.bottomAnchor),
         scroll.heightAnchor.constraint(equalToConstant: 88),
      ])
      view = back
   }

   func show(_ items: [FileItem], isNewPlace: Bool) {
      self.items = items
      strip.reloadData()
      let shouldPickFirst = browser?.selectedPaths.isEmpty == true && !items.isEmpty
      if shouldPickFirst { browser?.selectionChanged([items[0].path]) }
      select(browser?.selectedPaths ?? [])
   }

   func select(_ paths: [String]) {
      let wanted = Set(paths)
      let indexes = items.indices.filter { wanted.contains(items[$0].path) }.map { IndexPath(item: $0, section: 0) }
      strip.selectionIndexPaths = Set(indexes)
      if let first = indexes.first { strip.scrollToItems(at: [first], scrollPosition: .nearestVerticalEdge) }
      preview(indexes.first.map { items[$0.item] })
   }

   private func preview(_ item: FileItem?) {
      details.show(item)
      if item == shown { return }
      shown = item
      loading?.cancel()
      picture.image = item.map(Icons.icon)
      guard let item else { return }

      loading = Task {
         let image = await Thumbnails.load(for: item, side: 1024)
         let isCurrent = !Task.isCancelled && shown == item
         if let image, isCurrent { picture.image = image }
      }
   }

   func collectionView(_ view: NSCollectionView, numberOfItemsInSection section: Int) -> Int { items.count }

   func collectionView(_ view: NSCollectionView, itemForRepresentedObjectAt index: IndexPath) -> NSCollectionViewItem {
      let cell = view.makeItem(withIdentifier: StripCell.identifier, for: index)
      (cell as? StripCell)?.show(items[index.item])
      return cell
   }

   func collectionView(_ view: NSCollectionView, didSelectItemsAt indexes: Set<IndexPath>) { report() }
   func collectionView(_ view: NSCollectionView, didDeselectItemsAt indexes: Set<IndexPath>) { report() }

   private func report() {
      let chosen = strip.selectionIndexPaths.sorted().map { items[$0.item] }
      browser?.selectionChanged(chosen.map(\.path))
      preview(chosen.first)
   }

   func collectionView(_ view: NSCollectionView, pasteboardWriterForItemAt index: IndexPath) -> NSPasteboardWriting? {
      items[index.item].url as NSURL
   }
}
