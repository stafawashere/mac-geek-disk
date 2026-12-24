import Foundation

/// The scans of this run. Everyone who asks for a folder that is already being scanned waits for the same scan.
@MainActor
public final class ScanStore {
   @MainActor
   private final class Running {
      let progress = ScanProgress()
      let work: Task<DiskTree, Error>
      var waiting = 0

      init(_ folder: String) {
         work = Task { [progress] in try await DiskTree.scanInBackground(folder, progress: progress) }
      }
   }

   public static let shared = ScanStore()
   private var kept: [any SizeTree] = []
   private var running: [String: Running] = [:]
   private let limit = 4

   public init() {}

   /// A finished scan that holds this folder.
   public func tree(containing folder: String) -> (any SizeTree)? {
      let path = Self.scannedPath(folder)
      return kept.first { Self.isInside(path, $0.rootPath) && $0.node(at: path) != nil }
   }

   public func progress(of folder: String) -> ScanProgress? { running[Self.scannedPath(folder)]?.progress }

   /// Cancelling the calling task stops the scan once nobody else waits for it.
   public func scan(_ folder: String) async throws -> DiskTree {
      let path = Self.scannedPath(folder)
      let scan = running[path] ?? Running(path)
      running[path] = scan
      scan.waiting += 1

      let result = await withTaskCancellationHandler {
         await scan.work.result
      } onCancel: {
         Task { @MainActor in self.leave(scan, at: path) }
      }

      if running[path] === scan {
         running[path] = nil
         if case .success(let tree) = result { keep(tree) }
      }

      return try result.get()
   }

   public func stop(_ folder: String) { running[Self.scannedPath(folder)]?.progress.cancel() }

   /// Drops every scan that holds the folder or lies inside it.
   public func forget(_ folder: String) {
      let path = Self.scannedPath(folder)
      let overlaps = { (root: String) in Self.isInside(path, root) || Self.isInside(root, path) }
      kept.removeAll { overlaps($0.rootPath) }
      running = running.filter { !overlaps($0.key) }
   }

   /// Brings the finished scans up to date with changes made here, so that they need no new scan.
   /// A scan that cannot follow a change, such as a copy of unknown size, is dropped.
   public func apply(_ changes: [FileChange]) {
      let touched = changes.flatMap(\.paths)
      kept = kept.compactMap { tree in
         let isTouched = touched.contains { Self.isInside($0, tree.rootPath) }
         return isTouched ? Self.updated(tree, by: changes) : tree
      }
      running = running.filter { root, _ in !touched.contains { Self.isInside($0, root) } }
   }

   private func leave(_ scan: Running, at path: String) {
      scan.waiting -= 1
      if scan.waiting > 0 { return }
      scan.progress.cancel()
      if running[path] === scan { running[path] = nil }
   }

   private func keep(_ tree: DiskTree) {
      kept.removeAll { Self.isInside($0.rootPath, tree.rootPath) }
      kept.insert(tree, at: 0)
      if kept.count > limit { kept.removeLast() }
   }

   private static func updated(_ tree: any SizeTree, by changes: [FileChange]) -> (any SizeTree)? {
      guard var next = tree as? PlannedTree ?? (tree as? DiskTree).map({ PlannedTree($0) }) else { return nil }

      let arrivals = Set(changes.compactMap { change -> String? in
         if case .moved(_, let to) = change { return to }
         return nil
      })
      for change in changes where change.paths.contains(where: { isInside($0, tree.rootPath) }) {
         let step = step(for: change, in: tree.rootPath, arrivals: arrivals)
         guard let step, (try? next.apply(step)) != nil else { return nil }
      }

      return next
   }

   /// `arrivals` are the items the same changes moved, so a new folder that holds only those was made empty.
   private static func step(for change: FileChange, in root: String, arrivals: Set<String>) -> PlanStep? {
      switch change {
      case .moved(let from, let to), .trashed(let from, let to):
         let staysInside = isInside(to, root)
         if !staysInside { return .trash(from) }
         return isInside(from, root) ? .move(from: from, to: to) : nil
      case .created(let path):
         let inside = try? FileManager.default.contentsOfDirectory(atPath: path)
         let wasMadeEmpty = inside?.allSatisfy { arrivals.contains(path + "/" + $0) } == true
         return wasMadeEmpty ? .makeFolder(path) : nil
      }
   }

   private static func scannedPath(_ folder: String) -> String { folder == "/" ? "/System/Volumes/Data" : folder }

   private static func isInside(_ path: String, _ folder: String) -> Bool {
      path == folder || path.hasPrefix(folder == "/" ? "/" : folder + "/")
   }
}
