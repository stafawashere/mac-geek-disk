import Foundation

public enum PlanStep: Codable, Sendable, Equatable {
   case makeFolder(String)
   case move(from: String, to: String)
   case trash(String)
}

/// A new layout for a disk: an ordered list of steps that is only carried out when it is applied.
public struct Plan: Codable, Sendable, Equatable {
   public var root: String
   public var steps: [PlanStep]

   public init(root: String, steps: [PlanStep] = []) {
      self.root = root
      self.steps = steps
   }

   public static func load(_ file: String) throws -> Plan {
      try JSONDecoder().decode(Plan.self, from: Data(contentsOf: URL(fileURLWithPath: file)))
   }

   public func save(_ file: String) throws {
      let encoder = JSONEncoder()
      encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
      try encoder.encode(self).write(to: URL(fileURLWithPath: file), options: .atomic)
   }
}

/// The disk as it would look after a plan. Only the folders a plan touches are stored,
/// so a change costs the depth of the tree and not its size.
public struct PlannedTree: SizeTree {
   private struct Added: Sendable { var name: String }

   public let base: DiskTree
   public private(set) var plan: Plan
   private var added: [Added] = []
   private var changedChildren: [NodeID: [NodeID]] = [:]
   private var changedParent: [NodeID: NodeID] = [:]
   private var changedName: [NodeID: String] = [:]
   private var sizeChange: [NodeID: Int64] = [:]
   private var countChange: [NodeID: Int] = [:]
   private var touched: Set<NodeID> = []
   public private(set) var trashedSize: Int64 = 0

   public init(_ base: DiskTree) {
      self.base = base
      plan = Plan(root: base.rootPath)
   }

   public init(_ base: DiskTree, applying plan: Plan) throws {
      self.init(base)
      for step in plan.steps { try apply(step) }
   }

   public var root: NodeID { base.root }
   public var rootPath: String { base.rootPath }

   public func children(of node: NodeID) -> [NodeID] {
      changedChildren[node] ?? (isAdded(node) ? [] : base.children(of: node))
   }

   public func parent(of node: NodeID) -> NodeID? {
      changedParent[node] ?? (isAdded(node) ? nil : base.parent(of: node))
   }

   public func name(of node: NodeID) -> String {
      changedName[node] ?? (isAdded(node) ? added[node - base.count].name : base.name(of: node))
   }

   public func size(of node: NodeID) -> Int64 {
      (isAdded(node) ? 0 : base.size(of: node)) + (sizeChange[node] ?? 0)
   }

   public func fileCount(of node: NodeID) -> Int {
      (isAdded(node) ? 0 : base.fileCount(of: node)) + (countChange[node] ?? 0)
   }

   public func modified(of node: NodeID) -> Date? { isAdded(node) ? nil : base.modified(of: node) }
   public func isFolder(_ node: NodeID) -> Bool { isAdded(node) || base.isFolder(node) }
   public func isUnread(_ node: NodeID) -> Bool { !isAdded(node) && base.isUnread(node) }

   /// True for items the plan moved, renamed or added.
   public func isChanged(_ node: NodeID) -> Bool { touched.contains(node) }

   public mutating func apply(_ step: PlanStep) throws {
      switch step {
      case .makeFolder(let path):
         let (folder, name) = try destination(path)
         let node = base.count + added.count
         added.append(Added(name: name))
         attach(node, to: folder)
         touched.insert(node)

      case .move(let from, let to):
         guard let node = node(at: from), node != root else { throw FileChangeError.missing(from) }
         let (folder, name) = try destination(to, ignoring: node)
         if isInside(folder, node) { throw FileChangeError.intoItself(from) }

         detach(node)
         changedName[node] = name
         attach(node, to: folder)
         touched.insert(node)

      case .trash(let path):
         guard let node = node(at: path), node != root else { throw FileChangeError.missing(path) }
         trashedSize += size(of: node)
         detach(node)
      }

      plan.steps.append(step)
   }

   private func isAdded(_ node: NodeID) -> Bool { node >= base.count }

   private func destination(_ path: String, ignoring moved: NodeID? = nil) throws -> (folder: NodeID, name: String) {
      let parentPath = (path as NSString).deletingLastPathComponent
      let name = (path as NSString).lastPathComponent
      guard let folder = node(at: parentPath), isFolder(folder) else { throw FileChangeError.missing(parentPath) }

      let taken = child(named: name, in: folder)
      if taken != nil && taken != moved { throw FileChangeError.nameTaken(path) }
      return (folder, name)
   }

   private func isInside(_ node: NodeID, _ folder: NodeID) -> Bool {
      var current: NodeID? = node
      while let here = current {
         if here == folder { return true }
         current = parent(of: here)
      }
      return false
   }

   private mutating func detach(_ node: NodeID) {
      guard let folder = parent(of: node) else { return }
      changedChildren[folder] = children(of: folder).filter { $0 != node }
      adjust(from: folder, size: -size(of: node), files: -fileCount(of: node))
   }

   private mutating func attach(_ node: NodeID, to folder: NodeID) {
      changedChildren[folder] = children(of: folder) + [node]
      changedParent[node] = folder
      adjust(from: folder, size: size(of: node), files: fileCount(of: node))
   }

   private mutating func adjust(from folder: NodeID, size: Int64, files: Int) {
      var current: NodeID? = folder
      while let here = current {
         sizeChange[here, default: 0] += size
         countChange[here, default: 0] += files
         current = parent(of: here)
      }
   }
}

public struct PlanResult: Codable, Sendable {
   public var done: [FileChange]
   public var problem: String?

   public init(done: [FileChange], problem: String? = nil) {
      self.done = done
      self.problem = problem
   }
}

/// What an applied plan did, kept in a file that `mac-geek-disk undo` reads.
public enum PlanJournal {
   public static func newFile() -> String {
      let support = URL.applicationSupportDirectory.appending(path: "Mac Geek Disk/Journals")
      let stamp = Date().formatted(.iso8601.timeSeparator(.omitted)) + "-" + UUID().uuidString.prefix(4)
      return support.appending(path: "\(stamp).json").path
   }

   public static func write(_ result: PlanResult, to file: String) throws {
      let target = URL(fileURLWithPath: file)
      try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
      try JSONEncoder().encode(result).write(to: target, options: .atomic)
   }
}

public enum PlanRunner {
   /// Carries the steps out in order and stops at the first one that fails.
   /// `record` is called after every step so an interrupted run can still be undone.
   public static func apply(_ plan: Plan, record: (PlanResult) throws -> Void = { _ in }) throws -> PlanResult {
      var result = PlanResult(done: [])
      try record(result)
      let rootPrefix = plan.root == "/" ? "/" : plan.root + "/"

      for step in plan.steps {
         do {
            let staysInside = paths(of: step).allSatisfy { $0.hasPrefix(rootPrefix) && !($0 as NSString).pathComponents.contains("..") }
            guard staysInside else { throw FileChangeError.failed(plan.root, "a step leaves the planned folder.") }

            switch step {
            case .makeFolder(let path): result.done.append(try FileChanger.makeFolder(path))
            case .move(let from, let to): result.done.append(try FileChanger.move(from, to: to))
            case .trash(let path): result.done.append(try FileChanger.trash(path))
            }
         } catch {
            result.problem = error.localizedDescription
            try record(result)
            return result
         }

         try record(result)
      }

      return result
   }

   /// Takes changes back, last one first. Returns the changes that could not be taken back.
   public static func undo(_ changes: [FileChange]) -> [FileChange] {
      var left: [FileChange] = []
      for change in changes.reversed() {
         let isUndone = (try? FileChanger.undo(change)) != nil
         if !isUndone { left.append(change) }
      }
      return left.reversed()
   }

   private static func paths(of step: PlanStep) -> [String] {
      switch step {
      case .makeFolder(let path), .trash(let path): [path]
      case .move(let from, let to): [from, to]
      }
   }
}
