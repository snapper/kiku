// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Kiku",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Kiku", targets: ["Kiku"]),
        .executable(name: "kiku-mcp", targets: ["kiku-mcp"]),
    ],
    dependencies: [
        // On-device ASR (Parakeet) + speaker diarization (pyannote Community-1) on Core ML / ANE.
        .package(url: "https://github.com/FluidInference/FluidAudio.git", from: "0.18.2")
    ],
    targets: [
        // Data model, alignment, retrieval, export and library I/O. No ML dependencies,
        // shared by the app and the MCP server.
        .target(
            name: "KikuCore",
            path: "Sources/KikuCore"
        ),
        .executableTarget(
            name: "Kiku",
            dependencies: [
                "KikuCore",
                .product(name: "FluidAudio", package: "FluidAudio"),
            ],
            path: "Sources/Kiku"
        ),
        // Local MCP server (stdio) exposing the transcript library to Claude Desktop / Claude Code.
        .executableTarget(
            name: "kiku-mcp",
            dependencies: ["KikuCore"],
            path: "Sources/kiku-mcp"
        ),
        .testTarget(
            name: "KikuCoreTests",
            dependencies: ["KikuCore"],
            path: "Tests/KikuCoreTests"
        ),
    ],
    swiftLanguageModes: [.v5]
)
