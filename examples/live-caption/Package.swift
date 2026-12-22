// swift-tools-version:6.1
import PackageDescription

// whisper.cpp is linked statically from a local checkout.
// This package lives in whisper.cpp/examples/live-caption; build the libs with scripts/build-whisper.sh.
let whisperRoot = Context.packageDirectory + "/../.."
let whisperBuild = "\(whisperRoot)/build-static"

let package = Package(
    name: "LiveCaption",
    platforms: [.macOS(.v15)],
    dependencies: [
        // Diarizer-only trait: skips TTS resources and the prebuilt
        // NemoTextProcessing binary (see Phase 0 of speaker-separation-plan.md).
        .package(
            url: "https://github.com/FluidInference/FluidAudio.git",
            exact: "0.18.8",
            traits: ["Diarizer"]
        ),
    ],
    targets: [
        .target(
            name: "CWhisper",
            path: "Sources/CWhisper",
            cSettings: [
                .unsafeFlags([
                    "-I\(whisperRoot)/include",
                    "-I\(whisperRoot)/ggml/include",
                ]),
            ]
        ),
        .executableTarget(
            name: "LiveCaption",
            dependencies: ["CWhisper", .product(name: "FluidAudio", package: "FluidAudio")],
            path: "Sources/LiveCaption",
            swiftSettings: [
                .unsafeFlags([
                    "-Xcc", "-I\(whisperRoot)/include",
                    "-Xcc", "-I\(whisperRoot)/ggml/include",
                ]),
            ],
            linkerSettings: [
                .unsafeFlags([
                    "-L\(whisperBuild)/src",
                    "-L\(whisperBuild)/ggml/src",
                    "-L\(whisperBuild)/ggml/src/ggml-metal",
                    "-L\(whisperBuild)/ggml/src/ggml-blas",
                ]),
                .linkedLibrary("whisper"),
                .linkedLibrary("ggml"),
                .linkedLibrary("ggml-base"),
                .linkedLibrary("ggml-cpu"),
                .linkedLibrary("ggml-metal"),
                .linkedLibrary("ggml-blas"),
                .linkedLibrary("c++"),
                .linkedFramework("Accelerate"),
                .linkedFramework("Metal"),
                .linkedFramework("MetalKit"),
                .linkedFramework("Foundation"),
                // macOS 26+ only; weak so the app still launches on macOS 15.
                .unsafeFlags(["-Xlinker", "-weak_framework", "-Xlinker", "FoundationModels"]),
            ]
        ),
    ]
)
