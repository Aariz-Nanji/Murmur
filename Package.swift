// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Murmur",
    // iOS is here for MurmurKit, not for the Mac app. SwiftPM applies `platforms` to the whole
    // package, so MurmurCore inherits an iOS deployment target it can never satisfy — that is
    // fine as long as nothing asks SwiftPM to build MurmurCore for iOS. The iOS app (sub-project
    // 3) depends on the MurmurKit *product*, which pulls in only the neutral target.
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [
        .executable(name: "Murmur", targets: ["Murmur"]),
        // The shared transcription layer, for the iPhone app and anything else that needs
        // speech-to-text without a Mac attached.
        .library(name: "MurmurKit", targets: ["MurmurKit"]),
    ],
    dependencies: [
        // Parakeet TDT v3 on CoreML / Neural Engine — the speech engine.
        // Pinned to a minor range: FluidAudio is pre-1.0 and its ASR API does move between
        // minors. See README → Decisions.
        .package(url: "https://github.com/FluidInference/FluidAudio.git", .upToNextMinor(from: "0.15.5")),
    ],
    targets: [
        // Platform-neutral: the speech engine, the audio maths, the paths and the logging.
        // Nothing here may import AppKit, SwiftUI, ApplicationServices, IOKit or CoreGraphics —
        // that restriction is the whole point of the target, since this is what the iPhone app
        // compiles against. FluidAudio itself supports iOS 17+, so Parakeet comes along.
        .target(
            name: "MurmurKit",
            dependencies: [
                .product(name: "FluidAudio", package: "FluidAudio"),
            ]
        ),
        // macOS-only: everything that needs an event tap, a pasteboard, a menu bar or a window.
        // Also the app logic and UI, kept in a library rather than the executable so the test
        // target can import it (an executable target's `main` symbol makes that awkward).
        .target(
            name: "MurmurCore",
            dependencies: ["MurmurKit"]
        ),
        // Thin shim: just calls MurmurApp.main().
        .executableTarget(
            name: "Murmur",
            dependencies: ["MurmurCore"]
        ),
        .testTarget(
            name: "MurmurTests",
            dependencies: ["MurmurCore", "MurmurKit"]
        ),
    ]
)
