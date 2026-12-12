// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "RoomAnalyzer",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "RoomAnalyzer", targets: ["RoomAnalyzer"]),
        // The measuring maths (weighting filters, RTA, calibration, the Backstage protocol),
        // usable on its own and tested without a microphone.
        .library(name: "AnalyzerEngine", targets: ["AnalyzerEngine"]),
    ],
    targets: [
        // A lock-free single-producer, single-consumer sample buffer between the audio tap
        // and the measuring queue (C11 atomics: Swift's own need macOS 15).
        .target(name: "AudioRing", path: "Sources/AudioRing"),
        .target(name: "AnalyzerEngine", dependencies: ["AudioRing"], path: "Sources/AnalyzerEngine"),
        // Design tokens and the Figtree font loader (from Camera Control, adapted from Churchfront Kit, Apache 2.0).
        .target(name: "DesignKit", path: "Sources/DesignKit"),
        .executableTarget(
            name: "RoomAnalyzer",
            dependencies: ["AnalyzerEngine", "DesignKit"],
            path: "Sources/RoomAnalyzer"
        ),
        .testTarget(name: "AnalyzerEngineTests", dependencies: ["AnalyzerEngine"], path: "Tests/AnalyzerEngineTests"),
    ]
)
