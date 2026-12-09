// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Murmur",
    platforms: [.macOS(.v15)],
    dependencies: [
        // Speaker diarization for meetings ("who spoke when"), on the Neural Engine. Only its Diarizer
        // trait is switched on, so its text-to-speech and prebuilt text-normalisation engine stay out.
        .package(url: "https://github.com/FluidInference/FluidAudio.git", exact: "0.18.6", traits: ["Diarizer"]),
    ],
    targets: [
        .executableTarget(
            name: "Murmur",
            dependencies: [.product(name: "FluidAudio", package: "FluidAudio")],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
