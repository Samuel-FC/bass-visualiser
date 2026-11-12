// swift-tools-version: 6.0
// Bass visualiser — SwiftPM is the single source of truth (no .xcodeproj).
// Build the .app with `make app`, the DMG with `make dmg`. See CLAUDE.md.

import PackageDescription

let package = Package(
    name: "BassVisualiser",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "BassVisualiser", targets: ["BassVisualiser"]),
        .library(name: "BassCore", targets: ["BassCore"]),
    ],
    targets: [
        // Pure DSP / transcription / tab / export logic. No SwiftUI or AppKit.
        .target(
            name: "BassCore",
            linkerSettings: [
                .linkedFramework("Accelerate"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("CoreML"),
                .linkedFramework("CoreText"),
                .linkedFramework("CryptoKit"),
            ]
        ),
        // SwiftUI application shell.
        .executableTarget(
            name: "BassVisualiser",
            dependencies: ["BassCore"]
        ),
        .testTarget(
            name: "BassCoreTests",
            dependencies: ["BassCore"]
        ),
        // App-level tests (AppModel editing, undo, autosave) against the executable target.
        .testTarget(
            name: "BassVisualiserTests",
            dependencies: ["BassVisualiser", "BassCore"]
        ),
    ],
    // Explicit so the non-deprecated Package.init is selected (the CLT's PackageDescription
    // library doesn't export the old `swiftLanguageVersions:` initializer).
    swiftLanguageModes: [.v6]
)
