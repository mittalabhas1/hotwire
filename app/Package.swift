// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Hotwire",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(name: "Hotwire", path: "Sources/Hotwire")
    ]
)
