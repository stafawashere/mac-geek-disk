import AppKit
import MacGeekDisk
import UniformTypeIdentifiers

nonisolated struct FileItem: Hashable, Sendable {
   var path: String
   /// Where the item is on disk now. It differs from `path` only while a plan is open.
   var diskPath: String
   var name: String
   var isFolder: Bool
   var isPackage: Bool
   var size: Int64?
   var modified: Date?
   var created: Date?
   var kind: String
   var tags: [String] = []
   var isHidden = false
   var isPlanned = false

   var isBrowsable: Bool { isFolder && !isPackage }
   var url: URL { URL(fileURLWithPath: path) }
   var diskURL: URL { URL(fileURLWithPath: diskPath) }

   static func == (left: FileItem, right: FileItem) -> Bool { left.path == right.path }
   func hash(into hasher: inout Hasher) { hasher.combine(path) }

   func hasSameFacts(as other: FileItem) -> Bool {
      let hasSameLook = name == other.name && size == other.size && modified == other.modified
      return hasSameLook && path == other.path && tags == other.tags && isPlanned == other.isPlanned
   }
}

nonisolated enum SortKey: String, CaseIterable, Sendable {
   case name, kind, modified, created, size

   var title: String {
      switch self {
      case .name: "Name"
      case .kind: "Kind"
      case .modified: "Date Modified"
      case .created: "Date Created"
      case .size: "Size"
      }
   }

   var startsAscending: Bool { self == .name || self == .kind }
}

nonisolated struct SortOrder: Equatable, Sendable {
   var key = SortKey.name
   var isAscending = true

   func sorted(_ items: [FileItem]) -> [FileItem] {
      items.sorted { left, right in
         let order = compare(left, right)
         if order == .orderedSame { return left.name.localizedStandardCompare(right.name) == .orderedAscending }
         return (order == .orderedAscending) == isAscending
      }
   }

   private func compare(_ left: FileItem, _ right: FileItem) -> ComparisonResult {
      switch key {
      case .name: left.name.localizedStandardCompare(right.name)
      case .kind: left.kind.localizedStandardCompare(right.kind)
      case .modified: (left.modified ?? .distantPast).compare(right.modified ?? .distantPast)
      case .created: (left.created ?? .distantPast).compare(right.created ?? .distantPast)
      case .size: Self.compare(left.size ?? -1, right.size ?? -1)
      }
   }

   private static func compare(_ left: Int64, _ right: Int64) -> ComparisonResult {
      left == right ? .orderedSame : left < right ? .orderedAscending : .orderedDescending
   }
}

enum ViewMode: Int, CaseIterable {
   case icons, list, columns, gallery, map

   var title: String { ["Icons", "List", "Columns", "Gallery", "Disk Map"][rawValue] }
   var symbol: String {
      ["square.grid.2x2", "list.bullet", "rectangle.split.3x1", "squares.below.rectangle", "square.split.2x2"][rawValue]
   }
}

enum Place: Equatable {
   case folder(String)
   case recents
   case tag(String)
   case search(String, in: String?)

   var folder: String? {
      if case .folder(let path) = self { return path }
      return nil
   }

   var title: String {
      switch self {
      case .folder(let path): Self.name(of: path)
      case .recents: "Recents"
      case .tag(let name): name
      case .search(_, let folder): folder.map { "Searching \"\(Self.name(of: $0))\"" } ?? "Searching \"This Mac\""
      }
   }

   static func name(of path: String) -> String {
      let trash = NSHomeDirectory() + "/.Trash"
      return path == trash ? "Trash" : FileManager.default.displayName(atPath: path)
   }
}

nonisolated enum FileReader {
   private static let keys: Set<URLResourceKey> = [
      .isDirectoryKey, .isPackageKey, .fileSizeKey, .totalFileSizeKey, .contentModificationDateKey, .creationDateKey,
      .localizedTypeDescriptionKey, .tagNamesKey, .isHiddenKey, .localizedNameKey,
   ]

   static func items(in folder: String) throws -> [FileItem] {
      let urls = try FileManager.default.contentsOfDirectory(
         at: URL(fileURLWithPath: folder), includingPropertiesForKeys: Array(keys))
      return urls.compactMap { item(at: folder == "/" ? "/" + $0.lastPathComponent : folder + "/" + $0.lastPathComponent, url: $0) }
   }

   static func item(at path: String) -> FileItem? { item(at: path, url: URL(fileURLWithPath: path)) }

   private static func item(at path: String, url: URL) -> FileItem? {
      guard let values = try? url.resourceValues(forKeys: keys) else { return nil }

      let isFolder = values.isDirectory ?? false
      let isPackage = values.isPackage ?? false
      return FileItem(
         path: path, diskPath: path, name: values.localizedName ?? url.lastPathComponent, isFolder: isFolder,
         isPackage: isPackage, size: isFolder ? nil : Int64(values.totalFileSize ?? values.fileSize ?? 0),
         modified: values.contentModificationDate, created: values.creationDate,
         kind: values.localizedTypeDescription ?? "Document", tags: values.tagNames ?? [], isHidden: values.isHidden ?? false)
   }
}

/// Reports folders below a path whose contents changed.
final class FolderWatcher {
   private var stream: FSEventStreamRef?
   private let changed: ([String]) -> Void

   init(_ path: String, changed: @escaping ([String]) -> Void) {
      self.changed = changed
      var context = FSEventStreamContext()
      context.info = Unmanaged.passUnretained(self).toOpaque()

      let callback: FSEventStreamCallback = { _, info, _, paths, _, _ in
         guard let info, let names = unsafeBitCast(paths, to: NSArray.self) as? [String] else { return }
         MainActor.assumeIsolated {
            Unmanaged<FolderWatcher>.fromOpaque(info).takeUnretainedValue().changed(names)
         }
      }

      let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagUseCFTypes)
      stream = FSEventStreamCreate(
         nil, callback, &context, [path] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.3, flags)
      guard let stream else { return }

      FSEventStreamSetDispatchQueue(stream, .main)
      FSEventStreamStart(stream)
   }

   func stop() {
      guard let stream else { return }
      FSEventStreamStop(stream)
      FSEventStreamInvalidate(stream)
      FSEventStreamRelease(stream)
      self.stream = nil
   }
}

/// A Spotlight query that keeps running while its place is shown.
final class SpotlightSearch: NSObject {
   private let query = NSMetadataQuery()
   private let found: ([String]) -> Void

   init(_ place: Place, found: @escaping ([String]) -> Void) {
      self.found = found
      super.init()

      var scopes: [Any] = [NSMetadataQueryLocalComputerScope]
      switch place {
      case .recents:
         let monthAgo = Date(timeIntervalSinceNow: -30 * 86400) as NSDate
         query.predicate = NSPredicate(
            format: "kMDItemLastUsedDate > %@ AND kMDItemContentTypeTree != %@", monthAgo, "public.folder")
         query.sortDescriptors = [NSSortDescriptor(key: "kMDItemLastUsedDate", ascending: false)]
         scopes = [NSMetadataQueryUserHomeScope]
      case .tag(let name):
         query.predicate = NSPredicate(format: "kMDItemUserTags == %@", name)
      case .search(let text, let folder):
         query.predicate = NSPredicate(
            format: "kMDItemDisplayName CONTAINS[cd] %@ OR kMDItemTextContent CONTAINS[cd] %@", text, text)
         if let folder { scopes = [URL(fileURLWithPath: folder)] }
      case .folder:
         return
      }

      query.searchScopes = scopes
      for name in [NSNotification.Name.NSMetadataQueryDidFinishGathering, .NSMetadataQueryDidUpdate] {
         NotificationCenter.default.addObserver(self, selector: #selector(update), name: name, object: query)
      }
      query.start()
   }

   @objc private func update() {
      query.disableUpdates()
      let paths = (0..<min(query.resultCount, 500)).compactMap {
         (query.result(at: $0) as? NSMetadataItem)?.value(forAttribute: NSMetadataItemPathKey) as? String
      }
      query.enableUpdates()
      found(paths)
   }

   func stop() {
      query.stop()
      NotificationCenter.default.removeObserver(self)
   }
}

enum Icons {
   private static let cache = NSCache<NSString, NSImage>()

   static func icon(for item: FileItem) -> NSImage {
      let ending = (item.name as NSString).pathExtension.lowercased()
      let sharesIcon = !item.isFolder && !ending.isEmpty
      let key = (sharesIcon ? "." + ending : item.diskPath) as NSString
      if let known = cache.object(forKey: key) { return known }

      let isNew = !FileChanger.exists(item.diskPath)
      let icon = isNew && item.isFolder ? NSWorkspace.shared.icon(for: .folder) : NSWorkspace.shared.icon(forFile: item.diskPath)
      cache.setObject(icon, forKey: key)
      return icon
   }
}
