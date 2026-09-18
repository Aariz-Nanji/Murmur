import SwiftUI
import MurmurKit

/// Every colour the app is allowed to draw, as one value.
///
/// **This file is the only place in the app where a colour literal may appear.** Not a style
/// preference — it is what makes user-supplied themes a feature rather than a rewrite. A palette
/// is a plain value handed to the views through `MurmurTheme`; a second one is a second
/// `MurmurPalette(...)` and an `.environment` call, and not one view changes. A single `Color.red`
/// or `#hex` written inside a view is a colour no theme can reach, and it is invisible until
/// somebody switches themes and finds one chip still orange.
///
/// The guard is greppable rather than compiler-enforced, and that is the honest position: Swift
/// has no way to ban `Color.red` in one file and allow it in another. What it has is
/// `Color(hex:)` being `fileprivate` here, so the *ergonomic* way to write a colour does not
/// exist anywhere else, and `rg '#[0-9A-Fa-f]{6}|Color\.(red|blue|green|orange|gray)' ios/` over
/// the views returning nothing.
///
/// ### Why the names are two layers
///
/// The stored properties are *roles* ("the surface a card sits on"), not hues ("warm charcoal").
/// A theme that is blue still has a `ground`. Where the design named something for its colour —
/// the six folder tints — the name is kept, because those six are a set the user is choosing
/// between rather than a role anything plays.
struct MurmurPalette: Equatable {

    // MARK: - The dark surface the library sits on

    /// Warm charcoal, deliberately not black. Black reads as an OLED power-saving choice; this
    /// reads as paper seen at night, which is the whole idea behind the light note screen and
    /// the dark library being the same product.
    let ground: Color
    /// A surface lifted off `ground` — sheets, unfiled cards, the inactive chip fill.
    let groundRaised: Color
    /// A surface pressed into `ground` — wells, the bottom fade's far end.
    let groundSunken: Color

    /// Primary text on the dark surface. 13.21:1 on `ground`.
    let ink: Color
    /// Secondary text on the dark surface. 5.77:1 on `ground` and 5.01:1 on `groundRaised`, so
    /// it clears AA for body text on both — measured, not assumed, and the reason it is not any
    /// dimmer.
    let inkMuted: Color
    /// Separators. 1.43:1 on `ground`, which is far below any text threshold and is meant to be:
    /// a hairline is decoration. Nothing that has to be *identified* may be drawn in it alone —
    /// see the chip, which is identified by its label and its tint dot rather than its outline.
    let hairline: Color

    // MARK: - The light surface the note screen will sit on

    // Carried here and unused by the library on purpose. The note screen is the next task, and
    // the alternative — adding five properties to the palette then — is the alternative where a
    // second theme written in between is missing exactly those five.

    let paper: Color
    let paperRaised: Color
    /// Primary text on a light surface. Also what a tinted card's text is drawn in: 8.57:1 on
    /// the worst of the six tints (clay), 10.09:1 on the best (tan).
    let inkDark: Color
    /// Secondary text on `paper`. **Not usable on a tinted card** — measured at 2.89:1 on clay
    /// through 3.40:1 on tan, which fails AA for body text on all six. `mutedInk(on:)` is what a
    /// card must use instead, and it exists because of those measurements.
    let inkDarkMuted: Color
    let hairlineLight: Color

    // MARK: - Action

    /// The one saturated colour. Record button, active chip, anything the user is meant to press.
    let accent: Color
    let accentPressed: Color
    /// Text and glyphs on top of `accent`. 4.32:1 — which clears AA for large text (and 14pt
    /// semibold counts) but is a shade under the 4.5:1 body threshold, so nothing small and thin
    /// is ever set in it. The active chip's label is 14pt semibold for that reason.
    let onAccent: Color

    /// Live recording. Distinct from `accent` so "armed" and "running" are not the same colour.
    let recording: Color
    /// Something needs a person. Shares `recording`'s hue because the app has exactly one warm
    /// alarm colour, and a second one invented for a badge would be a third meaning for red.
    ///
    /// A separate property rather than `recording` reused at the call site: a theme may well
    /// want to pull these apart, and a view asking for `recording` when it means "this upload is
    /// stuck" is a view that has to be edited to allow that.
    let attention: Color

    /// What a control floating over the screen casts behind it.
    ///
    /// A token, and it did not used to be one: the record button wrote `.black.opacity(0.42)`
    /// inline, which was the single colour literal left anywhere outside this file. It survived the
    /// library's redesign because a shadow feels like geometry rather than colour — and then this
    /// build added a second floating control and a third, and one exception became three copies of
    /// a number no theme could reach.
    ///
    /// It is genuinely a theme's business. A shadow on a warm charcoal ground and a shadow on a
    /// cold slate one are not the same colour if either is doing its job; `coldSlate` below sets a
    /// blue-black precisely so that the "Both palettes" preview at the foot of this file can show
    /// it moving, which is the only way anyone would ever notice it had stopped.
    ///
    /// Carries its own opacity rather than leaving views to write `.opacity(0.42)`, so the whole
    /// value — hue and strength — is one thing a theme replaces.
    let shadow: Color

    // MARK: - Folder tints

    // Muted on purpose. A more saturated set was tried and rejected — "too green" — and the
    // point of these is to group cards at a glance, not to label them.

    let sage: Color
    let tan: Color
    let clay: Color
    let slate: Color
    let moss: Color
    let rose: Color
    /// Unfiled. A raised neutral rather than a seventh tint, because "no folder" is an absence
    /// and a recording that happens to be unfiled must not look like a member of a group.
    let folderNone: Color

    // MARK: - Reading a tint

    /// The card fill for a folder tint.
    ///
    /// A `switch` over stored properties rather than a `[FolderTint: Color]` dictionary, and the
    /// difference matters the day a seventh tint is added: the switch fails to compile in every
    /// palette that has not been updated, while the dictionary compiles and returns nil, and the
    /// call site gets whatever the `??` said.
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

    /// Primary text on a card of this tint.
    ///
    /// The six tints are light, so they take `inkDark` (8.57:1 at worst). `folderNone` is dark,
    /// so it takes `ink` (8.43:1). Two answers from one function so no view ever has to know
    /// which side of the line a card is on — which is the mistake that ships an unreadable card
    /// the first time a new tint is added.
    func ink(on tint: FolderTint) -> Color {
        tint == .none ? ink : inkDark
    }

    /// Secondary text on a card of this tint — dates, footers, snippets.
    ///
    /// **Both values here are the result of measuring, not of picking.** The obvious choices
    /// both fail: `inkDarkMuted` on the tints measures 2.89–3.40:1, and `inkMuted` on
    /// `folderNone` measures 3.68:1. So secondary text is the *primary* ink held back with
    /// opacity, at the strongest setting that still reads as secondary:
    ///
    /// - `inkDark` at 0.75 over the six tints → 5.05:1 at worst (clay), 6.4:1 at best.
    /// - `ink` at 0.70 over `folderNone` → 5.08:1.
    ///
    /// Both clear AA for body text. Opacity rather than a new hex keeps these derived from the
    /// approved palette, so a theme that changes `inkDark` changes this with it instead of
    /// leaving a hardcoded near-black behind on a light theme.
    func mutedInk(on tint: FolderTint) -> Color {
        tint == .none ? ink.opacity(0.70) : inkDark.opacity(0.75)
    }

    /// The dot that marks a folder in the chip row.
    ///
    /// Only ever asked about one of the six. The chip row draws a dot beside a *folder* and no dot
    /// beside All or Unfiled, which is what makes those two read as views of the library rather
    /// than as two more folders — and it is also why `folderNone` measuring 1.57:1 against
    /// `ground` never becomes a problem: correct for a card fill, invisible as an 8pt dot, and
    /// never drawn as one.
    func dot(for tint: FolderTint) -> Color {
        fill(for: tint)
    }

    /// The status pill's fill, on a card of this tint.
    ///
    /// The card's own ink at a low opacity rather than a token of its own, which is the only way
    /// one value can sit on seven different backgrounds and stay legible on all of them: a fixed
    /// grey light enough for clay is invisible on `folderNone`. Measured at 6.78:1 (clay) through
    /// 7.91:1 (tan), and 5.94:1 on `folderNone` — comfortably clear of AA for the 13pt semibold
    /// label that goes in it.
    func pillFill(on tint: FolderTint) -> Color {
        ink(on: tint).opacity(0.13)
    }


    /// Secondary text that sits **in one of the backdrop's glows** rather than on flat `ground`.
    ///
    /// A measurement, not a preference. `inkMuted` is 5.77:1 on flat `ground` and that is what it
    /// was chosen for — but `FrostedBackdrop` puts an accent glow at up to 42% opacity behind the
    /// top-left of every screen, and over the brightest point of it the same token measures
    /// **3.51:1**, under the 4.5:1 AA needs for body text. The crossing point is around 22% glow,
    /// which in practice is the first two inches of a screen: a 46pt title's subtitle lands in it.
    ///
    /// So this is the same construction `mutedInk(on:)` uses for tinted cards — the *primary* ink
    /// held back with opacity, at the strongest setting that still reads as secondary — sized
    /// against the worst point of each of the three glows rather than against the flat colour:
    ///
    /// | over                  | warmDark | coldSlate |
    /// |-----------------------|----------|-----------|
    /// | flat `ground`         | 7.53:1   | 7.84:1    |
    /// | accent glow at 42%    | 5.07:1   | 5.34:1    |
    /// | clay glow at 26%      | 4.84:1   | 4.83:1    |
    /// | sage glow at 20%      | 5.35:1   | 5.52:1    |
    ///
    /// Opacity over `ink` rather than a new hex, so a theme that changes `ink` changes this with
    /// it. **Not a replacement for `inkMuted`**, which is still right everywhere the glow is weak —
    /// using this for every piece of secondary text would lift all of it to within a shade of the
    /// primary and flatten the hierarchy the two exist to make.
    var inkMutedOverGlow: Color { ink.opacity(0.72) }

    /// A control drawn directly on `ground` — the round overflow button, the chip row's outline.
    ///
    /// `ink` held right back rather than `groundRaised`, and the difference is that this composites
    /// over whatever the frosted backdrop put underneath. A flat `groundRaised` circle punches a
    /// visible hole in the accent glow behind it; a wash of ink takes the glow with it.
    var controlWash: Color { ink.opacity(0.08) }
}

// MARK: - The palettes

extension MurmurPalette {

    /// The shipped one. Warm, minimal, frosted; dark library, light note screen.
    ///
    /// Every value below is from the approved design (Paper file `Murmur-UI`, page "Main ui").
    /// Nothing here is derived or eyeballed — where a measurement said a token could not be used
    /// for something, the fix went into `mutedInk(on:)` above rather than into a nudged hex,
    /// because a nudged hex is a quiet disagreement with the design file.
    static let warmDark = MurmurPalette(
        ground: Color(hex: 0x2A2724),
        groundRaised: Color(hex: 0x35312D),
        groundSunken: Color(hex: 0x211E1C),
        ink: Color(hex: 0xF5F1EC),
        inkMuted: Color(hex: 0xA8A099),
        hairline: Color(hex: 0x443F3A),

        paper: Color(hex: 0xFFFFFF),
        paperRaised: Color(hex: 0xF7F4F1),
        inkDark: Color(hex: 0x1C1917),
        inkDarkMuted: Color(hex: 0x6B635C),
        hairlineLight: Color(hex: 0xE5DFD9),

        accent: Color(hex: 0xC25B3E),
        accentPressed: Color(hex: 0xA54B32),
        onAccent: Color(hex: 0xFFFFFF),
        recording: Color(hex: 0xD8674A),
        attention: Color(hex: 0xD8674A),

        // Exactly what the record button drew inline before this became a token — same colour,
        // same strength — so the shipped screen is unchanged by the move.
        shadow: Color(hex: 0x000000).opacity(0.42),

        sage: Color(hex: 0xB4BFAE),
        tan: Color(hex: 0xD6C2A4),
        clay: Color(hex: 0xD2AE9E),
        slate: Color(hex: 0xB2BDC6),
        moss: Color(hex: 0xC6C4A8),
        rose: Color(hex: 0xD3B4B4),
        folderNone: Color(hex: 0x4A4540)
    )

    /// A second theme, and the only honest proof that the first one is a theme rather than a
    /// habit.
    ///
    /// **This is not shipped and nothing selects it.** It exists because "the views contain no
    /// colours" is a claim, and a claim with one palette behind it is untestable — a view that had
    /// quietly hardcoded `Color.orange` would look exactly right for as long as the only palette
    /// was warm. Rendered beside `warmDark` in the "Both palettes" preview at the foot of this
    /// file, anything that failed to move is a literal somebody wrote in a view, visible at a
    /// glance rather than on the day a user picks a theme.
    ///
    /// It also makes the structure compiler-checked. Adding a token to `MurmurPalette` breaks this
    /// initialiser, so "every palette answers for every role" is a build error rather than
    /// something the next person is trusted to remember. The visual half of the check is the
    /// "Both palettes" preview at the foot of this file.
    ///
    /// Cold slate and a cobalt accent, chosen to share nothing with the warm theme: same roles,
    /// no common hue, so a leaked warm literal has nowhere to hide.
    static let coldSlate = MurmurPalette(
        ground: Color(hex: 0x1E232B),
        groundRaised: Color(hex: 0x2A3039),
        groundSunken: Color(hex: 0x161A20),

        ink: Color(hex: 0xEDF1F6),
        inkMuted: Color(hex: 0x98A3B2),
        hairline: Color(hex: 0x39414C),

        paper: Color(hex: 0xFFFFFF),
        paperRaised: Color(hex: 0xF2F5F9),
        inkDark: Color(hex: 0x141922),
        inkDarkMuted: Color(hex: 0x5C6675),
        hairlineLight: Color(hex: 0xDCE2EA),

        accent: Color(hex: 0x3D6FD4),
        accentPressed: Color(hex: 0x2F58AC),
        onAccent: Color(hex: 0xFFFFFF),
        recording: Color(hex: 0xE05263),
        attention: Color(hex: 0xE0A33A),

        // Blue-black rather than black, and deeper. Shares no hue with the warm theme's shadow, so
        // a control that went back to writing its own would be visible in the preview below.
        shadow: Color(hex: 0x00060F).opacity(0.52),

        sage: Color(hex: 0xA9C5C0),
        tan: Color(hex: 0xC3C8DA),
        clay: Color(hex: 0xAFC3DC),
        slate: Color(hex: 0xB6BECB),
        moss: Color(hex: 0xA8C4B4),
        rose: Color(hex: 0xC7B6D2),
        folderNone: Color(hex: 0x333B46)
    )
}

// MARK: - The proof that the views contain no colours

/// Every themed piece of the library, drawn in both palettes side by side.
///
/// **This is the check the token rule rests on, and it is here because the rule cannot be
/// compiled.** Swift has no way to ban `Color.orange` in a view, so "no view names a colour" is a
/// claim. With one palette it is also an unfalsifiable claim: a card that had quietly hardcoded a
/// warm literal would look exactly right for as long as the only theme was warm. `coldSlate`
/// shares no hue with `warmDark`, so anything that fails to move between these two columns is a
/// literal somebody wrote in a view, visible at a glance rather than on the day a user picks a
/// theme.
///
/// A gallery of the pieces rather than a preview of `LibraryView` itself, and that is not
/// laziness: `LibraryView` reads the Keychain and fetches from the server on `.task`, so a preview
/// of it renders an empty library and an error alert — the one state in which almost nothing
/// themed is on screen. The pieces are what carry the colour, so the pieces are what is rendered.
///
/// Covers each tint arm deliberately: a tinted card and an untinted one (`folderNone` takes the
/// other branch of every `ink(on:)`/`mutedInk(on:)` decision), an active chip and an inactive one,
/// and all four `CaptureBadge.Mark` cases through the status pills.
#Preview("Both palettes") {
    ScrollView {
        HStack(alignment: .top, spacing: 0) {
            PaletteGallery(palette: .warmDark, name: "warmDark")
            PaletteGallery(palette: .coldSlate, name: "coldSlate")
        }
    }
}

private struct PaletteGallery: View {

    let palette: MurmurPalette
    let name: String

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(name)
                .murmurText(.caption)
                .foregroundStyle(palette.inkMuted)

            // A filed recording and an unfiled one: the two branches of every `on tint:` decision.
            card(folderId: "physics", title: "Fluid Mechanics — Week 3", size: .full)
            card(folderId: nil, title: "Unfiled recording", size: .grid)

            HStack(spacing: 9) {
                FolderChip(title: "All", tint: nil, isActive: true) {}
                FolderChip(title: "Physics", tint: .sage, isActive: false) {}
            }

            // The presented screens' furniture, so a literal written into the Folders or Settings
            // screen shows up here as the piece that failed to change colour. Both swatch forms,
            // both buttons, and the group surface a settings row sits on.
            HStack(spacing: 10) {
                ForEach(FolderTint.assignable, id: \.self) { tint in
                    TintSwatch(tint: tint, isSelected: tint == .clay)
                }
                AutomaticSwatch(preview: .sage, isSelected: false)
                AutomaticSwatch(preview: nil, isSelected: false)
            }
            GroupLabel("ON THIS PHONE")
            GroupSurface {
                Text("Recordings waiting to upload")
                    .murmurText(.row)
                    .foregroundStyle(palette.ink)
                    .padding(14)
            }
            DonePill {}
            WideAccentButton(title: "New folder", systemImage: "folder.badge.plus") {}
            OutlinedDestructiveButton(title: "Forget this device", systemImage: "key.slash") {}

            // The recording screen's two states, in the one place a leaked literal would show up
            // as "the thing that failed to change colour". `recording` is the token this gallery
            // could not previously exercise at all, because nothing drew it.
            ReturnToRecordingButton(isPaused: false) {}
            ReturnToRecordingButton(isPaused: true) {}

            // All four marks, so a theme cannot make one of them unreadable unnoticed.
            ForEach(Array(marks.enumerated()), id: \.offset) { _, badge in
                StatusPill(badge: badge, tint: .clay, size: .grid)
            }

            WaitingCard(item: Self.queued) {}

            HStack(spacing: 14) {
                RecordButton(title: "Record a lecture", isDisabled: false) {}
                Image(systemName: "ellipsis").roundControl()
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.ground)
        .environment(\.murmurTheme, MurmurTheme(palette: palette))
    }

    private var marks: [CaptureBadge] {
        [
            CaptureBadge(mark: .done, label: "Notes ready"),
            CaptureBadge(mark: .working, label: "Making notes…"),
            CaptureBadge(mark: .attention, label: "Did not finish"),
            CaptureBadge(mark: .plain, label: "Transcript only"),
        ]
    }

    private func card(folderId: String?, title: String, size: CaptureCardSize) -> some View {
        CaptureCard(
            capture: CaptureSummary(
                id: folderId ?? "none",
                type: .lecture,
                title: title,
                startedAt: Date(timeIntervalSince1970: 1_700_000_000),
                durationSeconds: 3_120,
                status: "ready",
                hasNotes: true,
                folderId: folderId
            ),
            size: size,
            // Both branches of every `on tint:` decision: a real tint and the unfiled neutral.
            tint: FolderTint.forFolder(id: folderId),
            folderName: folderId == nil ? nil : "Physics",
            queueNote: nil,
            onRename: {},
            onMove: {},
            onDelete: {}
        )
    }

    private static let queued = QueuedCapture(payload: CapturePayload(
        clientId: UUID(),
        type: .lecture,
        title: "Not yet uploaded",
        startedAt: Date(timeIntervalSince1970: 1_700_000_000),
        durationSeconds: 300,
        transcript: TranscriptPayload(fullText: "…", segments: [], engine: "parakeet")
    ))
}

// MARK: - Hex

private extension Color {

    /// Deliberately `fileprivate` — see the note at the top of this file.
    ///
    /// An `Int` literal rather than a `String`, so `0xGGGGGG` is a compile error rather than a
    /// runtime nil that some `??` turns into magenta.
    ///
    /// `.sRGB` explicitly. `Color(red:green:blue:)` uses the extended range space, and the same
    /// numbers land marginally differently — not enough to notice on one swatch, enough that a
    /// card and its status pill stop matching if one is written each way.
    init(hex: Int) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: 1
        )
    }
}
