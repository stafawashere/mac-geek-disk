// swift-tools-version: 6.2
import PackageDescription

let package = Package(
   name: "mac-geek-disk",
   platforms: [.macOS(.v26)],
   products: [
      .library(name: "MacGeekDisk", targets: ["MacGeekDisk"]),
      .library(name: "MacGeekDiskUI", targets: ["MacGeekDiskUI"]),
      .executable(name: "mac-geek-disk", targets: ["mac-geek-disk"]),
      .executable(name: "MacGeekDiskApp", targets: ["MacGeekDiskApp"]),
   ],
   targets: [
      .target(name: "DiskScan", cSettings: [.unsafeFlags(["-O2"])]),
      .target(name: "MacGeekDisk", dependencies: ["DiskScan"]),
      .target(
         name: "MacGeekDiskUI",
         dependencies: ["MacGeekDisk"],
         swiftSettings: [.defaultIsolation(MainActor.self)]
      ),
      .executableTarget(
         name: "MacGeekDiskApp",
         dependencies: ["MacGeekDisk", "MacGeekDiskUI"],
         swiftSettings: [.defaultIsolation(MainActor.self)]
      ),
      .executableTarget(
         name: "mac-geek-disk",
         dependencies: ["MacGeekDisk", "MacGeekDiskUI"],
         swiftSettings: [.defaultIsolation(MainActor.self)]
      ),
      .testTarget(name: "MacGeekDiskTests", dependencies: ["MacGeekDisk"]),
   ]
)
