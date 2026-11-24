import SwiftUI

/// The ground every screen sits on.
///
/// The name is the earlier design's: three blurred colour glows and a film-grain overlay. D ·
/// Pastel Cards is flat — surfaces are tonal layers and the pastels carry the identity, so a glow
/// behind a card would be a second, unowned colour (DESIGN.md › Elevation & Depth). The type keeps
/// its name and its call sites so every screen that drew the frosted ground, including the ones
/// this pass may not edit, now draws charcoal without being touched.
struct FrostedBackdrop: View {

    @Environment(\.murmurTheme) private var theme

    var body: some View {
        theme.palette.ground
            .ignoresSafeArea()
    }
}

extension View {
    /// Was a film-grain overlay. D has no texture, so this is now a no-op kept for its call sites.
    func frostedGrain(opacity: Double = 0.22) -> some View {
        self
    }
}

/// The space at the foot of a scrolling screen that a floating control sits over.
///
/// Was a gradient into the sunken ground. D draws no fade — cards run under the Record pill, which
/// carries its own shadow — so this is now empty room of the same height, kept for its call sites.
struct BottomFade: View {

    @Environment(\.murmurTheme) private var theme

    var body: some View {
        Color.clear
            .frame(height: theme.metrics.bottomFade)
            .allowsHitTesting(false)
    }
}
