import Foundation

/// One change made on disk, with what is needed to take it back.
public enum FileChange: Codable, Sendable, Equatable {
   case moved(from: String, to: String)
   case created(String)
   case trashed(original: String, inTrash: String)

   public var paths: [String] {
      switch self {
      case .moved(let from, let to): [from, to]
      case .created(let path): [path]
      case .trashed(let original, let inTrash): [original, inTrash]
      }
   }
}

public enum FileChangeError: Error, LocalizedError, Equatable {
   case nameTaken(String)
   case missing(String)
   case intoItself(String)
   case badName(String)
   case otherVolume(String)
   case failed(String, String)

   public var errorDescription: String? {
      switch self {
      case .nameTaken(let path): "An item named \"\(Self.name(path))\" already exists in this location."
      case .missing(let path): "\"\(Self.name(path))\" could not be found."
      case .intoItself(let path): "\"\(Self.name(path))\" cannot be placed inside itself."
      case .badName(let name): "The name \"\(name)\" cannot be used."
      case .otherVolume(let path): "\"\(Self.name(path))\" is on another disk and can only be copied there."
      case .failed(let path, let reason): "\"\(Self.name(path))\" was not changed: \(reason)"
      }
   }

   private static func name(_ path: String) -> String { (path as NSString).lastPathComponent }
}

/// File changes that never overwrite anything and can each be undone.
public enum FileChanger {
   public static func move(_ from: String, to destination: String) throws -> FileChange {
      let isInsideItself = destination.hasPrefix(from + "/")
      if isInsideItself { throw FileChangeError.intoItself(from) }

      if renamex_np(from, destination, UInt32(RENAME_EXCL)) == 0 { return .moved(from: from, to: destination) }

      switch errno {
      case EEXIST:
         let isCaseChange = from != destination && from.caseInsensitiveCompare(destination) == .orderedSame
         let didRename = isCaseChange && isSameFile(from, destination) && Darwin.rename(from, destination) == 0
         if didRename { return .moved(from: from, to: destination) }
         throw FileChangeError.nameTaken(destination)
      case ENOENT: throw FileChangeError.missing(from)
      case EXDEV: throw FileChangeError.otherVolume(from)
      default: throw FileChangeError.failed(from, String(cString: strerror(errno)))
      }
   }

   public static func rename(_ path: String, to name: String) throws -> FileChange {
      let isUsable = !name.isEmpty && name != "." && name != ".." && !name.contains("/") && name.utf8.count <= 255
      guard isUsable else { throw FileChangeError.badName(name) }

      return try move(path, to: sibling(of: path, named: name))
   }

   public static func makeFolder(_ path: String) throws -> FileChange {
      if mkdir(path, 0o777) == 0 { return .created(path) }

      switch errno {
      case EEXIST: throw FileChangeError.nameTaken(path)
      case ENOENT: throw FileChangeError.missing((path as NSString).deletingLastPathComponent)
      default: throw FileChangeError.failed(path, String(cString: strerror(errno)))
      }
   }

   public static func copy(_ from: String, to destination: String) throws -> FileChange {
      let isInsideItself = destination.hasPrefix(from + "/")
      if isInsideItself { throw FileChangeError.intoItself(from) }
      if exists(destination) { throw FileChangeError.nameTaken(destination) }

      do {
         try FileManager.default.copyItem(atPath: from, toPath: destination)
         return .created(destination)
      } catch {
         throw FileChangeError.failed(from, error.localizedDescription)
      }
   }

   public static func trash(_ path: String) throws -> FileChange {
      guard exists(path) else { throw FileChangeError.missing(path) }

      do {
         var placed: NSURL?
         try FileManager.default.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: &placed)
         return .trashed(original: path, inTrash: placed?.path ?? "")
      } catch {
         throw FileChangeError.failed(path, error.localizedDescription)
      }
   }

   /// Takes one change back. Something that was created goes to the Trash and is never deleted.
   @discardableResult
   public static func undo(_ change: FileChange) throws -> FileChange {
      switch change {
      case .moved(let from, let to): try move(to, to: from)
      case .created(let path): try trash(path)
      case .trashed(let original, let inTrash): try move(inTrash, to: original)
      }
   }

   public static func exists(_ path: String) -> Bool {
      var facts = stat()
      return lstat(path, &facts) == 0
   }

   /// A name that is free in the folder: "Report copy.pdf", then "Report copy 2.pdf".
   public static func freePath(in folder: String, for name: String, suffix: String = "") -> String {
      let ending = (name as NSString).pathExtension
      let stem = (name as NSString).deletingPathExtension + (suffix.isEmpty ? "" : " " + suffix)
      let base = (folder as NSString).appendingPathComponent(stem)
      let dotEnding = ending.isEmpty ? "" : "." + ending
      var candidate = base + dotEnding
      var number = 2

      while exists(candidate) {
         candidate = "\(base) \(number)\(dotEnding)"
         number += 1
      }

      return candidate
   }

   private static func sibling(of path: String, named name: String) -> String {
      ((path as NSString).deletingLastPathComponent as NSString).appendingPathComponent(name)
   }

   private static func isSameFile(_ left: String, _ right: String) -> Bool {
      var first = stat(), second = stat()
      let canRead = lstat(left, &first) == 0 && lstat(right, &second) == 0
      return canRead && first.st_ino == second.st_ino && first.st_dev == second.st_dev
   }
}
