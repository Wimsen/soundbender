// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Soundbender",
    platforms: [.macOS("26.0")],
    targets: [
        .executableTarget(
            name: "Soundbender",
            path: "Sources/Soundbender",
            exclude: ["Support"],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "SoundbenderTests",
            dependencies: ["Soundbender"],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
    ]
)
