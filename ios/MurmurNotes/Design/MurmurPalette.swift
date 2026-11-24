import SwiftUI
import MurmurKit

/// Every colour the app is allowed to draw, as one value.
///
/// **This file and `PastelTokens.swift` are the only places in the app where a colour literal may
/// appear.** A palette is a plain value handed to the views through `MurmurTheme`; a view that
/// writes `Color.red` or a hex is drawing a colour no palette can reach, and it is invisible until
/// somebody goes looking for it. The guard is greppable rather than compiler-enforced:
/// `rg '#[0-9A-Fa-f]{6}|0x[0-9A-Fa-f]{6}|Color\.(red|blue|green|orange|gray)' ios/MurmurNotes/Views`
/// returns nothing.
///
/// ### D · Pastel Cards
///
/// The shipped palette is `pastelCards`, built entirely from `PastelTokens` (themselves a copy of
/// `design-tokens.json`). It is dark-only: charcoal neutrals, seven pastels that belong to folders,
/// ink on every pastel, and one red that only ever means "recording now". There is no accent hue —
/// a primary action is a white button with an ink label — and no warning hue: words carry every
/// state (DESIGN.md › The No New Hues Rule).
///
/// The stored properties are *roles* ("the surface a card sits on"), not hues, so the screens that
/// were written against the earlier warm palette moved to D by this file changing, not by each of
/// them being edited.
struct MurmurPalette: Equatable {

    // MARK: - The dark surface

    /// Charcoal. The ground of every screen.
    let ground: Color
    /// Settings groups, sheets, the failed-card fill.
    let groundRaised: Color
    /// Below the ground: the state-chip fill.
    let groundSunken: Color

    /// Primary text on charcoal. 15.33:1.
    let ink: Color
    /// Secondary text on any dark surface. `tertiary` (#B5B5B5) rather than a dimmer grey so it is
    /// readable on all four surfaces, control included (5.46:1) — screens that may not be edited in
    /// this pass draw secondary text on whatever surface they like.
    let inkMuted: Color
    /// Dividers. Decoration only.
    let hairline: Color

    // MARK: - D roles

    /// The rounded-square control, filter chip, secondary button and banner fill.
    let control: Color
    /// A control while pressed.
    let controlPressed: Color
    /// The Record pill.
    let fab: Color
    /// The state chip on a card ("Notes did not generate").
    let chipFill: Color
    /// Note body text on charcoal.
    let inkBody: Color
    /// Status lines and explanations.
    let inkSecondary: Color
    /// Counts and settings values. Not on `control`.
    let inkQuiet: Color
    /// The library subtitle and footnotes. **Charcoal and sidebar only.**
    let inkFaint: Color
    /// Ink on a pastel.
    let inkOnCard: Color
    /// A summary line on a pastel.
    let inkOnCardSecondary: Color
    /// An unreached stage bar.
    let stagePending: Color
    /// The ink ring a recording dot carries on a pastel or on white.
    let recordingRing: Color

    // MARK: - The light surface the note screen still sits on

    // Dark-only is the design, but the note screen pins a light appearance and is outside this
    // pass (it moves to D with the rest of the reserved screens). Its tokens stay light until then.
    let paper: Color
    let paperRaised: Color
    /// Primary text on a light surface, and the ink on every pastel.
    let inkDark: Color
    let inkDarkMuted: Color
    let hairlineLight: Color

    // MARK: - Action

    /// Primary action: white. A primary button is a white fill with an ink label.
    let accent: Color
    let accentPressed: Color
    /// The label on `accent`. 16.97:1.
    let onAccent: Color

    /// Recording now. The one hue outside the pastels.
    let recording: Color
    /// Something needs a person. D has no warning hue, so this is white: the words say it.
    let attention: Color

    /// Only things that float (the Record pill, the Mark button) cast one.
    let shadow: Color

    // MARK: - Reading a tint

    /// The card fill for a folder tint: the folder's pastel. Unfiled is lilac.
    func fill(for tint: FolderTint) -> Color { tint.pastel.fill }

    /// Primary text on a card of this tint. Ink on every pastel, lilac included.
    func ink(on tint: FolderTint) -> Color { inkOnCard }

    /// Secondary text on a card of this tint: the pastel's own date ink, ≥ 4.5:1 on its fill.
    func mutedInk(on tint: FolderTint) -> Color { tint.pastel.dateInk }

    /// The folder's swatch in a chip row.
    func dot(for tint: FolderTint) -> Color { fill(for: tint) }

    /// A stage bar that is under way.
    func stageCurrent(for tint: FolderTint) -> Color { tint.pastel.stageCurrent }

    /// The state chip's fill on a card: always the dark chip.
    func pillFill(on tint: FolderTint) -> Color { chipFill }

    /// Kept for screens written against the frosted design: there are no glows any more, so muted
    /// text over the ground is just muted text.
    var inkMutedOverGlow: Color { inkMuted }

    /// A control drawn on the ground. Solid `control` in D, not a wash.
    var controlWash: Color { control }

    // Folder-tint names the older screens reach for directly.
    var sage: Color { fill(for: .sage) }
    var tan: Color { fill(for: .tan) }
    var clay: Color { fill(for: .clay) }
    var slate: Color { fill(for: .slate) }
    var moss: Color { fill(for: .moss) }
    var rose: Color { fill(for: .rose) }
    var folderNone: Color { fill(for: .none) }
}

// MARK: - The palette

extension MurmurPalette {

    /// D · Pastel Cards, the shipped palette. Every value is a `PastelTokens` value.
    static let pastelCards = MurmurPalette(
        ground: PastelNeutral.charcoal.color,
        groundRaised: PastelNeutral.raised.color,
        groundSunken: PastelNeutral.sidebar.color,
        ink: PastelText.primary.color,
        inkMuted: PastelText.tertiary.color,
        hairline: PastelNeutral.control.color,

        control: PastelNeutral.control.color,
        controlPressed: PastelNeutral.stagePending.color,
        fab: PastelNeutral.fab.color,
        chipFill: PastelNeutral.sidebar.color,
        inkBody: PastelText.body.color,
        inkSecondary: PastelText.secondary.color,
        inkQuiet: PastelText.quiet.color,
        inkFaint: PastelText.faint.color,
        inkOnCard: PastelText.onCard.color,
        inkOnCardSecondary: PastelText.onCardSecondary.color,
        stagePending: PastelNeutral.stagePending.color,
        recordingRing: PastelRecording.ring.color,

        paper: PastelNeutral.white.color,
        paperRaised: PastelText.body.color,
        inkDark: PastelText.onCard.color,
        // On white: 5.74:1. Grey, not a warm brown, so it reads as the same system.
        inkDarkMuted: Color(.sRGB, red: 0x5E / 255, green: 0x5E / 255, blue: 0x5E / 255, opacity: 1),
        hairlineLight: PastelText.secondary.color,

        accent: PastelNeutral.white.color,
        accentPressed: PastelText.secondary.color,
        onAccent: PastelText.onControlInverse.color,
        recording: PastelRecording.dot.color,
        attention: PastelText.primary.color,

        shadow: Color(.sRGB, red: 0, green: 0, blue: 0, opacity: 0.45)
    )
}
