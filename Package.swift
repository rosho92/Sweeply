// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Sweeply",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(name: "Sweeply", path: "Sources/Sweeply")
    ]
)
