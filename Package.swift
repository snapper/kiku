// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SpeakerScribe",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "SpeakerScribe", targets: ["SpeakerScribe"]),
        .executable(name: "speakerscribe-mcp", targets: ["speakerscribe-mcp"]),
    ],
    dependencies: [
        // On-device ASR (Parakeet) + speaker diarization (pyannote Community-1) on Core ML / ANE.
        .package(url: "https://github.com/FluidInference/FluidAudio.git", from: "0.18.2")
    ],
    targets: [
        // Data model, alignment, retrieval, export and library I/O. No ML dependencies,
        // shared by the app and the MCP server.
        .target(
            name: "SpeakerScribeCore",
            path: "Sources/SpeakerScribeCore"
        ),
        .executableTarget(
            name: "SpeakerScribe",
            dependencies: [
                "SpeakerScribeCore",
                .product(name: "FluidAudio", package: "FluidAudio"),
            ],
            path: "Sources/SpeakerScribe"
        ),
        // Local MCP server (stdio) exposing the transcript library to Claude Desktop / Claude Code.
        .executableTarget(
            name: "speakerscribe-mcp",
            dependencies: ["SpeakerScribeCore"],
            path: "Sources/speakerscribe-mcp"
        ),
        .testTarget(
            name: "SpeakerScribeCoreTests",
            dependencies: ["SpeakerScribeCore"],
            path: "Tests/SpeakerScribeCoreTests"
        ),
    ],
    swiftLanguageModes: [.v5]
)
