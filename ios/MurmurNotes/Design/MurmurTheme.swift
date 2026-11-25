import SwiftUI
import MurmurKit

/// Everything a view needs to know about how the app looks, as one value in the environment.
///
/// One value and not two entries, because a palette and the shape language that goes with it are
/// a matched pair: a theme with 2pt corners is a different theme even if every colour is the same,
/// and two environment keys is two places for a screen to read one of them and miss the other.
///
/// ### How a second theme ships
///
/// ```swift
/// LibraryView().environment(\.murmurTheme, MurmurTheme(palette: .someOtherPalette))
/// ```
///
/// That is the whole change. No view is edited, because no view names a colour — every one of
/// them reaches `theme.palette` for it. D · Pastel Cards arrived exactly this way: the palette and
/// metrics below changed, and every screen moved with them. The debug component gallery
/// (`DesignGallery.swift`) renders every themed piece in one place for checking.
struct MurmurTheme: Equatable {

    var palette: MurmurPalette
    var metrics: MurmurMetrics

    init(palette: MurmurPalette, metrics: MurmurMetrics = .standard) {
        self.palette = palette
        self.metrics = metrics
    }

    /// What ships: D · Pastel Cards, dark only.
    static let pastelCards = MurmurTheme(palette: .pastelCards)
}

/// The shape and rhythm of the design: corner radii, gutters, the gaps between things.
///
/// Separate from the palette because they change independently — a user-supplied colour theme has
/// no business moving the record button — and stated as named roles rather than raw numbers so a
/// card and a sheet cannot drift apart when one of them is adjusted.
struct MurmurMetrics: Equatable {

    /// Cards, both sizes. 22 in the design file.
    var cardRadius: CGFloat
    /// Chips and the record button. Fully round — the design says 999, which in SwiftUI is any
    /// number past half the height, so `Capsule()` is what actually draws it and this is here for
    /// the places that need a number.
    var chipRadius: CGFloat
    /// Sheets and dialogs.
    var sheetRadius: CGFloat

    /// The screen's side margin.
    var gutter: CGFloat
    /// Between two cards, in both directions. The grid's column spacing and row spacing are the
    /// same number on purpose: unequal gaps are what makes a grid read as a list of pairs.
    var cardGap: CGFloat

    /// The record button's diameter.
    var recordButton: CGFloat
    /// How tall the fade at the bottom of the library is.
    var bottomFade: CGFloat

    /// A folder's tint swatch in a list row. 38 in the design file.
    ///
    /// **A fixed width, and that is the point rather than a detail.** The folder list draws a
    /// swatch, a name of any length, and a trailing `⋯`; laid out with spacing alone, the middle
    /// column's width varies per row and the swatches and the actions no longer line up down the
    /// list. Two fixed lanes and one flexible middle is what makes a list of rows read as a table.
    var swatch: CGFloat
    /// The trailing lane a row's `⋯` sits in — also the minimum tap target, which is why it is 44
    /// rather than the glyph's ~15.
    var rowAction: CGFloat
    /// A row's corner radius, for the pressed and selected washes drawn behind one.
    var rowRadius: CGFloat

    /// D · Pastel Cards (design-tokens.json › radius, size, space).
    static let standard = MurmurMetrics(
        cardRadius: PastelMetrics.cardRadius,
        chipRadius: 999,
        sheetRadius: 28,
        gutter: PastelMetrics.screenMargin,
        cardGap: PastelMetrics.cardGap,
        recordButton: PastelMetrics.fabHeight,
        bottomFade: 132,
        swatch: 38,
        rowAction: 44,
        rowRadius: PastelMetrics.controlRadius
    )}

// MARK: - The environment

private struct MurmurThemeKey: EnvironmentKey {
    /// The shipped theme, so a view that is rendered outside the app's root — a preview, a sheet
    /// presented into a fresh environment — is styled rather than blank. A default of "no theme"
    /// would make every such case a crash or an unstyled screen, and both are worse than a screen
    /// that is merely not the theme the user picked.
    static let defaultValue = MurmurTheme.pastelCards
}

extension EnvironmentValues {
    var murmurTheme: MurmurTheme {
        get { self[MurmurThemeKey.self] }
        set { self[MurmurThemeKey.self] = newValue }
    }
}

// MARK: - Reaching a folder's tint

extension MurmurTheme {
    /// The tint a capture's card is filled with.
    ///
    /// Here rather than at each call site so that "which colour is this recording?" has one
    /// answer — and since folders can now carry a colour the user chose, that answer needs the
    /// folder list to give it. Three cases, in order:
    ///
    ///  * No folder → `none`, the unfiled neutral.
    ///  * A folder the screen is holding → its `displayTint`, which honours a chosen colour and
    ///    derives one otherwise.
    ///  * A folder the screen has **not** loaded yet → derived from the id.
    ///
    /// That third case is why this does not simply look the folder up and give `none` when it is
    /// missing. The library draws cards on a cold launch before `listFolders` has returned, and a
    /// filed recording flashing up in the "no folder" neutral and then changing colour is worse
    /// than one that is briefly the derived colour — which, for every folder nobody has recoloured,
    /// is the right colour anyway.
    ///
    /// `FolderTint.forFolder(id:)`'s derivation is keyed on the folder's id, so a folder keeps its
    /// colour through a rename — see that type.
    func tint(forFolder id: String?, in folders: [Folder]) -> FolderTint {
        guard let id, !id.isEmpty else { return .none }
        return folders.first { $0.id == id }?.displayTint ?? FolderTint.derived(from: id)
    }
}
