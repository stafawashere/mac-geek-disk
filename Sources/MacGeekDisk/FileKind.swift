import Foundation

public enum FileKind: String, CaseIterable, Codable, Sendable {
   case image, video, audio, document, archive, code, application, other, folder

   public var title: String {
      switch self {
      case .image: "Images"
      case .video: "Movies"
      case .audio: "Music and sound"
      case .document: "Documents"
      case .archive: "Archives and disk images"
      case .code: "Code and text"
      case .application: "Programs and libraries"
      case .other: "Other"
      case .folder: "Folders"
      }
   }

   private static let extensions: [FileKind: String] = [
      .image: "jpg jpeg png heic heif gif tif tiff webp bmp svg icns ico raw dng cr2 cr3 nef arw psd ai avif car",
      .video: "mov mp4 m4v avi mkv webm mpg mpeg wmv flv braw r3d mts",
      .audio: "mp3 m4a aac wav aif aiff flac ogg opus caf mid midi",
      .document: "pdf doc docx xls xlsx ppt pptx pages numbers key epub rtf odt csv txt md html htm mobi",
      .archive: "zip gz tgz bz2 xz zst tar 7z rar dmg iso pkg xip sparseimage sparsebundle ipa pack",
      .code: "swift c h m mm cpp cc hpp py js ts tsx jsx mjs cjs json rs go rb java kt sh zsh css scss lua sql yml yaml toml xml plist map lock",
      .application: "app dylib so a o framework node wasm exe dll jar rlib swiftmodule pcm bin kext metallib",
   ]

   private static let byExtension: [String: FileKind] = {
      var table: [String: FileKind] = [:]
      for (kind, names) in extensions {
         for name in names.split(separator: " ") { table[String(name)] = kind }
      }
      return table
   }()

   public init(fileName: String) {
      guard let dot = fileName.utf8.lastIndex(of: UInt8(ascii: ".")), dot != fileName.startIndex else {
         self = .other
         return
      }

      let ending = fileName[fileName.index(after: dot)...].lowercased()
      self = Self.byExtension[ending] ?? .other
   }
}
