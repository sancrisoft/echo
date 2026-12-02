// swift-tools-version: 6.2

import PackageDescription

// Transcription owns speech-to-text: the Parakeet Ultra model's identity and
// readiness, the post-stop batch pass over retained audio, and the layer that
// turns the model's raw token rows into a transcript a person can read —
// segment shaping, cross-channel echo dedup and chunking.
//
// Speaker is the channel it captured, never diarization: microphone is You,
// system audio is Others. An engine package — no SwiftUI, no AppKit, no
// default isolation (ADR-002).
let package = Package(
    name: "Transcription",
    platforms: [.macOS("15.6")],
    products: [
        .library(name: "Transcription", targets: ["Transcription"]),
    ],
    dependencies: [
        .package(path: "../EchoCore"),
        .package(path: "../ModelDelivery"),
        // Parakeet Ultra through its Core ML port: the model files, the batch
        // decode and its own transport. Pinned to the version the model was
        // measured on (0.18.5, which also repairs v3-family long-form decoding),
        // so an upgrade is a new measurement, never a drive-by.
        //
        // No traits: speech recognition only. The defaults would also link
        // FluidAudio's text-to-speech, its diarizer and a 94 MB prebuilt
        // text-normalization engine, none of which Echo runs.
        .package(url: "https://github.com/FluidInference/FluidAudio", exact: "0.18.5", traits: []),
    ],
    targets: [
        .target(
            name: "Transcription",
            dependencies: [
                .product(name: "EchoCore", package: "EchoCore"),
                .product(name: "ModelDelivery", package: "ModelDelivery"),
                .product(name: "FluidAudio", package: "FluidAudio"),
            ],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "TranscriptionTests",
            dependencies: [
                "Transcription",
                .product(name: "EchoCore", package: "EchoCore"),
                .product(name: "EchoCoreTestSupport", package: "EchoCore"),
                .product(name: "FluidAudio", package: "FluidAudio"),
            ],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
    ]
)
