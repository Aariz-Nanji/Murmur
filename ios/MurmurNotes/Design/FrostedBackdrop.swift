import SwiftUI
import CoreGraphics
import UIKit

/// The library's background: three wide, heavily blurred glows over the ground colour.
///
/// The glows are what stop a screen of flat charcoal reading as an empty container. Their
/// positions come from the design file and they are deliberately off-canvas on three sides — a
/// glow whose edge is visible reads as a shape someone drew, while one that runs off the screen
/// reads as light coming from somewhere.
///
/// The grain is **not** here. It goes over the whole screen including the cards — see
/// `frostedGrain()` — and that is the difference between "a frosted surface" and "clean cards
/// floating on a textured background".
struct FrostedBackdrop: View {

    @Environment(\.murmurTheme) private var theme
    /// The exact setting this view exists to answer. Turned on, the glows and the grain are gone
    /// and the screen is a flat, opaque `ground`: everything a card sits on becomes one solid
    /// colour, which is what the setting is asking for. The cards keep their tints — those carry
    /// meaning (which folder), and removing them would take away information rather than blur.
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        let palette = theme.palette

        ZStack {
            palette.ground

            if !reduceTransparency {
                GeometryReader { proxy in
                    let size = proxy.size
                    ZStack {
                        // Accent, top-left, the brightest of the three — it sits behind the title
                        // and is what gives the screen its one warm corner.
                        glow(palette.accent, opacity: 0.42, diameter: 520, blur: 58)
                            .position(x: 140, y: 40)

                        // Clay, mid-right. Weaker, and warm rather than saturated, so the two do
                        // not read as two lights of the same kind.
                        glow(palette.clay, opacity: 0.26, diameter: 420, blur: 64)
                            .position(x: size.width + 40, y: 330)

                        // Sage, low-left. Cool, which is what keeps the bottom of a long scroll
                        // from looking like more of the top.
                        glow(palette.sage, opacity: 0.20, diameter: 440, blur: 70)
                            .position(x: 80, y: size.height - 250)
                    }
                }
                // The glows are decoration and must never intercept a tap meant for a card.
                .allowsHitTesting(false)
            }
        }
        .ignoresSafeArea()
    }

    /// One soft light.
    ///
    /// A `RadialGradient` into full transparency rather than a blurred circle: a blurred opaque
    /// circle still has a defined edge that the blur merely softens, and at this scale the edge is
    /// visible as a ring. The gradient has no edge to begin with; the blur is on top of it to kill
    /// the banding that a gradient this wide shows on an OLED panel.
    private func glow(
        _ colour: Color, opacity: Double, diameter: CGFloat, blur: CGFloat
    ) -> some View {
        RadialGradient(
            gradient: Gradient(stops: [
                .init(color: colour.opacity(opacity), location: 0),
                .init(color: colour.opacity(opacity * 0.38), location: 0.52),
                .init(color: colour.opacity(0), location: 1),
            ]),
            center: .center,
            startRadius: 0,
            endRadius: diameter / 2
        )
        .frame(width: diameter, height: diameter)
        .blur(radius: blur)
    }
}

// MARK: - Grain

extension View {
    /// Fine monochrome noise over everything underneath, cards included.
    ///
    /// Applied at the very top of the screen's stack rather than to the background, and that
    /// placement is the whole effect: grain *behind* the cards makes textured wallpaper with clean
    /// rectangles sitting on it; grain *over* them makes one frosted surface that the cards are
    /// part of.
    func frostedGrain(opacity: Double = 0.22) -> some View {
        modifier(FrostedGrain(opacity: opacity))
    }
}

private struct FrostedGrain: ViewModifier {
    let opacity: Double

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        content.overlay {
            if !reduceTransparency {
                Image(decorative: GrainTile.image, scale: 1, orientation: .up)
                    // Tiled, not stretched. A 128pt tile scaled to fill a 430pt-wide screen would
                    // be soft blobs rather than grain — the point of noise is that it is at the
                    // pixel scale.
                    .resizable(resizingMode: .tile)
                    .opacity(opacity)
                    // Over, not multiply: multiply only ever darkens, which on a dark ground
                    // subtracts texture from the shadows and leaves the highlights clean — the
                    // opposite of how film grain sits. Overlay moves both ways around the
                    // midpoint, so the tinted cards get texture as well as the ground.
                    .blendMode(.overlay)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
            }
        }
    }
}

/// The noise, generated once and tiled for ever after.
///
/// SwiftUI has no `feTurbulence`, so the design file's SVG filter has to be produced some other
/// way. The three candidates and why this is the one:
///
/// - **A bundled PNG.** A tile big enough not to visibly repeat is a large asset shipped in the
///   app, and it is fixed at one scale factor.
/// - **A `Shader`.** Correct and cheap on paper, but it is a Metal function evaluated per pixel
///   *per frame*, and this sits behind a scrolling grid. It also needs iOS 17's
///   `colorEffect`, and a compilation failure at runtime is a blank screen.
/// - **A `CGImage` built once and tiled.** The GPU repeats a 128×128 texture, which is what tiling
///   hardware is for, and the cost is one allocation at first use for the life of the process.
///
/// The tile is 128 square. Large enough that the repeat is not legible as a pattern at this
/// opacity, small enough to stay in cache.
@MainActor
private enum GrainTile {

    /// Built lazily, on first draw, and then never again.
    ///
    /// `@MainActor` on the enum rather than `nonisolated(unsafe)` on the property: `CGImage` is
    /// not `Sendable`, and under Swift 6's strict checking a global that is not isolated to
    /// something is a compile error rather than a comment promising it is fine. Only SwiftUI view
    /// bodies read this, and those are all on the main actor already, so the isolation costs
    /// nothing and the promise becomes the compiler's.
    static let image: CGImage = make(side: 128)

    private static func make(side: Int) -> CGImage {
        // 8-bit greyscale with an alpha channel, so the tile can be drawn straight over anything.
        // Alpha-only would be smaller but cannot express "lighter than the background", and the
        // overlay blend needs both directions.
        var pixels = [UInt8](repeating: 0, count: side * side * 2)

        // A fixed seed. The grain is generated rather than shipped, so without a seed it would be
        // different on every launch — and a background that is subtly different each time the app
        // opens is the kind of thing that is impossible to photograph and impossible to explain.
        var state: UInt64 = 0x9E37_79B9_7F4A_7C15

        for index in stride(from: 0, to: pixels.count, by: 2) {
            // xorshift64*. Good enough for visual noise, eight lines, no dependency, and — unlike
            // `Int.random(in:)` — identical on every device and every OS version.
            state ^= state >> 12
            state ^= state << 25
            state ^= state >> 27
            let value = UInt8(truncatingIfNeeded: (state &* 0x2545_F491_4F6C_DD1D) >> 33)

            // Luminance spread around the midpoint, so the overlay blend lightens as often as it
            // darkens. Compressed to a narrow band around 128: the raw 0–255 range is static, not
            // grain, and at 22% opacity it would still read as dirt on the screen.
            pixels[index] = UInt8(112 + Int(value) * 32 / 255)
            // Alpha varies too. With a flat alpha the tile is a uniform veil and the eye finds the
            // repeat; varying both is what makes 128 square look like noise rather than wallpaper.
            pixels[index + 1] = UInt8(150 + Int(value) * 105 / 255)
        }

        let data = CFDataCreate(nil, pixels, pixels.count)!
        let provider = CGDataProvider(data: data)!

        return CGImage(
            width: side,
            height: side,
            bitsPerComponent: 8,
            bitsPerPixel: 16,
            bytesPerRow: side * 2,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        )!
    }
}

// MARK: - The fade at the bottom

/// The gradient the grid scrolls away under, so the record button always has something behind it.
///
/// Into `groundSunken` rather than `ground`: the fade is where the screen ends, and ending on the
/// same colour it started on makes the bottom of a long scroll look like the middle of one. Stops
/// short of fully opaque (93% in the design) so a card sliding under it is dimmed rather than
/// clipped — the user can see there is more list down there.
struct BottomFade: View {

    @Environment(\.murmurTheme) private var theme

    var body: some View {
        LinearGradient(
            stops: [
                .init(color: theme.palette.groundSunken.opacity(0), location: 0),
                .init(color: theme.palette.groundSunken.opacity(0.72), location: 0.52),
                .init(color: theme.palette.groundSunken.opacity(0.93), location: 1),
            ],
            startPoint: .top,
            endPoint: .bottom
        )
        .frame(height: theme.metrics.bottomFade)
        .allowsHitTesting(false)
    }
}
