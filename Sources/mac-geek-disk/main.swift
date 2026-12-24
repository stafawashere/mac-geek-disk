import AppKit
import MacGeekDisk
import MacGeekDiskUI

let usage = """
   mac-geek-disk scan <folder> [--depth 2] [--limit 12]        sizes as JSON
   mac-geek-disk sizes <folder>                                 bytes of each folder inside that was read whole
   mac-geek-disk map <folder> --out <file.png> [--style treemap|sunburst] [--plan <plan.json>]
                  [--size 1600x1000] [--dark]                a picture of the disk
   mac-geek-disk check <plan.json>                              what a plan would change
   mac-geek-disk apply <plan.json> --journal <file.json>        carry a plan out
   mac-geek-disk undo <journal.json>                            take an applied plan back
   """

struct Summary: Encodable {
   let name: String
   let path: String
   let bytes: Int64
   let files: Int
   let isFolder: Bool
   var children: [Summary]?
}

struct ScanReport: Encodable {
   let tree: Summary
   let largestFiles: [Summary]
   let bytesByKind: [String: Int64]
   let unreadFolders: Int
   let seconds: Double
}

struct PlanReport: Encodable {
   let steps: Int
   let before: Summary
   let after: Summary
   let bytesToTrash: Int64
}

func fail(_ message: String) -> Never {
   FileHandle.standardError.write(Data((message + "\n").utf8))
   exit(1)
}

func option(_ name: String) -> String? {
   guard let place = CommandLine.arguments.firstIndex(of: name) else { return nil }
   guard place + 1 < CommandLine.arguments.count else { fail("\(name) needs a value") }
   return CommandLine.arguments[place + 1]
}

func whole(_ name: String, _ standard: Int) -> Int {
   guard let text = option(name) else { return standard }
   guard let number = Int(text), number >= 0 else { fail("\(name) needs a whole number") }
   return number
}

func summary(_ tree: any SizeTree, _ node: NodeID, depth: Int, limit: Int) -> Summary {
   let isFolder = tree.isFolder(node)
   var made = Summary(
      name: tree.name(of: node), path: tree.path(of: node), bytes: tree.size(of: node),
      files: tree.fileCount(of: node), isFolder: isFolder)
   if isFolder && depth > 0 {
      made.children = tree.childrenBySize(of: node).prefix(limit).map { summary(tree, $0, depth: depth - 1, limit: limit) }
   }
   return made
}

func bytesByKind(_ tree: any SizeTree) -> [String: Int64] {
   var totals: [String: Int64] = [:]
   var waiting = [tree.root]
   while let node = waiting.popLast() {
      for child in tree.children(of: node) {
         if tree.isFolder(child) { waiting.append(child) } else { totals[tree.kind(of: child).rawValue, default: 0] += tree.size(of: child) }
      }
   }
   return totals
}

func printJSON(_ value: some Encodable) throws {
   let encoder = JSONEncoder()
   encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
   print(String(decoding: try encoder.encode(value), as: UTF8.self))
}

func savePicture(of tree: any SizeTree, changed: @escaping (NodeID) -> Bool, to file: String) {
   let parts = (option("--size") ?? "1600x1000").split(separator: "x").compactMap { Double($0) }
   guard parts.count == 2, parts.allSatisfy({ (100...8000).contains($0) }) else { fail("--size needs a form like 1600x1000") }
   guard let style = MapStyle(rawValue: option("--style") ?? "treemap") else { fail("--style is treemap or sunburst") }

   let image = MapRenderer.picture(
      of: tree, from: tree.root, style: style, size: CGSize(width: parts[0], height: parts[1]),
      isDark: CommandLine.arguments.contains("--dark"), isChanged: changed)
   guard let image, let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
      fail("the picture could not be drawn")
   }

   do { try data.write(to: URL(fileURLWithPath: file)) } catch { fail(error.localizedDescription) }
   print(file)
}

func run() throws {
   guard CommandLine.arguments.count > 2 else { fail(usage) }
   let target = CommandLine.arguments[2]

   switch CommandLine.arguments[1] {
   case "scan":
      let started = Date()
      let tree = try DiskTree.scan(target)
      let seconds = Date().timeIntervalSince(started)
      let limit = whole("--limit", 12)
      try printJSON(ScanReport(
         tree: summary(tree, tree.root, depth: whole("--depth", 2), limit: limit),
         largestFiles: tree.largestFiles(in: tree.root, limit: max(1, limit)).map { summary(tree, $0, depth: 0, limit: 0) },
         bytesByKind: bytesByKind(tree), unreadFolders: tree.unreadFolders, seconds: seconds))

   case "sizes":
      print(String(decoding: try JSONEncoder().encode(DiskTree.scan(target).foldersReadWhole()), as: UTF8.self))

   case "map":
      guard let file = option("--out") else { fail("map needs --out <file.png>") }
      let tree = try DiskTree.scan(target)
      if let plan = option("--plan") {
         let planned = try PlannedTree(tree, applying: Plan.load(plan))
         savePicture(of: planned, changed: planned.isChanged, to: file)
      } else {
         savePicture(of: tree, changed: { _ in false }, to: file)
      }

   case "check":
      let plan = try Plan.load(target)
      let tree = try DiskTree.scan(plan.root)
      let planned = try PlannedTree(tree, applying: plan)
      try printJSON(PlanReport(
         steps: plan.steps.count, before: summary(tree, tree.root, depth: 1, limit: 40),
         after: summary(planned, planned.root, depth: 1, limit: 40), bytesToTrash: planned.trashedSize))

   case "apply":
      guard let journal = option("--journal") else { fail("apply needs --journal <file.json>, so it can be undone") }
      if FileManager.default.fileExists(atPath: journal) { fail("\(journal) already exists") }
      let plan = try Plan.load(target)
      _ = try PlannedTree(DiskTree.scan(plan.root), applying: plan)
      let result = try PlanRunner.apply(plan) { try PlanJournal.write($0, to: journal) }
      try printJSON(result)
      if result.problem != nil { exit(1) }

   case "undo":
      let result = try JSONDecoder().decode(PlanResult.self, from: Data(contentsOf: URL(fileURLWithPath: target)))
      let left = PlanRunner.undo(result.done)
      try printJSON(PlanResult(done: left, problem: left.isEmpty ? nil : "These changes could not be taken back."))
      if !left.isEmpty { exit(1) }

   default: fail(usage)
   }
}

do { try run() } catch { fail(error.localizedDescription) }
