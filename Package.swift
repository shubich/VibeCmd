// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "VibeCmd",
    platforms: [.macOS(.v14)],
    targets: [
        .systemLibrary(name: "CArchive"),
        .target(name: "Files", dependencies: ["CArchive"]),
        .executableTarget(name: "VibeCmd", dependencies: ["Files"]),
        .testTarget(name: "FilesTests", dependencies: ["Files", "VibeCmd"])
    ]
)
