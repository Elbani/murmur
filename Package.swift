// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Murmur",
    platforms: [.macOS(.v14)],
    dependencies: [
        // No traits: speech recognition only, without text-to-speech and diarization.
        .package(url: "https://github.com/FluidInference/FluidAudio.git", exact: "0.18.8", traits: []),
        // Whisper, for Albanian.
        .package(url: "https://github.com/argmaxinc/argmax-oss-swift.git", exact: "1.2.0"),
    ],
    targets: [
        .executableTarget(name: "Murmur", dependencies: [
            "FluidAudio", .product(name: "WhisperKit", package: "argmax-oss-swift"),
        ]),
    ],
    swiftLanguageModes: [.v5]
)
