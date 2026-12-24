import DiskScan
import Foundation

public enum ScanError: Error, LocalizedError, Equatable {
   case cancelled
   case outOfMemory
   case cannotRead(String, Int32)

   public var errorDescription: String? {
      switch self {
      case .cancelled: "The scan was stopped."
      case .outOfMemory: "There was not enough memory to finish the scan."
      case .cannotRead(let path, let code): "\"\(path)\" could not be read: \(String(cString: strerror(code)))."
      }
   }
}

public final class ScanProgress: @unchecked Sendable {
   fileprivate let storage: UnsafeMutablePointer<disk_progress>

   public init() {
      storage = .allocate(capacity: 1)
      storage.initialize(to: disk_progress())
   }

   deinit { storage.deallocate() }

   public var entries: Int { Int(storage.pointee.entries) }
   public var allocated: Int64 { storage.pointee.allocated }
   public func cancel() { storage.pointee.cancelled = 1 }
}

/// One folder and everything below it, as it was when it was scanned.
public final class DiskTree: SizeTree, @unchecked Sendable {
   private let storage: UnsafeMutablePointer<disk_tree>
   private let nodes: UnsafeMutablePointer<disk_node>
   private let names: UnsafeMutablePointer<CChar>

   public let rootPath: String
   public let count: Int
   public let unreadFolders: Int
   public let root: NodeID = 0

   private init(storage: UnsafeMutablePointer<disk_tree>, rootPath: String) {
      self.storage = storage
      self.rootPath = rootPath
      nodes = storage.pointee.nodes
      names = storage.pointee.names
      count = Int(storage.pointee.count)
      unreadFolders = Int(storage.pointee.unread)
   }

   deinit { disk_free(storage) }

   public static var defaultThreads: Int {
      max(2, ProcessInfo.processInfo.activeProcessorCount - 2)
   }

   /// Reads a folder without following links, leaving its volume, or downloading iCloud files.
   public static func scan(
      _ path: String,
      threads: Int = defaultThreads,
      progress: ScanProgress = ScanProgress()
   ) throws -> DiskTree {
      let standard = URL(fileURLWithPath: path).standardizedFileURL.path
      let scanned = standard == "/" ? "/System/Volumes/Data" : standard

      guard let result = withExtendedLifetime(progress, { disk_scan(scanned, Int32(threads), progress.storage) }) else {
         throw ScanError.outOfMemory
      }

      let code = result.pointee.error
      if code == 0 { return DiskTree(storage: result, rootPath: scanned) }

      disk_free(result)
      switch code {
      case ECANCELED: throw ScanError.cancelled
      case ENOMEM: throw ScanError.outOfMemory
      default: throw ScanError.cannotRead(path, code)
      }
   }

   public static func scanInBackground(_ path: String, progress: ScanProgress = ScanProgress()) async throws -> DiskTree {
      try await withTaskCancellationHandler {
         try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
               continuation.resume(with: Result { try scan(path, progress: progress) })
            }
         }
      } onCancel: {
         progress.cancel()
      }
   }

   public func children(of node: NodeID) -> [NodeID] {
      let first = Int(nodes[node].first_child)
      return Array(first..<(first + Int(nodes[node].child_count)))
   }

   public func parent(of node: NodeID) -> NodeID? { node == 0 ? nil : Int(nodes[node].parent) }

   public func name(of node: NodeID) -> String {
      node == 0 ? URL(fileURLWithPath: rootPath).lastPathComponent : String(cString: names + Int(nodes[node].name))
   }

   public func size(of node: NodeID) -> Int64 { nodes[node].allocated }
   public func logicalSize(of node: NodeID) -> Int64 { nodes[node].logical }
   public func isFolder(_ node: NodeID) -> Bool { nodes[node].kind == UInt8(DISK_FOLDER) }
   public func fileCount(of node: NodeID) -> Int { isFolder(node) ? Int(nodes[node].files) : 1 }
   public func isUnread(_ node: NodeID) -> Bool { has(DISK_UNREAD, node) }
   public func isCloudOnly(_ node: NodeID) -> Bool { has(DISK_CLOUD_ONLY, node) }
   public func isRepeatedLink(_ node: NodeID) -> Bool { has(DISK_REPEATED_LINK, node) }

   public func modified(of node: NodeID) -> Date? {
      let seconds = nodes[node].modified
      return seconds == 0 ? nil : Date(timeIntervalSince1970: TimeInterval(seconds))
   }

   /// The folders directly inside the root with their sizes, without any that holds something that could not be read.
   public func foldersReadWhole() -> [String: Int64] {
      var partial: Set<NodeID> = []
      for unread in 0..<count where unreadFolders > 0 && isUnread(unread) {
         var place = unread
         while let above = parent(of: place), above != root { place = above }
         partial.insert(place)
      }

      let whole = children(of: root).filter { isFolder($0) && !partial.contains($0) }
      return Dictionary(whole.map { (name(of: $0), size(of: $0)) }, uniquingKeysWith: max)
   }

   private func has(_ flag: Int, _ node: NodeID) -> Bool { nodes[node].flags & UInt8(flag) != 0 }
}
