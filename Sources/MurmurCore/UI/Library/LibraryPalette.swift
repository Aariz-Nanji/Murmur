import MurmurKit
import SwiftUI

/// The colours the Library window draws in: Design D · Pastel Cards, dark only.
///
/// The neutrals and text greys are onboarding's `PastelCards`, reused rather than restated, so the
/// two D surfaces on the Mac cannot drift apart. What onboarding never needed is added here from
/// MurmurKit's tokens (`PastelTint`, `PastelToken`): the seven folder pastels with their date
/// inks and stage colours, the faint grey, and the secondary ink on a card. No hex literal appears
/// in this directory; a colour reaches a view only through this type.
enum LibraryPalette {

    // MARK: - Grounds (PastelCards)

    static let charcoal = PastelCards.charcoal
    static let sidebar = PastelCards.sidebar
    static let raised = PastelCards.raised
    static let control = PastelCards.control
    static let controlHover = PastelCards.controlHover
    static let hairline = PastelCards.hairline

    // MARK: - Text on charcoal (PastelCards)

    static let textPrimary = PastelCards.textPrimary
    static let textBody = PastelCards.textBody
    static let textSecondary = PastelCards.textSecondary
    static let textTertiary = PastelCards.textTertiary
    static let textQuiet = PastelCards.textQuiet
    /// Only on `charcoal` or `sidebar`: it fails on `raised` and on a control.
    static let textFaint = Color(PastelToken.textFaint)

    // MARK: - Ink on a pastel

    static let inkOnCard = PastelCards.inkOnCard
    static let inkOnCardSecondary = Color(PastelToken.inkOnCardSecondary)

    // MARK: - Stages

    static let stagePending = Color(PastelToken.stagePending)

    // MARK: - The folder's pastel

    /// The card fill, the swatch, a done stage segment, status words on charcoal.
    static func fill(_ tint: FolderTint) -> Color { Color(tint.pastelTint.fill) }
    /// Date and duration on a filled card.
    static func dateInk(_ tint: FolderTint) -> Color { Color(tint.pastelTint.dateInk) }
    /// The stage segment under way.
    static func stageCurrent(_ tint: FolderTint) -> Color { Color(tint.pastelTint.stageCurrent) }
}

/// Shapes and measures from `design-tokens.json`.
enum LibraryMetrics {
    static let sidebarWidth: CGFloat = 232
    static let cardColumnWidth: CGFloat = 388
    static let readingMeasure: CGFloat = 680
    static let readingMargin: CGFloat = 56
    static let homeMargin: CGFloat = 32
    static let toolbarHeight: CGFloat = 64

    static let radiusCard: CGFloat = 12
    static let radiusControl: CGFloat = 12
    static let radiusSmallButton: CGFloat = 10
    static let radiusChip: CGFloat = 8
    static let radiusSegmentInner: CGFloat = 9
    static let radiusSwatch: CGFloat = 3
    static let radiusStage: CGFloat = 3

    static let control: CGFloat = 40
    static let sidebarRow: CGFloat = 34
    static let swatch: CGFloat = 12
    static let stageHeight: CGFloat = 5
    static let stageGap: CGFloat = 4
    static let outlineWidth: CGFloat = 2
    static let dash: [CGFloat] = [6, 4]
    static let selectionGap: CGFloat = 3
    static let selectionRing: CGFloat = 2

    static let cardGap: CGFloat = 12
    static let cardGapNarrow: CGFloat = 10
    /// The narrowest a Home grid column gets before the grid drops a column.
    static let minGridColumn: CGFloat = 228
}

private extension Color {
    /// sRGB, from a MurmurKit token. File-private so no view can reach for a colour directly.
    init(_ token: HexColor) {
        self.init(.sRGB, red: token.red, green: token.green, blue: token.blue, opacity: 1)
    }
}
