import CoreGraphics
import Foundation

public struct MapCell: Sendable, Equatable {
   public let node: NodeID
   public let rect: CGRect
   public let depth: Int
   public let isFolder: Bool
   public let hasHeader: Bool
}

public enum Direction: Sendable {
   case up, down, left, right

   /// The rectangle that lies on this side of another one and is closest to it.
   public func nearest(to start: CGRect, among others: [CGRect]) -> Int? {
      var best: (place: Int, distance: CGFloat)?

      for (place, rect) in others.enumerated() {
         let isSideways = self == .left || self == .right
         let ahead = switch self {
         case .up: start.minY - rect.maxY
         case .down: rect.minY - start.maxY
         case .left: start.minX - rect.maxX
         case .right: rect.minX - start.maxX
         }
         if ahead < -1 { continue }

         let aside = isSideways
            ? max(0, rect.minY - start.maxY, start.minY - rect.maxY)
            : max(0, rect.minX - start.maxX, start.minX - rect.maxX)
         let drift = isSideways ? abs(rect.midY - start.midY) : abs(rect.midX - start.midX)
         let distance = max(0, ahead) + aside * 4 + drift / 100
         if distance < best?.distance ?? .infinity { best = (place, distance) }
      }

      return best?.place
   }
}

/// Squarified treemap (Bruls, Huizing, van Wijk). Area is proportional to size.
public struct TreemapLayout: Sendable {
   public var headerHeight: CGFloat = 18
   public var padding: CGFloat = 2
   public var minimumArea: CGFloat = 12
   public var maximumDepth = 32

   public init() {}

   public func cells<Tree: SizeTree>(for tree: Tree, from node: NodeID, in bounds: CGRect) -> [MapCell] {
      var cells: [MapCell] = []
      let isDrawable = bounds.width > 0 && bounds.height > 0
      guard isDrawable else { return cells }

      place(node, in: bounds, depth: 0, tree: tree, cells: &cells)
      return cells
   }

   private func place<Tree: SizeTree>(_ node: NodeID, in rect: CGRect, depth: Int, tree: Tree, cells: inout [MapCell]) {
      let isFolder = tree.isFolder(node)
      let fitsHeader = rect.width >= 44 && rect.height >= headerHeight * 2
      let hasHeader = isFolder && depth > 0 && fitsHeader
      cells.append(MapCell(node: node, rect: rect, depth: depth, isFolder: isFolder, hasHeader: hasHeader))

      let isTooSmall = rect.width < 6 || rect.height < 6
      let shouldStop = !isFolder || isTooSmall || depth >= maximumDepth
      if shouldStop { return }

      let edge = min(rect.width, rect.height) > 24 ? padding : 0.5
      var inner = depth == 0 ? rect : rect.insetBy(dx: edge, dy: edge)
      if hasHeader {
         inner.origin.y += headerHeight - edge
         inner.size.height -= headerHeight - edge
      }

      let total = tree.size(of: node)
      let hasRoom = inner.width > 1 && inner.height > 1 && total > 0
      guard hasRoom else { return }

      let areaPerByte = inner.width * inner.height / CGFloat(total)
      let shown = tree.childrenBySize(of: node).prefix { CGFloat(tree.size(of: $0)) * areaPerByte >= minimumArea }
      let areas = shown.map { CGFloat(tree.size(of: $0)) * areaPerByte }

      for (child, childRect) in zip(shown, Self.squarify(areas, in: inner)) {
         place(child, in: childRect, depth: depth + 1, tree: tree, cells: &cells)
      }
   }

   /// `areas` must be in descending order and add up to no more than the area of `bounds`.
   public static func squarify(_ areas: [CGFloat], in bounds: CGRect) -> [CGRect] {
      var rects: [CGRect] = []
      rects.reserveCapacity(areas.count)
      var free = bounds
      var start = 0

      while start < areas.count {
         let side = min(free.width, free.height)
         guard side > 0 else {
            rects.append(contentsOf: repeatElement(CGRect(origin: free.origin, size: .zero), count: areas.count - start))
            break
         }

         var end = start + 1
         var sum = areas[start]
         var worst = worstRatio(largest: areas[start], smallest: areas[start], sum: sum, side: side)

         while end < areas.count {
            let nextSum = sum + areas[end]
            let next = worstRatio(largest: areas[start], smallest: areas[end], sum: nextSum, side: side)
            if next > worst { break }
            sum = nextSum
            worst = next
            end += 1
         }

         let thickness = sum / side
         let isColumn = free.width >= free.height
         var offset: CGFloat = 0

         for area in areas[start..<end] {
            let length = area / thickness
            rects.append(isColumn
               ? CGRect(x: free.minX, y: free.minY + offset, width: thickness, height: length)
               : CGRect(x: free.minX + offset, y: free.minY, width: length, height: thickness))
            offset += length
         }

         if isColumn {
            free = CGRect(x: free.minX + thickness, y: free.minY, width: max(0, free.width - thickness), height: free.height)
         } else {
            free = CGRect(x: free.minX, y: free.minY + thickness, width: free.width, height: max(0, free.height - thickness))
         }

         start = end
      }

      return rects
   }

   private static func worstRatio(largest: CGFloat, smallest: CGFloat, sum: CGFloat, side: CGFloat) -> CGFloat {
      guard smallest > 0 else { return .infinity }

      let sideSquared = side * side
      let sumSquared = sum * sum
      return max(sideSquared * largest / sumSquared, sumSquared / (sideSquared * smallest))
   }
}

public struct RingSegment: Sendable, Equatable {
   public let node: NodeID
   public let depth: Int
   public let start: Double
   public let end: Double
   public let isFolder: Bool
}

/// Rings around a center. Angles are fractions of a full turn, clockwise from the top.
public struct SunburstLayout: Sendable {
   public var rings = 6
   public var minimumShare = 0.0015

   public init() {}

   public func segments<Tree: SizeTree>(for tree: Tree, from node: NodeID) -> [RingSegment] {
      var segments: [RingSegment] = []
      guard tree.size(of: node) > 0 else { return segments }

      var waiting = [(node: node, depth: 0, start: 0.0, end: 1.0)]
      while let next = waiting.popLast() {
         segments.append(RingSegment(
            node: next.node, depth: next.depth, start: next.start, end: next.end, isFolder: tree.isFolder(next.node)))

         let total = Double(tree.size(of: next.node))
         let isLeaf = next.depth == rings || !tree.isFolder(next.node) || total == 0
         if isLeaf { continue }

         var start = next.start
         for child in tree.childrenBySize(of: next.node) {
            let share = (next.end - next.start) * Double(tree.size(of: child)) / total
            if share < minimumShare { break }
            waiting.append((child, next.depth + 1, start, start + share))
            start += share
         }
      }

      return segments
   }
}
