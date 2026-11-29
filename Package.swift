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
        // The second opinion. Whisper, converted to CoreML by Argmax.
        //
        // **Why a second engine at all, rather than a better single one.** Parakeet is excellent
        // at English prose and destroys mathematics: a real trigonometry lecture came back with π
        // as "five", "by" and "high", and "radian" as "radium". No amount of post-processing fixes
        // that, because the information is already gone by the time the text exists. Two engines
        // with *different* training data and a different architecture fail differently, and where
        // they disagree is very nearly where the transcript is wrong. That disagreement is the
        // product here — see `TranscriptCombiner`.
        //
        // Pinned to a minor range for the same reason FluidAudio is: pre-1.0, and the transcribe
        // API does move. 0.9.x is what was verified against this build.
        .package(url: "https://github.com/argmaxinc/WhisperKit.git", .upToNextMinor(from: "0.9.0")),
        // Automatic updates for the direct-download Mac build (Q2: Sparkle with GitHub Releases).
        // A binary framework, so bundle.sh embeds Sparkle.framework in Contents/Frameworks and
        // signs its helpers inside-out. Sparkle 2 keeps its API stable within the major version.
        .package(url: "https://github.com/sparkle-project/Sparkle", .upToNextMajor(from: "2.10.1")),
    ],
    targets: [
        // Platform-neutral: the speech engine, the audio maths, the paths and the logging.
        // Nothing here may import AppKit, SwiftUI, ApplicationServices, IOKit or CoreGraphics —
        // that restriction is the whole point of the target, since this is what the iPhone app
        // compiles against. FluidAudio itself supports iOS 17+, so Parakeet comes along, and
        // WhisperKit declares iOS 16+ / macOS 13+, so it fits under this package's floor too.
        .target(
            name: "MurmurKit",
            dependencies: [
                .product(name: "FluidAudio", package: "FluidAudio"),
                .product(name: "WhisperKit", package: "WhisperKit"),
            ]
        ),
        // macOS-only: everything that needs an event tap, a pasteboard, a menu bar or a window.
        // Also the app logic and UI, kept in a library rather than the executable so the test
        // target can import it (an executable target's `main` symbol makes that awkward).
        .target(
            name: "MurmurCore",
            dependencies: [
                "MurmurKit",
                .product(name: "Sparkle", package: "Sparkle"),
            ]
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
