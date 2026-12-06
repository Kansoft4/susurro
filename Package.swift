// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Susurro",
    platforms: [.macOS("26.0")],
    targets: [
        .executableTarget(
            name: "Susurro",
            path: "Sources/Susurro",
            swiftSettings: [.swiftLanguageMode(.v5)]
        )
    ]
)
