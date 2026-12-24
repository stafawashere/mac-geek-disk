import CoreGraphics
import MacGeekDisk
import Foundation
import Testing

private func sample() throws -> (Folder, DiskTree) {
   let folder = try Folder()
   try folder.file("Work/report.pdf", bytes: 400_000)
   try folder.file("Work/notes.txt", bytes: 100_000)
   try folder.file("Photos/one.jpg", bytes: 800_000)
   try folder.file("old.zip", bytes: 200_000)
   return (folder, try DiskTree.scan(folder.path))
}

@Test func treemapAreaFollowsSizeAndNothingOverlaps() throws {
   let areas: [CGFloat] = [6, 6, 4, 3, 2, 2, 1].map { $0 * 100 }
   let bounds = CGRect(x: 5, y: 7, width: 60, height: 40)
   let rects = TreemapLayout.squarify(areas, in: bounds)

   for (area, rect) in zip(areas, rects) {
      #expect(abs(rect.width * rect.height - area) < 0.01)
      #expect(bounds.insetBy(dx: -0.01, dy: -0.01).contains(rect))
   }

   for left in rects.indices {
      for right in rects.indices where right > left {
         let shared = rects[left].intersection(rects[right])
         #expect(shared.isNull || shared.width * shared.height < 0.01)
      }
   }

   let ratios = rects.map { max($0.width / $0.height, $0.height / $0.width) }
   #expect(ratios.max()! < 3.5)
}

@Test func childCellsStayInsideTheirFolder() throws {
   let (folder, tree) = try sample()
   defer { folder.remove() }
   let cells = TreemapLayout().cells(for: tree, from: tree.root, in: CGRect(x: 0, y: 0, width: 800, height: 600))
   #expect(cells.count == tree.count)

   for cell in cells {
      guard let parent = tree.parent(of: cell.node) else { continue }
      let outer = try #require(cells.first { $0.node == parent })
      #expect(outer.rect.insetBy(dx: -0.01, dy: -0.01).contains(cell.rect))
   }
}

@Test func sunburstFirstRingFillsTheCircle() throws {
   let (folder, tree) = try sample()
   defer { folder.remove() }
   let ring = SunburstLayout().segments(for: tree, from: tree.root).filter { $0.depth == 1 }
   let ordered = ring.sorted { $0.start < $1.start }
   #expect(ordered.first?.start == 0)
   #expect(abs((ordered.last?.end ?? 0) - 1) < 0.001)
   for (left, right) in zip(ordered, ordered.dropFirst()) { #expect(abs(left.end - right.start) < 0.001) }
}

@Test func plannedDiskMatchesTheDiskAfterApplying() throws {
   let (folder, tree) = try sample()
   defer { folder.remove() }
   let root = folder.path
   var planned = PlannedTree(tree)
   try planned.apply(.makeFolder(root + "/Archive"))
   try planned.apply(.move(from: root + "/Work", to: root + "/Archive/Work 2025"))
   try planned.apply(.move(from: root + "/old.zip", to: root + "/Archive/old.zip"))
   #expect(planned.size(of: planned.root) == tree.size(of: tree.root))
   #expect(FileManager.default.fileExists(atPath: root + "/Work/report.pdf"))

   let result = try PlanRunner.apply(planned.plan)
   #expect(result.problem == nil)

   let after = try DiskTree.scan(root)
   var waiting = [after.root]
   var compared = 0
   while let node = waiting.popLast() {
      let twin = try #require(planned.node(at: after.path(of: node)))
      #expect(planned.size(of: twin) == after.size(of: node))
      #expect(planned.fileCount(of: twin) == after.fileCount(of: node))
      #expect(planned.children(of: twin).count == after.children(of: node).count)
      waiting += after.children(of: node)
      compared += 1
   }
   #expect(compared == after.count)

   #expect(PlanRunner.undo(Array(result.done.dropFirst())).isEmpty)
   #expect(FileManager.default.fileExists(atPath: root + "/Work/report.pdf"))
   #expect(FileManager.default.fileExists(atPath: root + "/old.zip"))
}

@Test func planRefusesClashesAndLoops() throws {
   let (folder, tree) = try sample()
   defer { folder.remove() }
   let root = folder.path
   var planned = PlannedTree(tree)

   #expect(throws: FileChangeError.nameTaken(root + "/photos")) {
      try planned.apply(.move(from: root + "/Work", to: root + "/photos"))
   }
   #expect(throws: FileChangeError.intoItself(root + "/Work")) {
      try planned.apply(.move(from: root + "/Work", to: root + "/Work/Work"))
   }
   #expect(throws: FileChangeError.missing(root + "/gone")) { try planned.apply(.trash(root + "/gone")) }
   #expect(planned.plan.steps.isEmpty)
}

@Test func runStopsAtTheFirstFailureAndNeverOverwrites() throws {
   let (folder, _) = try sample()
   defer { folder.remove() }
   let root = folder.path
   let plan = Plan(root: root, steps: [
      .move(from: root + "/Work/notes.txt", to: root + "/notes.txt"),
      .move(from: root + "/old.zip", to: root + "/Photos/one.jpg"),
      .move(from: root + "/Photos", to: root + "/Pictures"),
   ])

   let result = try PlanRunner.apply(plan)
   #expect(result.done == [.moved(from: root + "/Work/notes.txt", to: root + "/notes.txt")])
   #expect(result.problem != nil)
   let kept = try FileManager.default.attributesOfItem(atPath: root + "/Photos/one.jpg")[.size] as? Int
   #expect(kept == 800_000)
}

@Test func runRefusesStepsOutsideThePlannedFolder() throws {
   let (folder, _) = try sample()
   let outside = try Folder()
   defer { folder.remove(); outside.remove() }
   try outside.file("mine.txt", bytes: 10)

   let steps: [PlanStep] = [
      .move(from: outside.path + "/mine.txt", to: folder.path + "/mine.txt"),
      .trash(folder.path + "/../" + (outside.path as NSString).lastPathComponent + "/mine.txt"),
   ]
   for step in steps {
      #expect(try PlanRunner.apply(Plan(root: folder.path, steps: [step])).problem != nil)
   }
   #expect(FileManager.default.fileExists(atPath: outside.path + "/mine.txt"))
}

@Test func renameChangesCaseAndRefusesBadNames() throws {
   let (folder, _) = try sample()
   defer { folder.remove() }
   let change = try FileChanger.rename(folder.path + "/Work", to: "work")
   #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).contains("work"))
   try FileChanger.undo(change)
   #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).contains("Work"))
   #expect(throws: FileChangeError.badName("a/b")) { try FileChanger.rename(folder.path + "/Work", to: "a/b") }
}
