import CoreGraphics
import MacGeekDisk
import Foundation
import Testing

@MainActor
struct ScanStoreTests {
   private func filled(_ files: Int = 3) throws -> Folder {
      let folder = try Folder()
      for number in 0..<files { try folder.file("Work/f\(number)", bytes: 50_000) }
      try folder.file("old.zip", bytes: 200_000)
      try FileManager.default.createDirectory(atPath: folder.path + "/Archive", withIntermediateDirectories: true)
      return folder
   }

   @Test func askingTwiceForOneFolderScansItOnce() async throws {
      let folder = try filled()
      defer { folder.remove() }
      let store = ScanStore()
      async let first = store.scan(folder.path)
      async let second = store.scan(folder.path)
      let (one, two) = try await (first, second)
      #expect(one === two)
      #expect(store.tree(containing: folder.path + "/Work") as? DiskTree === one)
   }

   @Test func aScanOfAnotherFolderDoesNotStopTheFirst() async throws {
      let first = try filled(), second = try filled()
      defer { first.remove(); second.remove() }
      let store = ScanStore()
      async let one = store.scan(first.path)
      async let two = store.scan(second.path)
      #expect(try await one.rootPath == first.path)
      #expect(try await two.rootPath == second.path)
   }

   @Test func theScanStopsOnlyWhenNobodyWaitsForIt() async throws {
      let store = ScanStore()
      let folder = "/System/Library"
      let leaving = Task { try await store.scan(folder) }
      let staying = Task { try await store.scan(folder) }
      while store.progress(of: folder) == nil { await Task.yield() }
      try await Task.sleep(for: .milliseconds(5))

      leaving.cancel()
      try await Task.sleep(for: .milliseconds(5))
      #expect(store.progress(of: folder) != nil)

      staying.cancel()
      await #expect(throws: ScanError.cancelled) { try await staying.value }
      #expect(store.tree(containing: folder) == nil)
   }

   @Test func changesMadeHereKeepTheFinishedScanRight() async throws {
      let folder = try filled()
      defer { folder.remove() }
      let root = folder.path
      let store = ScanStore()
      _ = try await store.scan(root)
      let changes = [
         try FileChanger.makeFolder(root + "/New"),
         try FileChanger.move(root + "/old.zip", to: root + "/New/older.zip"),
         try FileChanger.move(root + "/Work", to: root + "/Archive/Work"),
      ]
      store.apply(changes)

      let kept = try #require(store.tree(containing: root))
      let fresh = try DiskTree.scan(root)
      for path in ["", "/New", "/New/older.zip", "/Archive", "/Archive/Work"] {
         let node = try #require(kept.node(at: root + path))
         #expect(kept.size(of: node) == fresh.size(of: try #require(fresh.node(at: root + path))))
      }
      #expect(kept.node(at: root + "/old.zip") == nil)
   }

   @Test func aChangeOfUnknownSizeDropsTheScan() async throws {
      let folder = try filled()
      defer { folder.remove() }
      let store = ScanStore()
      _ = try await store.scan(folder.path)
      store.apply([try FileChanger.copy(folder.path + "/old.zip", to: folder.path + "/copy.zip")])
      #expect(store.tree(containing: folder.path) == nil)
   }
}

@Test func arrowKeysFollowTheLayout() {
   let start = CGRect(x: 100, y: 100, width: 50, height: 50)
   let others = [
      CGRect(x: 150, y: 110, width: 40, height: 40),
      CGRect(x: 60, y: 90, width: 40, height: 60),
      CGRect(x: 100, y: 150, width: 50, height: 20),
      CGRect(x: 100, y: 40, width: 50, height: 60),
      CGRect(x: 150, y: 300, width: 10, height: 10),
   ]
   #expect(Direction.right.nearest(to: start, among: others) == 0)
   #expect(Direction.left.nearest(to: start, among: others) == 1)
   #expect(Direction.down.nearest(to: start, among: others) == 2)
   #expect(Direction.up.nearest(to: start, among: others) == 3)
   #expect(Direction.left.nearest(to: others[1], among: [start]) == nil)
}
