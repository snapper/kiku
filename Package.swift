// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SpeakerScribe",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "SpeakerScribe", targets: ["SpeakerScribe"])
    ],
    dependencies: [
        // On-device ASR (Parakeet) + speaker diarization (pyannote Community-1) on Core ML / ANE.
        .package(url: "https://github.com/FluidInference/FluidAudio.git", from: "0.18.2")
    ],
    targets: [
        .executableTarget(
            name: "SpeakerScribe",
            dependencies: [.product(name: "FluidAudio", package: "FluidAudio")],
            path: "Sources/SpeakerScribe"
        )
    ],
    swiftLanguageModes: [.v5]
)
