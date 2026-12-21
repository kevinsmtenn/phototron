// swift-tools-version:6.2
import PackageDescription

let package = Package(
    name: "Phototron",
    platforms: [.macOS(.v26)],
    targets: [
        .executableTarget(
            name: "Phototron",
            path: "Sources/Phototron",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "PhototronTests",
            dependencies: ["Phototron"],
            path: "Tests/PhototronTests",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
