// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "DiskBackup",
    platforms: [.macOS(.v13)],
    targets: [.executableTarget(name: "DiskBackup")]
)
