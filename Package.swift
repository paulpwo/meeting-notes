// swift-tools-version: 6.2
// Meeting Notes: a native macOS app that records a meeting (microphone + everything the Mac plays),
// then transcribes it on device and labels who said what. Processing runs fully local through
// FluidAudio (Nemotron multilingual and Parakeet v3 ASR, offline diarization, LocalVQE echo cancellation).
import PackageDescription

let swift5: [SwiftSetting] = [.swiftLanguageMode(.v5)]

let package = Package(
    name: "MeetingNotes",
    defaultLocalization: "en",
    platforms: [.macOS("14.2")],
    products: [
        .library(name: "MeetingNotesCore", targets: ["MeetingNotesCore"]),
        .executable(name: "meeting-notes-cli", targets: ["MeetingNotesCLI"]),
        .executable(name: "MeetingNotes", targets: ["MeetingNotesApp"]),
    ],
    dependencies: [
        // Same version the quality spike measured. Only the Diarizer trait: no TTS, no text normalization.
        .package(url: "https://github.com/FluidInference/FluidAudio.git", exact: "0.18.5", traits: ["Diarizer"]),
        // In-app updates from the GitHub releases (signed appcast, EdDSA).
        .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.10.1"),
    ],
    targets: [
        .target(
            name: "MeetingNotesCore",
            dependencies: [.product(name: "FluidAudio", package: "FluidAudio")],
            swiftSettings: swift5
        ),
        .executableTarget(
            name: "MeetingNotesCLI",
            dependencies: ["MeetingNotesCore"],
            swiftSettings: swift5
        ),
        .executableTarget(
            name: "MeetingNotesApp",
            dependencies: ["MeetingNotesCore", .product(name: "Sparkle", package: "Sparkle")],
            resources: [.process("Resources")],            swiftSettings: swift5
        ),
        .testTarget(
            name: "MeetingNotesCoreTests",
            dependencies: ["MeetingNotesCore"],
            resources: [.copy("Fixtures")],
            swiftSettings: swift5
        ),
    ]
)
