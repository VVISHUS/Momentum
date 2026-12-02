// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "Momentum",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "Momentum", path: "Sources/Momentum")
    ]
)
