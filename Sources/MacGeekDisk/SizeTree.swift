import Foundation

public typealias NodeID = Int

/// A tree of folders and files with sizes. A scanned disk and a planned one both conform,
/// so every layout and view works with either.
public protocol SizeTree: Sendable {
   var root: NodeID { get }
   func children(of node: NodeID) -> [NodeID]
   func parent(of node: NodeID) -> NodeID?
   func name(of node: NodeID) -> String
   func size(of node: NodeID) -> Int64
   func fileCount(of node: NodeID) -> Int
   func modified(of node: NodeID) -> Date?
   func isFolder(_ node: NodeID) -> Bool
   func isUnread(_ node: NodeID) -> Bool
   var rootPath: String { get }
}

extension SizeTree {
   public func path(of node: NodeID) -> String {
      var parts: [String] = []
      var current = node

      while let above = parent(of: current) {
         parts.append(name(of: current))
         current = above
      }

      let base = rootPath == "/" ? "" : rootPath
      return parts.isEmpty ? rootPath : base + "/" + parts.reversed().joined(separator: "/")
   }

   public func node(at path: String) -> NodeID? {
      if path == rootPath { return root }

      let prefix = rootPath == "/" ? "/" : rootPath + "/"
      guard path.hasPrefix(prefix) else { return nil }

      var current = root
      for part in path.dropFirst(prefix.count).split(separator: "/") {
         guard let next = child(named: String(part), in: current) else { return nil }
         current = next
      }

      return current
   }

   public func child(named name: String, in folder: NodeID) -> NodeID? {
      let candidates = children(of: folder)
      let exact = candidates.first { self.name(of: $0) == name }
      return exact ?? candidates.first { self.name(of: $0).caseInsensitiveCompare(name) == .orderedSame }
   }

   public func childrenBySize(of node: NodeID) -> [NodeID] {
      var sized: [(node: NodeID, size: Int64)] = children(of: node).map { ($0, size(of: $0)) }
      sized.sort { $0.size == $1.size ? $0.node < $1.node : $0.size > $1.size }
      return sized.map(\.node)
   }

   public func kind(of node: NodeID) -> FileKind {
      isFolder(node) ? .folder : FileKind(fileName: name(of: node))
   }

   public func largestFiles(in folder: NodeID, limit: Int) -> [NodeID] {
      var largest: [(node: NodeID, size: Int64)] = []
      var waiting = [folder]

      while let next = waiting.popLast() {
         for child in children(of: next) {
            let childSize = size(of: child)
            let cannotRank = largest.count == limit && childSize <= largest[limit - 1].size
            if cannotRank { continue }

            if isFolder(child) {
               waiting.append(child)
               continue
            }

            let place = largest.firstIndex { $0.size < childSize } ?? largest.count
            largest.insert((child, childSize), at: place)
            if largest.count > limit { largest.removeLast() }
         }
      }

      return largest.map(\.node)
   }
}
