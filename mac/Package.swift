// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "LimpaHD",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(name: "LimpaHD", path: "Sources/LimpaHD")
    ]
)
