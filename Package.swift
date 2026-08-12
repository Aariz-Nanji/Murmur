// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Murmur",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Murmur", targets: ["MurmurMain"])
    ],
    dependencies: [
        // Parakeet TDT v3 on CoreML / Neural Engine — the speech engine.
        // Pinned to a minor range: FluidAudio is pre-1.0 and its ASR API does move between
        // minors. See README → Decisions.
        .package(url: "https://github.com/FluidInference/FluidAudio.git", .upToNextMinor(from: "0.15.5")),
    ],
    targets: [
        // All app logic and UI lives here so the test target can import it.
        // (An executable target's `main` symbol makes it awkward to link into tests.)
        .target(
            name: "MurmurCore",
            dependencies: [
                .product(name: "FluidAudio", package: "FluidAudio"),
            ]
        ),
        // Thin shim: just calls MurmurApp.main().
        .executableTarget(
            name: "MurmurMain",
            dependencies: ["MurmurCore"]
        ),
        .testTarget(
            name: "MurmurTests",
            dependencies: ["MurmurCore"]
        ),
    ]
)
