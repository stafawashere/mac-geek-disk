#if DEBUG
import AppKit
import MacGeekDisk

/// Runs the window's own file actions on a throwaway folder and exits non-zero when the disk is not as expected.
enum Exercise {
   private static var failures = 0

   static func run(in folder: String) {
      setvbuf(stdout, nil, _IOLBF, 0)
      Task {
         for mode in ViewMode.allCases where mode != .map { await fileActions(in: folder, mode: mode) }
         await planActions(in: folder)
         print(failures == 0 ? "all actions passed" : "\(failures) failed")
         exit(failures == 0 ? 0 : 1)
      }
   }

   private static func names(_ folder: String) -> Set<String> {
      Set(((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).filter { !$0.hasPrefix(".") })
   }

   private static func expect(_ what: String, _ condition: () -> Bool) async {
      for _ in 0..<40 where !condition() { try? await Task.sleep(for: .milliseconds(50)) }
      let isMet = condition()
      if !isMet { failures += 1 }
      print(isMet ? "ok     " : "FAILED ", what)
   }

   private static func fileActions(in folder: String, mode: ViewMode) async {
      let browser = Browser(place: .folder(folder), mode: mode)
      let before = names(folder)
      await expect("\(mode): lists the folder") { Set(browser.items.map(\.name)) == before }

      browser.reveal([folder + "/old.zip"])
      browser.duplicate(nil)
      await expect("\(mode): duplicate") { names(folder) == before.union(["old copy.zip"]) }
      await expect("\(mode): new item appears in the window") { browser.items.contains { $0.name == "old copy.zip" } }
      browser.undo(nil)
      await expect("\(mode): undo duplicate") { names(folder) == before }
      browser.redo(nil)
      await expect("\(mode): redo duplicate") { names(folder) == before.union(["old copy.zip"]) }
      browser.undo(nil)
      await expect("\(mode): undo again") { names(folder) == before }

      browser.transfer([folder + "/old.zip"], into: folder + "/Work", copying: false)
      await expect("\(mode): move into a folder") { names(folder + "/Work").contains("old.zip") && !names(folder).contains("old.zip") }
      browser.undo(nil)
      await expect("\(mode): undo move") { names(folder) == before }

      if let item = FileReader.item(at: folder + "/old.zip") { browser.rename(item, to: "new.zip") }
      await expect("\(mode): rename") { names(folder).contains("new.zip") && !names(folder).contains("old.zip") }
      browser.undo(nil)
      await expect("\(mode): undo rename") { names(folder) == before }

      browser.reveal([folder + "/old.zip"])
      browser.moveToTrash(nil)
      await expect("\(mode): move to Trash") { !names(folder).contains("old.zip") }
      browser.undo(nil)
      await expect("\(mode): put back from the Trash") { names(folder) == before }
      browser.window?.close()
   }

   private static func planActions(in folder: String) async {
      let browser = Browser(place: .folder(folder), mode: .list)
      let before = names(folder)
      browser.togglePlan(nil)
      await expect("plan: starts") { browser.plan != nil }
      browser.changePlan { try $0.apply([.makeFolder(folder + "/Archive")]) }
      browser.transfer([folder + "/Work", folder + "/old.zip"], into: folder + "/Archive", copying: false)
      await expect("plan: window shows the new layout") { Set(browser.items.map(\.name)) == ["Archive", "Photos"] }
      await expect("plan: disk is untouched") { names(folder) == before }
      browser.undo(nil)
      await expect("plan: undo a planned change") { browser.items.contains { $0.name == "Work" } }
      browser.redo(nil)
      browser.carryOutPlan()
      await expect("plan: apply") { names(folder) == ["Archive", "Photos"] && names(folder + "/Archive") == ["Work", "old.zip"] }
      await expect("plan: ends after applying") { browser.plan == nil }
      browser.undo(nil)
      await expect("plan: undo takes it all back") { names(folder) == before }
      browser.window?.close()
   }
}
#endif
