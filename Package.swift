// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "SonoraDJCore",
    platforms: [.iOS(.v17), .macOS(.v13)],
    products: [.library(name: "AudioStreaming", targets: ["AudioStreaming"])],
    targets: [
        .target(name: "MeloDJ", path: "vendor/AudioStreaming/Sources/MeloDJ"),
        .target(name: "AudioStreaming", dependencies: ["MeloDJ"],
                path: "vendor/AudioStreaming/Sources/AudioStreaming/DJ")
    ],
    cxxLanguageStandard: .cxx17
)
