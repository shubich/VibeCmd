// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "VibeCmd",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "Files"),
        .executableTarget(name: "VibeCmd", dependencies: ["Files"]),
        .testTarget(name: "FilesTests", dependencies: ["Files"])
    ]
)
