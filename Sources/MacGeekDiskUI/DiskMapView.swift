import AppKit
import MacGeekDisk

/// One item of the map for VoiceOver and for scripts. Pressing it opens a folder or selects a file.
private nonisolated final class MapItemElement: NSAccessibilityElement {
   private let frame: @MainActor @Sendable () -> NSRect
   private let press: @MainActor @Sendable () -> Void

   @MainActor
   init(_ node: NodeID, in map: DiskMapView, label: String, isFolder: Bool) {
      frame = { [weak map] in map?.screenFrame(of: node) ?? .zero }
      press = { [weak map] in map?.press(node) }
      super.init()
      setAccessibilityParent(map)
      setAccessibilityRole(.button)
      setAccessibilityEnabled(true)
      setAccessibilityLabel(label)
      setAccessibilityHelp(isFolder ? "Folder. Press to look inside." : "Press to select.")
   }

   override func accessibilityFrame() -> NSRect {
      let frame = frame
      return MainActor.assumeIsolated { frame() }
   }

   override func accessibilityPerformPress() -> Bool {
      let press = press
      MainActor.assumeIsolated { press() }
      return true
   }
}

/// A map of any size tree that can be clicked, zoomed and rearranged by dragging.
public final class DiskMapView: NSView {
   public var onSelect: (NodeID?) -> Void = { _ in }
   public var onHover: (NodeID?) -> Void = { _ in }
   public var onFocus: (NodeID) -> Void = { _ in }
   public var onOpen: (NodeID) -> Void = { _ in }
   public var onMove: ((_ item: NodeID, _ folder: NodeID) -> Void)?
   public var onPreview: () -> Void = {}
   public var menuForNode: (NodeID) -> NSMenu? = { _ in nil }
   public var isChanged: (NodeID) -> Bool = { _ in false }

   public private(set) var tree: (any SizeTree)?
   public private(set) var focus: NodeID = 0
   public var style = MapStyle.treemap { didSet { if style != oldValue { rebuild(animated: true) } } }
   public var selection: NodeID? { didSet { if selection != oldValue { updateOverlay() } } }

   private var cells: [MapCell] = []
   private var segments: [RingSegment] = []
   private var hovered: NodeID?
   private var dropTarget: NodeID?
   private var pressed: (node: NodeID, point: CGPoint)?
   private var isDragging = false
   private let picture = CALayer()
   private let outline = CAShapeLayer()
   private let dropOutline = CAShapeLayer()
   private var drawnSize = CGSize.zero
   private var elements: [MapItemElement]?
   private let elementLimit = 24

   public override init(frame: NSRect) {
      super.init(frame: frame)
      wantsLayer = true
      layerContentsRedrawPolicy = .never
      outline.fillColor = nil
      outline.lineWidth = 3
      dropOutline.lineWidth = 3
      for part in [picture, outline, dropOutline] { layer?.addSublayer(part) }
      setAccessibilityElement(true)
      setAccessibilityRole(.group)
      setAccessibilityLabel("Disk map")
   }

   public required init?(coder: NSCoder) { nil }

   public override var isFlipped: Bool { true }
   public override var acceptsFirstResponder: Bool { true }

   public func show(_ tree: any SizeTree, focus: NodeID? = nil) {
      let next = focus ?? tree.root
      let isNewPlace = next != self.focus
      let isSameScan = (tree as? DiskTree).map { $0 === self.tree as? DiskTree } ?? false
      let isAlreadyDrawn = isSameScan && !isNewPlace && picture.contents != nil
      if isAlreadyDrawn { return }

      self.tree = tree
      self.focus = next
      hovered = nil
      rebuild(animated: isNewPlace)
   }

   public func zoom(to node: NodeID) {
      guard let tree, tree.isFolder(node), node != focus else { return }
      focus = node
      selection = nil
      rebuild(animated: true)
      onFocus(node)
   }

   public func zoomOut() {
      guard let tree, let above = tree.parent(of: focus) else { return }
      let previous = focus
      zoom(to: above)
      selection = previous
      onSelect(previous)
   }

   public override func layout() {
      super.layout()
      if bounds.size != drawnSize { rebuild(animated: false) }
   }

   public override func viewDidChangeEffectiveAppearance() {
      super.viewDidChangeEffectiveAppearance()
      rebuild(animated: false)
   }

   public override func viewDidChangeBackingProperties() {
      super.viewDidChangeBackingProperties()
      rebuild(animated: false)
   }

   private var ringWidth: CGFloat {
      (min(bounds.width, bounds.height) / 2 - 8) / CGFloat(SunburstLayout().rings + 1)
   }

   private var center: CGPoint { CGPoint(x: bounds.midX, y: bounds.midY) }

   private func rebuild(animated: Bool) {
      drawnSize = bounds.size
      guard let tree, bounds.width > 20, bounds.height > 20 else { return }

      let shapes = MapRenderer.Shapes(of: tree, from: focus, style: style, size: bounds.size)
      switch shapes {
      case .cells(let made): (cells, segments) = (made, [])
      case .segments(let made): (cells, segments) = ([], made)
      }

      let scale = window?.backingScaleFactor ?? 2
      let image = MapRenderer.picture(
         of: tree, shapes: shapes, size: bounds.size, scale: scale, isDark: MapPalette(effectiveAppearance).isDark,
         isChanged: isChanged)

      CATransaction.begin()
      CATransaction.setDisableActions(true)
      let shouldFade = animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
      if shouldFade {
         let fade = CATransition()
         fade.duration = 0.18
         picture.add(fade, forKey: "contents")
      }
      picture.contentsScale = scale
      picture.frame = bounds
      picture.contents = image
      CATransaction.commit()
      updateOverlay()
      elements = nil
      setAccessibilityValue("\(tree.name(of: focus)), \(SizeText.short(tree.size(of: focus)))")
      NSAccessibility.post(element: self, notification: .layoutChanged)
   }

   public override func accessibilityChildren() -> [Any]? {
      if let elements { return elements }
      guard let tree else { return [] }

      let made = tree.childrenBySize(of: focus).prefix(elementLimit).filter { tree.size(of: $0) > 0 }.map { node in
         MapItemElement(
            node, in: self, label: "\(tree.name(of: node)), \(SizeText.short(tree.size(of: node)))", isFolder: tree.isFolder(node))
      }
      elements = made
      return made
   }

   fileprivate func screenFrame(of node: NodeID) -> NSRect {
      guard let window, let box = shape(of: node)?.boundingBox else { return .zero }
      return window.convertToScreen(convert(box, to: nil))
   }

   fileprivate func press(_ node: NodeID) {
      guard let tree, shape(of: node) != nil else { return }
      if tree.isFolder(node) { zoom(to: node) } else { select(node) }
   }

   private func shape(of node: NodeID) -> CGPath? {
      if style == .treemap {
         guard let cell = cells.first(where: { $0.node == node }) else { return nil }
         return CGPath(rect: cell.rect.insetBy(dx: 1.5, dy: 1.5), transform: nil)
      }

      guard let segment = segments.first(where: { $0.node == node }) else { return nil }
      return MapRenderer.path(for: segment, center: center, ringWidth: ringWidth)
   }

   private func updateOverlay() {
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      let marked = selection ?? hovered
      outline.path = marked.flatMap(shape)
      let color = selection == nil ? NSColor.labelColor.withAlphaComponent(0.55) : NSColor.controlAccentColor
      effectiveAppearance.performAsCurrentDrawingAppearance {
         outline.strokeColor = color.cgColor
         dropOutline.strokeColor = NSColor.controlAccentColor.cgColor
         dropOutline.fillColor = NSColor.controlAccentColor.withAlphaComponent(0.25).cgColor
      }
      dropOutline.path = dropTarget.flatMap(shape)
      CATransaction.commit()
   }

   public func node(at point: CGPoint) -> NodeID? {
      if style == .treemap { return cells.last { $0.rect.contains(point) }?.node }

      let offset = CGPoint(x: point.x - center.x, y: point.y - center.y)
      let ring = Int(hypot(offset.x, offset.y) / max(1, ringWidth))
      var turn = (atan2(offset.y, offset.x) + .pi / 2) / (2 * .pi)
      if turn < 0 { turn += 1 }
      return segments.first { $0.depth == ring && $0.start <= turn && turn < $0.end }?.node
   }

   private func point(of event: NSEvent) -> CGPoint { convert(event.locationInWindow, from: nil) }

   public override func updateTrackingAreas() {
      super.updateTrackingAreas()
      trackingAreas.forEach(removeTrackingArea)
      addTrackingArea(NSTrackingArea(
         rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
   }

   public override func mouseMoved(with event: NSEvent) { hover(node(at: point(of: event))) }
   public override func mouseExited(with event: NSEvent) { hover(nil) }

   private func hover(_ node: NodeID?) {
      if node == hovered { return }
      hovered = node
      if selection == nil { updateOverlay() }
      onHover(node)
   }

   public override func mouseDown(with event: NSEvent) {
      window?.makeFirstResponder(self)
      let place = point(of: event)
      guard let node = node(at: place) else {
         select(nil)
         return
      }

      if event.clickCount == 2 {
         open(node)
         return
      }

      let isBackground = node == focus
      select(isBackground ? nil : node)
      pressed = isBackground ? nil : (node, place)
   }

   public override func mouseDragged(with event: NSEvent) {
      guard let pressed, let tree, onMove != nil else { return }
      let place = point(of: event)
      isDragging = isDragging || hypot(place.x - pressed.point.x, place.y - pressed.point.y) > 5
      guard isDragging else { return }

      NSCursor.closedHand.set()
      let target = folder(at: place, for: pressed.node, in: tree)
      if target != dropTarget {
         dropTarget = target
         updateOverlay()
      }
   }

   public override func mouseUp(with event: NSEvent) {
      let moved = pressed?.node
      let target = dropTarget
      let shouldMove = isDragging && moved != nil && target != nil
      pressed = nil
      isDragging = false
      dropTarget = nil
      NSCursor.arrow.set()
      updateOverlay()
      if shouldMove { onMove?(moved!, target!) }
   }

   private func folder(at point: CGPoint, for item: NodeID, in tree: any SizeTree) -> NodeID? {
      guard var target = node(at: point) else { return nil }
      if !tree.isFolder(target) { target = tree.parent(of: target) ?? tree.root }

      var above: NodeID? = target
      while let here = above {
         if here == item { return nil }
         above = tree.parent(of: here)
      }

      return target == tree.parent(of: item) ? nil : target
   }

   public override func menu(for event: NSEvent) -> NSMenu? {
      guard let node = node(at: point(of: event)), node != focus else { return nil }
      select(node)
      return menuForNode(node)
   }

   private func select(_ node: NodeID?) {
      selection = node
      onSelect(node)
   }

   private func open(_ node: NodeID) {
      guard let tree else { return }
      if tree.isFolder(node) { zoom(to: node) } else { onOpen(node) }
   }

   public override func keyDown(with event: NSEvent) {
      let isCommand = event.modifierFlags.contains(.command)

      switch event.specialKey {
      case .upArrow where isCommand: zoomOut()
      case .downArrow where isCommand: selection.map(open)
      case .upArrow: step(.up)
      case .downArrow: step(.down)
      case .leftArrow: step(.left)
      case .rightArrow: step(.right)
      case .carriageReturn, .enter: selection.map(open)
      default:
         if event.charactersIgnoringModifiers == " " { onPreview() }
         else if event.keyCode == 53 { zoomOut() }
         else { super.keyDown(with: event) }
      }
   }

   /// Moves to the block that lies in the direction of the arrow. Rings go around, from large to small.
   private func step(_ direction: Direction) {
      guard let tree else { return }
      let folder = selection.flatMap(tree.parent(of:)) ?? focus
      let items = tree.childrenBySize(of: folder)
      guard let selection, let place = items.firstIndex(of: selection) else {
         if let largest = items.first { select(largest) }
         return
      }

      if style == .sunburst {
         let next = place + (direction == .right || direction == .down ? 1 : -1)
         if items.indices.contains(next) { select(items[next]) }
         return
      }

      let siblings = Set(items)
      let drawn = cells.filter { siblings.contains($0.node) }
      guard let current = drawn.first(where: { $0.node == selection }) else { return }
      let others = drawn.filter { $0.node != selection }
      if let next = direction.nearest(to: current.rect, among: others.map(\.rect)) { select(others[next].node) }
   }
}
