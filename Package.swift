// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Susurro",
    platforms: [.macOS("26.0")],
    targets: [
        // Motor de IA (llama.cpp con Metal). Lo descarga scripts/fetch-llama.sh.
        .binaryTarget(name: "llama", path: "Vendor/llama.xcframework"),
        .executableTarget(
            name: "Susurro",
            dependencies: ["llama"],
            path: "Sources/Susurro",
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]
        ),
    ]
)
