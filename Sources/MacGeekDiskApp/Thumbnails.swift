import AppKit
import MacGeekDisk
import MacGeekDiskUI
import QuickLookThumbnailing

enum Thumbnails {
   private static let cache: NSCache<NSString, NSImage> = {
      let cache = NSCache<NSString, NSImage>()
      cache.countLimit = 600
      return cache
   }()

   static func known(for item: FileItem, side: CGFloat) -> NSImage? { cache.object(forKey: key(item, side)) }

   static func load(for item: FileItem, side: CGFloat) async -> NSImage? {
      if let known = known(for: item, side: side) { return known }
      if item.isFolder { return nil }

      let request = QLThumbnailGenerator.Request(
         fileAt: item.diskURL, size: CGSize(width: side, height: side), scale: 2, representationTypes: .thumbnail)
      request.iconMode = side <= 256
      guard let made = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request) else { return nil }

      let image = made.nsImage
      cache.setObject(image, forKey: key(item, side))
      return image
   }

   private static func key(_ item: FileItem, _ side: CGFloat) -> NSString {
      "\(Int(side)) \(item.modified?.timeIntervalSince1970 ?? 0) \(item.diskPath)" as NSString
   }
}

enum Dates {
   private static let formatter: DateFormatter = {
      let formatter = DateFormatter()
      formatter.dateStyle = .medium
      formatter.timeStyle = .short
      formatter.doesRelativeDateFormatting = true
      return formatter
   }()

   static func text(_ date: Date?) -> String { date.map(formatter.string) ?? "--" }
}

enum Tags {
   static let standard: [(name: String, color: NSColor)] = [
      ("Red", .systemRed), ("Orange", .systemOrange), ("Yellow", .systemYellow), ("Green", .systemGreen),
      ("Blue", .systemBlue), ("Purple", .systemPurple), ("Gray", .systemGray),
   ]

   static func dot(_ color: NSColor, side: CGFloat = 12) -> NSImage {
      NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
         color.setFill()
         NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1)).fill()
         return true
      }
   }

   static func color(_ name: String) -> NSColor? { standard.first { $0.name == name }?.color }
}

/// The preview column of the column and gallery views, and the Preview pane.
final class PreviewPane: NSView {
   private let picture = NSImageView()
   private let name = NSTextField(wrappingLabelWithString: "")
   private let detail = NSTextField(labelWithString: "")
   private let facts = NSGridView()
   private var shown: FileItem?
   private var loading: Task<Void, Never>?
   private let showsPicture: Bool

   init(showsPicture: Bool = true) {
      self.showsPicture = showsPicture
      super.init(frame: .zero)
      picture.imageScaling = .scaleProportionallyUpOrDown
      picture.isHidden = !showsPicture
      picture.setContentHuggingPriority(.defaultLow, for: .vertical)
      picture.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
      picture.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
      name.font = .systemFont(ofSize: 13, weight: .semibold)
      name.isSelectable = true
      detail.font = .systemFont(ofSize: 11)
      detail.textColor = .secondaryLabelColor
      facts.rowSpacing = 6
      facts.columnSpacing = 12

      let heading = NSTextField(labelWithString: "Information")
      heading.font = .systemFont(ofSize: 11, weight: .semibold)
      let stack = NSStackView(views: [picture, name, detail, heading, facts])
      stack.orientation = .vertical
      stack.alignment = .leading
      stack.spacing = 4
      stack.setCustomSpacing(12, after: picture)
      stack.setCustomSpacing(16, after: detail)
      stack.setCustomSpacing(8, after: heading)
      stack.translatesAutoresizingMaskIntoConstraints = false
      addSubview(stack)

      NSLayoutConstraint.activate([
         stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
         stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
         stack.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor, constant: 16),
         stack.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -16),
         picture.widthAnchor.constraint(equalTo: stack.widthAnchor),
         picture.heightAnchor.constraint(lessThanOrEqualToConstant: 240),
      ])
   }

   required init?(coder: NSCoder) { nil }

   func show(_ item: FileItem?) {
      loading?.cancel()
      isHidden = item == nil
      guard let item else { return }

      shown = item
      name.stringValue = item.name
      detail.stringValue = [item.kind, item.size.map(SizeText.short)].compactMap(\.self).joined(separator: " - ")
      while facts.numberOfRows > 0 { facts.removeRow(at: 0) }
      facts.subviews.forEach { $0.removeFromSuperview() }

      let rows = [
         ("Created", Dates.text(item.created)), ("Modified", Dates.text(item.modified)),
         ("Where", (item.path as NSString).deletingLastPathComponent), ("Tags", item.tags.joined(separator: ", ")),
      ]
      for (label, value) in rows where !value.isEmpty {
         let title = NSTextField(labelWithString: label)
         title.textColor = .secondaryLabelColor
         let text = NSTextField(labelWithString: value)
         text.lineBreakMode = .byTruncatingMiddle
         text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
         for part in [title, text] { part.font = .systemFont(ofSize: 11) }
         facts.addRow(with: [title, text])
      }

      if !showsPicture { return }
      picture.image = Icons.icon(for: item)
      loading = Task {
         let image = await Thumbnails.load(for: item, side: 512)
         let isCurrent = !Task.isCancelled && shown == item
         if let image, isCurrent { picture.image = image }
      }
   }
}
