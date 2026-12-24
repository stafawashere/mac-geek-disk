import MacGeekDisk
import Foundation
import Testing

struct Folder {
   let path: String

   init() throws {
      path = NSTemporaryDirectory() + "mac-geek-disk-" + UUID().uuidString
      try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
   }

   func file(_ name: String, bytes: Int) throws {
      let target = path + "/" + name
      let parent = (target as NSString).deletingLastPathComponent
      try FileManager.default.createDirectory(atPath: parent, withIntermediateDirectories: true)
      try Data(repeating: 7, count: bytes).write(to: URL(fileURLWithPath: target))
   }

   func remove() { try? FileManager.default.removeItem(atPath: path) }
}

func diskUsage(_ path: String) throws -> Int64 {
   let process = Process()
   let output = Pipe()
   process.executableURL = URL(fileURLWithPath: "/usr/bin/du")
   process.arguments = ["-skx", path]
   process.standardOutput = output
   try process.run()
   let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
   process.waitUntilExit()
   return (Int64(text.split(separator: "\t").first ?? "") ?? -1) * 1024
}

@Test func totalMatchesDuWithHardLinksAndManyFiles() throws {
   let folder = try Folder()
   defer { folder.remove() }
   for number in 0..<3000 { try folder.file("many/file-\(number).txt", bytes: 5000) }
   try folder.file("a/b/c/deep.bin", bytes: 900_000)
   try FileManager.default.linkItem(atPath: folder.path + "/a/b/c/deep.bin", toPath: folder.path + "/linked.bin")
   try FileManager.default.createSymbolicLink(atPath: folder.path + "/loop", withDestinationPath: folder.path)

   let tree = try DiskTree.scan(folder.path)
   #expect(tree.size(of: tree.root) == (try diskUsage(folder.path)))
   #expect(tree.fileCount(of: tree.root) == 3003)
   #expect(tree.children(of: tree.node(at: folder.path + "/many")!).count == 3000)
}

@Test func threadCountDoesNotChangeTheResult() throws {
   let folder = try Folder()
   defer { folder.remove() }
   for number in 0..<400 { try folder.file("d\(number % 20)/e\(number % 7)/f\(number)", bytes: number * 100) }

   let one = try DiskTree.scan(folder.path, threads: 1)
   let many = try DiskTree.scan(folder.path, threads: 12)
   #expect(one.count == many.count)

   for number in 0..<400 {
      let path = folder.path + "/d\(number % 20)/e\(number % 7)/f\(number)"
      let node = try #require(many.node(at: path))
      #expect(many.logicalSize(of: node) == Int64(number * 100))
      #expect(many.path(of: node) == path)
   }
}

@Test func unreadableFolderIsReported() throws {
   let folder = try Folder()
   defer { folder.remove() }
   try folder.file("closed/secret", bytes: 100)
   chmod(folder.path + "/closed", 0)
   defer { chmod(folder.path + "/closed", 0o700) }

   let tree = try DiskTree.scan(folder.path)
   #expect(tree.unreadFolders == 1)
   #expect(tree.isUnread(try #require(tree.node(at: folder.path + "/closed"))))
}

@Test func aFolderWithSomethingUnreadIsNotGivenAsWhole() throws {
   let folder = try Folder()
   defer { folder.remove() }
   try folder.file("open/inside/a", bytes: 50_000)
   try folder.file("half/deep/closed/secret", bytes: 100)
   try folder.file("loose", bytes: 100)
   let closed = folder.path + "/half/deep/closed"
   chmod(closed, 0)
   defer { chmod(closed, 0o700) }

   let tree = try DiskTree.scan(folder.path)
   let open = try #require(tree.node(at: folder.path + "/open"))
   #expect(tree.foldersReadWhole() == ["open": tree.size(of: open)])
}

@Test func missingFolderAndStoppedScanFail() throws {
   #expect(throws: ScanError.self) { try DiskTree.scan("/no/such/folder") }

   let progress = ScanProgress()
   progress.cancel()
   #expect(throws: ScanError.cancelled) { try DiskTree.scan("/usr/share", progress: progress) }
}

@Test func largestFilesAreInOrder() throws {
   let folder = try Folder()
   defer { folder.remove() }
   for (name, size) in [("x/small", 10_000), ("y/z/large", 900_000), ("middle", 300_000)] {
      try folder.file(name, bytes: size)
   }

   let tree = try DiskTree.scan(folder.path)
   #expect(tree.largestFiles(in: tree.root, limit: 2).map(tree.name) == ["large", "middle"])
}
