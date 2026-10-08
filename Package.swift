// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Whisperer",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "Whisperer",
            path: "Sources/Whisperer",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "WhispererTests",
            dependencies: ["Whisperer"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        )
    ]
)
