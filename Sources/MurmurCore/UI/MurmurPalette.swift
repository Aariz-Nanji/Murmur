import SwiftUI
import MurmurKit

/// Every colour the Library window is allowed to draw, as one value.
///
/// **This file is the only place in `Sources/MurmurCore/UI/` where a colour literal may appear.**
/// Not a style preference — it is what makes a second theme a value rather than a rewrite. A
/// single `Color.red` or `#hex` written inside a view is a colour no theme can reach, and it is
/// invisible until somebody switches themes and finds one row still beige.
///
/// The guard is greppable rather than compiler-enforced, and that is the honest position: Swift
/// has no way to ban `Color.red` in one file and allow it in another. What it has is `Color(hex:)`
/// being `fileprivate` here, so the *ergonomic* way to write a colour does not exist anywhere
/// else, and `rg '#[0-9A-Fa-f]{6}' Sources/MurmurCore/UI/` matching only this file.
///
/// ### Why this is a second copy of the iPhone's palette
///
/// `MurmurKit` may not import SwiftUI — see `Package.swift` — so `Color` cannot live in the shared
/// target, and the macOS design settled that views are written natively per platform. What the
/// two palettes share is **not code**: it is the token list in the Paper file "Murmur Ui", which
/// is the authority both are transcribed from. `ios/MurmurNotes/Design/MurmurPalette.swift` is the
/// other transcription; neither is derived from the other, and a token changing means editing
/// both, which is the cost of the purity rule and is cheaper than it sounds — these are the first
/// colours `Sources/MurmurCore/UI/` has ever contained.
///
/// ### Roles, not hues
///
/// The stored properties name what a colour *does* ("the surface a card sits on"), not what it
/// looks like ("warm charcoal"). A theme that is blue still has a `ground`. The six folder tints
/// keep their colour names because those six are a set the user chooses between rather than a role
/// anything plays.
struct MurmurPalette: Equatable {

    // MARK: - The light surface this window sits on

    let paper: Color
    /// Lifted off `paper` — the sidebar's intended fill, a selected lecture card, a practice
    /// question's answer block, a diagram card, a toolbar control.
    let paperRaised: Color
    /// Pressed into `paper`. Not drawn on this window; carried for the reason given below.
    let paperSunken: Color

    /// Primary text on a light surface. Titles, terms, headings.
    let inkDark: Color
    /// Secondary text on `paper` — eyebrows, stamps, counts, durations, field labels.
    let inkDarkMuted: Color
    /// Separators: the pane edges, the rule under a definition, the rule above the home footer.
    /// A hairline is decoration. Nothing that has to be *identified* may be drawn in it alone.
    let hairlineLight: Color

    // MARK: - The dark surface, carried and unused

    // The window is light-surface only in v1. These ship anyway, for exactly the reason the iOS
    // palette carried the light family before the note screen existed: a second theme written in
    // between would otherwise be missing precisely these properties, and the omission would only
    // surface on the day somebody tried to write one.

    let ground: Color
    let groundRaised: Color
    let groundSunken: Color
    let ink: Color
    let inkMuted: Color
    let hairline: Color

    // MARK: - Action

    /// The one saturated colour: the callout's left border, a question number, the home pane's
    /// footer dot.
    let accent: Color
    let accentPressed: Color
    /// Text and glyphs on top of `accent`.
    let accentInk: Color
    /// Live recording, and a lecture the Mac is still transcribing. Distinct from `accent` so
    /// "armed" and "running" are not the same colour.
    let recording: Color

    // MARK: - The three roles the artboard drew outside the token set

    /// The selected sidebar row, `#EAE3DB` as drawn.
    ///
    /// Close to `paperSunken` and not equal to it, and a named role rather than a literal in
    /// `FolderSidebar` because selection is a thing a theme has an opinion about. Under
    /// `NavigationSplitView`'s own selection this may well go unused on the shipped window — it is
    /// kept because the artboard specifies it and because the sidebar's material is the one
    /// deviation this design accepted, so the drawn value has to be reachable to compare against.
    let rowSelected: Color

    /// Note body text, `#3D3832` as drawn.
    ///
    /// `inkDark` held back would be close but is not equal, and "close" is how a design file and a
    /// build quietly diverge. Long-form reading text is its own role: it is the only text in this
    /// product measured in paragraphs, and a theme may well want it softer than a title without
    /// softening the title.
    let bodyInk: Color

    /// Secondary body text, `#5C554E` as drawn — a practice question's answer, a recent lecture's
    /// summary, the subhead under the home headline.
    ///
    /// Between `bodyInk` and `inkDarkMuted`, and distinct from both: `inkDarkMuted` is for
    /// twelve-point eyebrows and would be too light under sixteen-point prose.
    let bodyInkSecondary: Color

    // MARK: - Folder tints

    // Muted on purpose. The point of these is to group lectures at a glance, not to label them.

    let sage: Color
    let tan: Color
    let clay: Color
    let slate: Color
    let moss: Color
    let rose: Color
    /// Unfiled. A dark neutral rather than a seventh tint, because "no folder" is an absence.
    let folderNone: Color

    // MARK: - Reading a tint

    /// The colour for a folder tint.
    ///
    /// A `switch` over stored properties rather than a `[FolderTint: Color]` dictionary, and the
    /// difference matters the day a seventh tint is added: the switch fails to compile in every
    /// palette that has not been updated, while the dictionary compiles, returns nil, and the call
    /// site gets whatever the `??` said.
    func fill(for tint: FolderTint) -> Color {
        switch tint {
        case .sage: return sage
        case .tan: return tan
        case .clay: return clay
        case .slate: return slate
        case .moss: return moss
        case .rose: return rose
        case .none: return folderNone
        }
    }

    /// The 9×9 square beside a sidebar row, and the 6pt dot on a lecture card.
    ///
    /// The same colour as the fill today. A separate entry point because the two are different
    /// questions — `folderNone` measures 1.57:1 against a light ground and is correct as a fill
    /// while being invisible as a dot — and a theme that pulls them apart should not have to edit
    /// every call site to do it.
    func dot(for tint: FolderTint) -> Color {
        fill(for: tint)
    }
}

// MARK: - The shipped palette

extension MurmurPalette {

    /// The one shipped value. Warm, minimal; the light surface the artboards draw.
    ///
    /// Every hex below is a token from the Paper file "Murmur Ui", page "Desktop", plus the three
    /// roles the artboard drew outside that set. Nothing here is derived or eyeballed: a nudged
    /// hex is a quiet disagreement with the design file.
    static let warm = MurmurPalette(
        paper: Color(hex: 0xFFFFFF),
        paperRaised: Color(hex: 0xF7F4F1),
        paperSunken: Color(hex: 0xEFEAE4),

        inkDark: Color(hex: 0x1C1917),
        inkDarkMuted: Color(hex: 0x6B635C),
        hairlineLight: Color(hex: 0xE5DFD9),

        ground: Color(hex: 0x2A2724),
        groundRaised: Color(hex: 0x35312D),
        groundSunken: Color(hex: 0x211E1C),
        ink: Color(hex: 0xF5F1EC),
        inkMuted: Color(hex: 0xA8A099),
        hairline: Color(hex: 0x443F3A),

        accent: Color(hex: 0xC25B3E),
        accentPressed: Color(hex: 0xA54B32),
        accentInk: Color(hex: 0xFFFFFF),
        recording: Color(hex: 0xD8674A),

        rowSelected: Color(hex: 0xEAE3DB),
        bodyInk: Color(hex: 0x3D3832),
        bodyInkSecondary: Color(hex: 0x5C554E),

        sage: Color(hex: 0xB4BFAE),
        tan: Color(hex: 0xD6C2A4),
        clay: Color(hex: 0xD2AE9E),
        slate: Color(hex: 0xB2BDC6),
        moss: Color(hex: 0xC6C4A8),
        rose: Color(hex: 0xD3B4B4),
        folderNone: Color(hex: 0x4A4540)
    )
}

private extension Color {
    /// `0xRRGGBB`. A member of a file-scope `private` extension is visible to this file only, which
    /// is deliberate: this is the ergonomic way to write a colour, and it exists nowhere outside
    /// this file so that no view can reach for it.
    ///
    /// `.sRGB` explicitly: `Color(red:green:blue:)` uses the extended-range space, and the same
    /// numbers land marginally differently.
    init(hex: UInt32) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: 1
        )
    }
}
