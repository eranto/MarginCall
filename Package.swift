// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "MarginCall",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(name: "MarginCall", path: "Sources/MarginCall")
    ]
)
