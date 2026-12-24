import AppKit
import MacGeekDisk
import MacGeekDiskUI

private final class LegendView: NSStackView {
   override func viewDidChangeEffectiveAppearance() {
      super.viewDidChangeEffectiveAppearance()
      show(MapPalette(effectiveAppearance))
   }

   func show(_ palette: MapPalette) {
      let kinds = FileKind.allCases.filter { $0 != .folder }
      setViews(kinds.map { kind in
         let text = NSTextField(labelWithString: kind.title)
         text.font = .systemFont(ofSize: 11)
         text.textColor = .secondaryLabelColor
         let entry = NSStackView(views: [NSImageView(image: Tags.dot(palette.color(for: kind), side: 10)), text])
         entry.spacing = 4
         return entry
      }, in: .leading)
      spacing = 12
      setClippingResistancePriority(.init(1), for: .horizontal)
   }
}

/// Finder's fifth view: the space each item takes.
final class MapViewController: NSViewController, FileViewing {
   private weak var browser: Browser?
   private let map = DiskMapView()
   private let style = NSSegmentedControl(labels: ["Blocks", "Rings"], trackingMode: .selectOne, target: nil, action: nil)
   private let facts = NSTextField(labelWithString: "")
   private let legend = LegendView()
   private let waiting = NSStackView()
   private let count = NSTextField(labelWithString: "")
   private let rescan = NSButton(title: "Scan Again", target: nil, action: nil)
   private let up = NSButton(
      image: NSImage(systemSymbolName: "arrow.up", accessibilityDescription: "Enclosing folder") ?? NSImage(), target: nil, action: nil)
   private let spinner = NSProgressIndicator()
   private let stop = NSButton(title: "Stop", target: nil, action: nil)
   private var timer: Timer?
   private var scanning: Task<Void, Never>?
   private var folder: String?

   init(browser: Browser) {
      self.browser = browser
      super.init(nibName: nil, bundle: nil)
   }

   required init?(coder: NSCoder) { nil }

   override func loadView() {
      let back = NSView()
      style.selectedSegment = 0
      style.target = self
      style.action = #selector(styleChanged)
      rescan.target = self
      rescan.action = #selector(scanAgain)
      up.target = self
      up.action = #selector(goUp)
      facts.font = .systemFont(ofSize: 12)
      facts.lineBreakMode = .byTruncatingMiddle
      facts.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
      facts.setContentHuggingPriority(.init(1), for: .horizontal)

      let bar = NSStackView(views: [up, style, facts, rescan])
      bar.spacing = 10
      spinner.style = .spinning
      spinner.isDisplayedWhenStopped = false
      stop.target = self
      stop.action = #selector(stopScan)
      count.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
      count.textColor = .secondaryLabelColor
      waiting.orientation = .vertical
      waiting.spacing = 12
      waiting.setViews([spinner, count, stop], in: .center)
      waiting.detachesHiddenViews = true
      waiting.isHidden = true

      for part in [bar, map, legend, waiting] {
         part.translatesAutoresizingMaskIntoConstraints = false
         back.addSubview(part)
      }

      NSLayoutConstraint.activate([
         bar.topAnchor.constraint(equalTo: back.safeAreaLayoutGuide.topAnchor, constant: 10),
         bar.leadingAnchor.constraint(equalTo: back.leadingAnchor, constant: 14),
         bar.trailingAnchor.constraint(equalTo: back.trailingAnchor, constant: -14),
         map.topAnchor.constraint(equalTo: bar.bottomAnchor, constant: 10),
         map.leadingAnchor.constraint(equalTo: bar.leadingAnchor),
         map.trailingAnchor.constraint(equalTo: bar.trailingAnchor),
         legend.topAnchor.constraint(equalTo: map.bottomAnchor, constant: 8),
         legend.leadingAnchor.constraint(equalTo: bar.leadingAnchor),
         legend.trailingAnchor.constraint(lessThanOrEqualTo: bar.trailingAnchor),
         legend.bottomAnchor.constraint(equalTo: back.bottomAnchor, constant: -8),
         legend.heightAnchor.constraint(equalToConstant: 16),
         waiting.centerXAnchor.constraint(equalTo: map.centerXAnchor),
         waiting.centerYAnchor.constraint(equalTo: map.centerYAnchor),
      ])
      view = back
      connect()
   }

   private func connect() {
      map.onSelect = { [weak self] node in
         guard let self else { return }
         browser?.selectionChanged(node.map { [self.path($0)] } ?? [])
         describe(node)
      }
      map.onHover = { [weak self] node in self?.describe(node ?? self?.map.selection) }
      map.onFocus = { [weak self] node in
         guard let self else { return }
         folder = path(node)
         browser?.go(to: .folder(path(node)))
      }
      map.onOpen = { [weak self] _ in self?.browser?.openSelection() }
      map.onPreview = { [weak self] in self?.browser?.togglePreview(nil) }
      map.menuForNode = { [weak self] _ in self?.browser?.itemMenu() }
      map.onMove = { [weak self] item, target in
         guard let self else { return }
         browser?.transfer([path(item)], into: path(target), copying: false)
      }
   }

   override func viewWillAppear() {
      super.viewWillAppear()
      legend.show(MapPalette(view.effectiveAppearance))
   }

   private func path(_ node: NodeID) -> String { map.tree?.path(of: node) ?? "" }

   func show(_ items: [FileItem], isNewPlace: Bool) {
      guard let folder = browser?.place.folder else {
         leave()
         facts.stringValue = ""
         tell("Open a folder or a disk to see its map.")
         return
      }

      let isBeingScanned = scanning != nil && self.folder == folder && browser?.plan == nil
      if isBeingScanned { return }
      leave()

      if let session = browser?.plan {
         map.isChanged = { session.tree.isChanged($0) }
         display(session.tree, at: folder)
         return
      }

      map.isChanged = { _ in false }
      if let known = ScanStore.shared.tree(containing: folder) { display(known, at: folder) } else { scan(folder) }
   }

   private func display(_ tree: any SizeTree, at folder: String) {
      let shown = folder == "/" ? tree.rootPath : folder
      let selected = map.selection.flatMap { map.tree?.path(of: $0) }
      let focus = tree.node(at: shown) ?? tree.root
      self.folder = folder
      waiting.isHidden = true
      map.isHidden = false
      if tree.size(of: focus) == 0 {
         facts.stringValue = "\(tree.name(of: focus))   \(SizeText.short(0))"
         tell("Nothing here takes any space.")
      }
      map.show(tree, focus: focus)
      map.selection = selected.flatMap(tree.node(at:))
      describe(map.selection)
   }

   private func scan(_ folder: String) {
      self.folder = folder
      map.isHidden = true
      waiting.isHidden = true
      facts.stringValue = "Measuring \(Place.name(of: folder))"
      rescan.isEnabled = false
      timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
         MainActor.assumeIsolated { self?.updateCount() }
      }

      scanning = Task { [weak self] in
         let result: Result<DiskTree, Error>
         do { result = .success(try await ScanStore.shared.scan(folder)) } catch { result = .failure(error) }
         guard !Task.isCancelled, let self else { return }

         leave()
         switch result {
         case .success(let tree): display(tree, at: folder)
         case .failure(let error):
            facts.stringValue = Place.name(of: folder)
            tell(error.localizedDescription)
         }
      }
   }

   /// Ends the wait for a scan. Another window that waits for the same scan still gets it.
   func leave() {
      scanning?.cancel()
      scanning = nil
      timer?.invalidate()
      timer = nil
      spinner.stopAnimation(nil)
      rescan.isEnabled = true
   }

   private func updateCount() {
      guard let folder, let progress = ScanStore.shared.progress(of: folder) else { return }
      if waiting.isHidden {
         spinner.startAnimation(nil)
         stop.isHidden = false
         waiting.isHidden = false
      }
      count.stringValue = "\(progress.entries.formatted()) items, \(SizeText.short(progress.allocated))"
   }

   private func tell(_ message: String) {
      map.isHidden = true
      stop.isHidden = true
      count.stringValue = message
      waiting.isHidden = false
   }

   private func describe(_ node: NodeID?) {
      guard let tree = map.tree, !map.isHidden else { return }
      let shown = node ?? map.focus
      let size = tree.size(of: shown)
      let whole = tree.size(of: map.focus)
      var parts = [tree.name(of: shown), SizeText.short(size)]
      if shown != map.focus && whole > 0 { parts.append((Double(size) / Double(whole)).formatted(.percent.precision(.fractionLength(1)))) }
      if tree.isFolder(shown) { parts.append("\(tree.fileCount(of: shown).formatted()) files") }
      if tree.isUnread(shown) { parts.append("could not be read completely") }
      facts.stringValue = parts.joined(separator: "   ")
   }

   func select(_ paths: [String]) {
      guard let tree = map.tree else { return }
      map.selection = paths.first.flatMap(tree.node(at:))
      describe(map.selection)
   }

   @objc private func styleChanged() { map.style = style.selectedSegment == 0 ? .treemap : .sunburst }
   @objc private func goUp() { browser?.goUp(nil) }
   @objc private func stopScan() { if let folder { ScanStore.shared.stop(folder) } }

   @objc private func scanAgain() {
      guard let folder, browser?.plan == nil else { return }
      leave()
      ScanStore.shared.forget(folder)
      scan(folder)
   }
}
