import AppKit
import MacGeekDisk

public enum MapStyle: String, CaseIterable, Sendable {
   case treemap, sunburst
}

public struct MapPalette {
   public let isDark: Bool

   public init(isDark: Bool) { self.isDark = isDark }

   public init(_ appearance: NSAppearance) {
      isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
   }

   public var surface: NSColor { isDark ? Self.hex(0x191919) : Self.hex(0xffffff) }
   public var ink: NSColor { isDark ? Self.hex(0xefefef) : Self.hex(0x191919) }
   public var secondaryInk: NSColor { isDark ? Self.hex(0x9c9c9c) : Self.hex(0x666666) }

   public func folder(depth: Int) -> NSColor {
      let step = CGFloat(min(depth, 6)) * 0.022
      return NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)
         .blended(withFraction: isDark ? 0.12 + step : 0.96 - step, of: .white) ?? surface
   }

   public func color(for kind: FileKind) -> NSColor {
      switch kind {
      case .image: isDark ? Self.hex(0x338ced) : Self.hex(0x257de0)
      case .video: isDark ? Self.hex(0xe76624) : Self.hex(0xf47230)
      case .audio: isDark ? Self.hex(0x00a888) : Self.hex(0x00b894)
      case .document: isDark ? Self.hex(0xd28e05) : Self.hex(0xf2a600)
      case .archive: isDark ? Self.hex(0xe24d8b) : Self.hex(0xee7fac)
      case .code: isDark ? Self.hex(0x0aac23) : Self.hex(0x008a17)
      case .application: isDark ? Self.hex(0x9887ef) : Self.hex(0x6a4ce2)
      case .other: isDark ? Self.hex(0x6b6b6b) : Self.hex(0x9a9a9a)
      case .folder: isDark ? Self.hex(0x4a4a4a) : Self.hex(0xc4c4c4)
      }
   }

   /// White where it can be read on this color, near black elsewhere.
   public func label(on color: NSColor) -> NSColor {
      1.05 / (Self.luminance(color) + 0.05) >= 4 ? .white : Self.hex(0x0b0b0b)
   }

   private static func luminance(_ color: NSColor) -> CGFloat {
      guard let color = color.usingColorSpace(.sRGB) else { return 0 }
      let parts = [color.redComponent, color.greenComponent, color.blueComponent].map {
         $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4)
      }
      return 0.2126 * parts[0] + 0.7152 * parts[1] + 0.0722 * parts[2]
   }

   private static func hex(_ value: Int) -> NSColor {
      NSColor(
         srgbRed: CGFloat(value >> 16 & 255) / 255,
         green: CGFloat(value >> 8 & 255) / 255,
         blue: CGFloat(value & 255) / 255,
         alpha: 1)
   }
}

/// Draws a map into the current flipped graphics context. The view and the picture export share it.
public struct MapRenderer {
   public var palette: MapPalette
   public var isChanged: (NodeID) -> Bool = { _ in false }

   public init(palette: MapPalette) { self.palette = palette }

   public func draw(_ cells: [MapCell], of tree: any SizeTree, in context: CGContext) {
      for cell in cells {
         let kind = cell.isFolder ? FileKind.folder : tree.kind(of: cell.node)
         let color = cell.isFolder ? palette.folder(depth: cell.depth) : palette.color(for: kind)
         let isLarge = min(cell.rect.width, cell.rect.height) > 8
         let body = isLarge && !cell.isFolder ? cell.rect.insetBy(dx: 0.5, dy: 0.5) : cell.rect

         context.setFillColor(color.cgColor)
         if isLarge && cell.depth > 0 {
            context.addPath(CGPath(roundedRect: body, cornerWidth: 3, cornerHeight: 3, transform: nil))
            context.fillPath()
         } else {
            context.fill(body)
         }

         if isChanged(cell.node) {
            context.setStrokeColor(NSColor.controlAccentColor.cgColor)
            context.setLineWidth(2)
            context.stroke(cell.rect.insetBy(dx: 1, dy: 1))
         }

         drawLabel(for: cell, on: color, tree: tree)
      }
   }

   private func drawLabel(for cell: MapCell, on color: NSColor, tree: any SizeTree) {
      let isUnlabelledFolder = cell.isFolder && !cell.hasHeader
      let isTooSmall = cell.rect.width < 44 || cell.rect.height < 17
      if isUnlabelledFolder || isTooSmall { return }

      let ink = cell.isFolder ? palette.ink : palette.label(on: color)
      let font = NSFont.systemFont(ofSize: 11, weight: cell.isFolder ? .semibold : .regular)
      let line = CGRect(x: cell.rect.minX + 5, y: cell.rect.minY + 2, width: cell.rect.width - 10, height: 15)
      let size = SizeText.short(tree.size(of: cell.node))
      let name = tree.name(of: cell.node)

      if cell.isFolder {
         var nameLine = line
         if line.width < 110 {
            draw(name, in: nameLine, font: font, ink: ink)
            return
         }

         let sizeWidth = draw(size, in: line, font: .systemFont(ofSize: 10), ink: palette.secondaryInk, alignment: .right)
         nameLine.size.width = max(0, line.width - sizeWidth - 6)
         draw(name, in: nameLine, font: font, ink: ink)
         return
      }

      draw(name, in: line, font: font, ink: ink)
      if cell.rect.height > 34 { draw(size, in: line.offsetBy(dx: 0, dy: 14), font: .systemFont(ofSize: 10), ink: ink) }
   }

   @discardableResult
   private func draw(
      _ text: String, in rect: CGRect, font: NSFont, ink: NSColor, alignment: NSTextAlignment = .left
   ) -> CGFloat {
      let style = NSMutableParagraphStyle()
      style.lineBreakMode = .byTruncatingMiddle
      style.alignment = alignment
      let shown = NSAttributedString(
         string: text, attributes: [.font: font, .foregroundColor: ink, .paragraphStyle: style])
      let width = ceil(shown.size().width)
      if width > rect.width && rect.width < 24 { return 0 }

      shown.draw(with: rect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
      return min(width, rect.width)
   }

   public func draw(
      _ segments: [RingSegment], of tree: any SizeTree, in context: CGContext, center: CGPoint, ringWidth: CGFloat
   ) {
      for segment in segments {
         let path = Self.path(for: segment, center: center, ringWidth: ringWidth)
         let kind = segment.isFolder ? branchKind(of: segment.node, tree: tree) : tree.kind(of: segment.node)
         let fade = segment.isFolder ? 0.82 - CGFloat(segment.depth) * 0.06 : 1
         let blended = palette.color(for: kind).blended(withFraction: 1 - fade, of: palette.surface)
         let color = segment.depth == 0 ? palette.folder(depth: 1) : blended ?? palette.color(for: kind)
         context.addPath(path)
         context.setFillColor(color.cgColor)
         context.fillPath()
         context.addPath(path)
         context.setStrokeColor(palette.surface.cgColor)
         context.setLineWidth(1)
         context.strokePath()

         let middle = (segment.start + segment.end) / 2 * 2 * .pi - .pi / 2
         let radius = ringWidth * (CGFloat(segment.depth) + 0.5)
         let arcLength = CGFloat(segment.end - segment.start) * 2 * .pi * radius
         let across = max(0.01, abs(cos(middle)))
         let along = max(0.01, abs(sin(middle)))
         let width = min(ringWidth / across, arcLength / along, ringWidth * 1.6) - 10
         let height = min(ringWidth / along, arcLength / across)
         let hasRoom = segment.depth > 0 && width > 34 && height > 18
         if !hasRoom { continue }

         let point = CGPoint(x: center.x + cos(middle) * radius, y: center.y + sin(middle) * radius)
         let box = CGRect(x: point.x - width / 2, y: point.y - 7, width: width, height: 15)
         draw(tree.name(of: segment.node), in: box, font: .systemFont(ofSize: 10), ink: palette.label(on: color), alignment: .center)
      }

      let middle = CGRect(x: center.x - ringWidth + 8, y: center.y - 15, width: ringWidth * 2 - 16, height: 15)
      guard let first = segments.first else { return }
      draw(tree.name(of: first.node), in: middle, font: .systemFont(ofSize: 12, weight: .semibold), ink: palette.ink, alignment: .center)
      draw(
         SizeText.short(tree.size(of: first.node)), in: middle.offsetBy(dx: 0, dy: 16),
         font: .systemFont(ofSize: 11), ink: palette.secondaryInk, alignment: .center)
   }

   /// The kind of the largest file found by following the largest child down.
   private func branchKind(of node: NodeID, tree: any SizeTree) -> FileKind {
      var current = node
      for _ in 0..<24 {
         guard tree.isFolder(current) else { return tree.kind(of: current) }
         guard let largest = tree.children(of: current).max(by: { tree.size(of: $0) < tree.size(of: $1) }) else { break }
         current = largest
      }
      return .folder
   }

   public static func path(for segment: RingSegment, center: CGPoint, ringWidth: CGFloat) -> CGPath {
      let inner = CGFloat(segment.depth) * ringWidth
      let outer = inner + ringWidth
      let path = CGMutablePath()

      if segment.depth == 0 {
         path.addEllipse(in: CGRect(x: center.x - outer, y: center.y - outer, width: outer * 2, height: outer * 2))
         return path
      }

      let start = segment.start * 2 * .pi - .pi / 2
      let end = segment.end * 2 * .pi - .pi / 2
      path.addArc(center: center, radius: outer, startAngle: start, endAngle: end, clockwise: false)
      path.addArc(center: center, radius: inner, startAngle: end, endAngle: start, clockwise: true)
      path.closeSubpath()
      return path
   }

   public enum Shapes {
      case cells([MapCell])
      case segments([RingSegment])

      public init(of tree: any SizeTree, from node: NodeID, style: MapStyle, size: CGSize) {
         self = switch style {
         case .treemap: .cells(TreemapLayout().cells(for: tree, from: node, in: CGRect(origin: .zero, size: size)))
         case .sunburst: .segments(SunburstLayout().segments(for: tree, from: node))
         }
      }
   }

   /// A picture of the map without a window.
   public static func picture(
      of tree: any SizeTree, from node: NodeID, style: MapStyle, size: CGSize, scale: CGFloat = 2, isDark: Bool = false,
      isChanged: @escaping (NodeID) -> Bool = { _ in false }
   ) -> CGImage? {
      let shapes = Shapes(of: tree, from: node, style: style, size: size)
      return picture(of: tree, shapes: shapes, size: size, scale: scale, isDark: isDark, isChanged: isChanged)
   }

   public static func picture(
      of tree: any SizeTree, shapes: Shapes, size: CGSize, scale: CGFloat, isDark: Bool,
      isChanged: @escaping (NodeID) -> Bool
   ) -> CGImage? {
      let context = CGContext(
         data: nil, width: Int(size.width * scale), height: Int(size.height * scale), bitsPerComponent: 8, bytesPerRow: 0,
         space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
      guard let context else { return nil }

      var renderer = MapRenderer(palette: MapPalette(isDark: isDark))
      renderer.isChanged = isChanged
      let bounds = CGRect(origin: .zero, size: size)
      context.translateBy(x: 0, y: size.height * scale)
      context.scaleBy(x: scale, y: -scale)
      context.setFillColor(renderer.palette.surface.cgColor)
      context.fill(bounds)

      NSGraphicsContext.saveGraphicsState()
      NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
      defer { NSGraphicsContext.restoreGraphicsState() }

      switch shapes {
      case .cells(let cells): renderer.draw(cells, of: tree, in: context)
      case .segments(let segments):
         let ringWidth = (min(size.width, size.height) / 2 - 8) / CGFloat(SunburstLayout().rings + 1)
         renderer.draw(
            segments, of: tree, in: context,
            center: CGPoint(x: bounds.midX, y: bounds.midY), ringWidth: ringWidth)
      }

      return context.makeImage()
   }
}

public enum SizeText {
   public static func short(_ bytes: Int64) -> String {
      ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
   }
}
