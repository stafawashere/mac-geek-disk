import AppKit
import MacGeekDisk
import UniformTypeIdentifiers

/// A layout being worked out in a window. Nothing on disk changes until it is applied.
final class PlanSession {
   private(set) var tree: PlannedTree
   private var earlier: [PlannedTree] = []
   private var later: [PlannedTree] = []

   init(_ tree: DiskTree) { self.tree = PlannedTree(tree) }

   var root: String { tree.rootPath }
   var steps: Int { tree.plan.steps.count }
   var canUndo: Bool { !earlier.isEmpty }
   var canRedo: Bool { !later.isEmpty }

   func apply(_ steps: [PlanStep]) throws {
      var next = tree
      for step in steps { try next.apply(step) }
      earlier.append(tree)
      later = []
      tree = next
   }

   func load(_ plan: Plan) throws {
      guard plan.root == root else { throw FileChangeError.missing(plan.root) }
      let next = try PlannedTree(tree.base, applying: plan)
      earlier.append(tree)
      later = []
      tree = next
   }

   func undo() {
      guard let previous = earlier.popLast() else { return }
      later.append(tree)
      tree = previous
   }

   func redo() {
      guard let next = later.popLast() else { return }
      earlier.append(tree)
      tree = next
   }

   func contains(_ path: String) -> Bool { tree.node(at: path) != nil }

   func items(in folder: String) -> [FileItem] {
      guard let node = tree.node(at: folder) else { return [] }
      return tree.children(of: node).map { item($0, in: folder) }
   }

   private func item(_ node: NodeID, in folder: String) -> FileItem {
      let name = tree.name(of: node)
      let isAdded = node >= tree.base.count
      let path = folder == "/" ? "/" + name : folder + "/" + name
      let isFolder = tree.isFolder(node)
      let type = UTType(filenameExtension: (name as NSString).pathExtension)
      let isPackage = isFolder && (type?.conforms(to: .package) ?? false)
      let kind = isFolder && !isPackage ? "Folder" : type?.localizedDescription ?? "Document"

      return FileItem(
         path: path, diskPath: isAdded ? path : tree.base.path(of: node), name: name, isFolder: isFolder,
         isPackage: isPackage, size: tree.size(of: node), modified: tree.modified(of: node), created: nil, kind: kind,
         isHidden: name.hasPrefix("."), isPlanned: tree.isChanged(node))
   }
}

/// The strip above the files while a plan is open.
final class PlanBar: NSView {
   private let label = NSTextField(labelWithString: "")
   private let apply = NSButton(title: "Apply...", target: nil, action: nil)

   init(target: AnyObject, discard: Selector, save: Selector, applying: Selector) {
      super.init(frame: .zero)
      let symbol = NSImageView(image: NSImage(systemSymbolName: "pencil.and.outline", accessibilityDescription: nil) ?? NSImage())
      symbol.contentTintColor = .controlAccentColor
      let discardButton = NSButton(title: "Discard", target: target, action: discard)
      let saveButton = NSButton(title: "Save Plan...", target: target, action: save)
      apply.target = target
      apply.action = applying
      apply.bezelColor = .controlAccentColor
      label.font = .systemFont(ofSize: 12)
      label.lineBreakMode = .byTruncatingTail
      label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

      let space = NSView()
      space.setContentHuggingPriority(.init(1), for: .horizontal)
      let row = NSStackView(views: [symbol, label, space, discardButton, saveButton, apply])
      row.spacing = 8
      row.edgeInsets = NSEdgeInsets(top: 6, left: 14, bottom: 6, right: 14)
      row.translatesAutoresizingMaskIntoConstraints = false
      addSubview(row)
      NSLayoutConstraint.activate([
         row.leadingAnchor.constraint(equalTo: leadingAnchor),
         row.trailingAnchor.constraint(equalTo: trailingAnchor),
         row.topAnchor.constraint(equalTo: topAnchor),
         row.bottomAnchor.constraint(equalTo: bottomAnchor),
      ])
   }

   required init?(coder: NSCoder) { nil }

   func show(_ session: PlanSession) {
      let changes = session.steps == 1 ? "1 change" : "\(session.steps) changes"
      label.stringValue = session.steps == 0
         ? "Planning. Move things around freely, nothing on disk changes until you apply."
         : "Planning, \(changes). Nothing on disk changes until you apply."
      apply.isEnabled = session.steps > 0
   }
}
