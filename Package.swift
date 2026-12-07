// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Susurro",
    platforms: [.macOS("14.2")],   // 14.2: captura del audio de las llamadas (process tap)
    targets: [
        // Motor de IA (llama.cpp con Metal). Lo descarga scripts/fetch-llama.sh.
        .binaryTarget(name: "llama", path: "Vendor/llama.xcframework"),
        .executableTarget(
            name: "Susurro",
            dependencies: ["llama"],
            path: "Sources/Susurro",
            swiftSettings: [.swiftLanguageMode(.v5)],
            // FoundationModels (Apple Intelligence) solo existe desde macOS 26: enlace débil para abrir en 14 y 15.
            linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks",
                                           "-Xlinker", "-weak_framework", "-Xlinker", "FoundationModels"])]
        ),
    ]
)
