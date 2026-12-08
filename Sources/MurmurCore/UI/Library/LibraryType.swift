import AppKit
import CoreText
import MurmurKit
import SwiftUI

/// Google Sans Flex for the Library window, at literal point sizes.
///
/// One variable file (`Resources/Fonts/GoogleSansFlex[…].ttf`, registered at launch through
/// `ATSApplicationFontsPath`), with weight chosen through the `wght` axis and `opsz` left on
/// automatic so large titles get the display cut. Onboarding's `PastelCards.font` asks for the
/// same family by name; this adds what a reading window needs on top: exact weights (400, 500,
/// 700), tabular figures, and the drawn line heights.
enum LibraryFont {

    static let familyName = "Google Sans Flex"

    /// 'wght' as a four-character code, the key CoreText's variation dictionary uses.
    private static let weightAxis = NSNumber(value: 0x7767_6874)

    static var isAvailable: Bool { NSFont(name: familyName, size: 12) != nil }

    /// The face at a weight on the 1–1000 axis, with tabular figures if asked.
    ///
    /// When the family is not registered the result is the system font at the nearest weight, so
    /// the hierarchy survives in another typeface instead of flattening.
    static func nsFont(
        family: String = familyName, size: CGFloat, weight: CGFloat, monospacedDigits: Bool = false
    ) -> NSFont {
        guard NSFont(name: family, size: size) != nil else {
            let system = systemWeight(weight)
            return monospacedDigits
                ? .monospacedDigitSystemFont(ofSize: size, weight: system)
                : .systemFont(ofSize: size, weight: system)
        }

        var attributes: [NSFontDescriptor.AttributeName: Any] = [
            .family: family,
            .variation: [weightAxis: NSNumber(value: Double(weight))],
        ]
        if monospacedDigits {
            attributes[.featureSettings] = [[
                NSFontDescriptor.FeatureKey.typeIdentifier: kNumberSpacingType,
                NSFontDescriptor.FeatureKey.selectorIdentifier: kMonospacedNumbersSelector,
            ]]
        }
        let descriptor = NSFontDescriptor(fontAttributes: attributes)
        return NSFont(descriptor: descriptor, size: size)
            ?? NSFont(name: family, size: size)
            ?? .systemFont(ofSize: size, weight: systemWeight(weight))
    }

    static func font(size: CGFloat, weight: CGFloat, monospacedDigits: Bool = false) -> Font {
        Font(nsFont(size: size, weight: weight, monospacedDigits: monospacedDigits) as CTFont)
    }

    private static func systemWeight(_ weight: CGFloat) -> NSFont.Weight {
        switch weight {
        case ..<450: return .regular
        case ..<550: return .medium
        case ..<650: return .semibold
        default: return .bold
        }
    }

    /// Log once per launch whether the face registered. `Font` reports nothing when it falls
    /// back, so without this a missing file is a window that looks slightly wrong.
    @MainActor
    static func auditOnce() {
        guard !hasAudited else { return }
        hasAudited = true
        if isAvailable {
            murmurLog(.info, Log.ui, "ui", "library font registered: \(familyName)")
        } else {
            murmurLog(.error, Log.ui, "ui",
                      "library font missing: \(familyName). Check Resources/Fonts and ATSApplicationFontsPath")
        }
    }

    @MainActor private static var hasAudited = false
}

/// One drawn text element: size, line height, weight on the axis, tracking in em.
struct LibraryTextStyle {
    let size: CGFloat
    let lineHeight: CGFloat
    let weight: CGFloat
    /// In em, as the tokens write it. Converted to points on application.
    let tracking: CGFloat
    let monospacedDigits: Bool

    init(
        _ size: CGFloat, _ lineHeight: CGFloat, weight: CGFloat = 400,
        tracking: CGFloat = 0, monospacedDigits: Bool = false
    ) {
        self.size = size
        self.lineHeight = lineHeight
        self.weight = weight
        self.tracking = tracking
        self.monospacedDigits = monospacedDigits
    }

    var nsFont: NSFont {
        LibraryFont.nsFont(size: size, weight: weight, monospacedDigits: monospacedDigits)
    }

    var font: Font { Font(nsFont as CTFont) }

    /// What to hand `lineSpacing`: the drawn line height less the font's own, because SwiftUI's
    /// `lineSpacing` is added to the natural leading rather than replacing it.
    var lineSpacing: CGFloat {
        let font = nsFont
        let natural = font.ascender - font.descender + font.leading
        return max(0, lineHeight - natural)
    }

    /// Half the extra leading, padded above and below so a single line still occupies the drawn
    /// line height and stacked labels keep the drawn rhythm.
    var verticalPadding: CGFloat { lineSpacing / 2 }
}

extension View {
    /// Apply a drawn text style: face, size, weight, tracking and leading in one modifier.
    func libraryText(_ style: LibraryTextStyle) -> some View {
        self.font(style.font)
            .tracking(style.tracking * style.size)
            .lineSpacing(style.lineSpacing)
            .padding(.vertical, style.verticalPadding)
    }
}

/// The Mac type ramp, one entry per role in `design-tokens.json › type.mac` that the Library
/// draws. `LibraryTypeTests` compares every entry with the JSON.
enum LibraryType {
    static let wordmark = LibraryTextStyle(22, 26, weight: 500)
    static let libraryTitle = LibraryTextStyle(40, 44, tracking: -0.01)
    static let librarySubtitle = LibraryTextStyle(15, 20)
    static let columnTitle = LibraryTextStyle(28, 32)
    static let cardTitle = LibraryTextStyle(21, 27)
    static let cardTitleWide = LibraryTextStyle(27, 34)
    static let cardTitleNarrow = LibraryTextStyle(17, 22)
    static let cardSummary = LibraryTextStyle(15, 22)
    static let cardMeta = LibraryTextStyle(13, 17)
    static let cardMetaNarrow = LibraryTextStyle(12, 16)
    static let chip = LibraryTextStyle(13, 17, weight: 500)
    static let progressTitle = LibraryTextStyle(18, 24)
    static let statusLine = LibraryTextStyle(13, 18)
    static let sidebarRow = LibraryTextStyle(14, 18)
    static let sidebarRowSelected = LibraryTextStyle(14, 18, weight: 500)
    static let sidebarCount = LibraryTextStyle(13, 16, monospacedDigits: true)
    static let sidebarHeading = LibraryTextStyle(13, 16, weight: 500)
    static let buttonSmall = LibraryTextStyle(13, 16, weight: 500)
    static let button = LibraryTextStyle(14, 18, weight: 500)
    static let readingTitle = LibraryTextStyle(38, 44, weight: 700, tracking: -0.01)
    static let readingMeta = LibraryTextStyle(15, 20)
    static let sectionHeading = LibraryTextStyle(17, 22, weight: 700)
    static let body = LibraryTextStyle(17, 30)
    static let outlineTime = LibraryTextStyle(14, 30, monospacedDigits: true)
    static let resultStatement = LibraryTextStyle(26, 34)
    static let bannerTitle = LibraryTextStyle(15, 20, weight: 700)
    static let bannerBody = LibraryTextStyle(14, 21)

    // Roles the note body needs that the tokens do not name. Each is an existing size at an
    // existing weight, so nothing here is a new step on the ramp.

    /// An outline heading, a definition's term, a question. Body size at medium weight.
    static let itemTitle = LibraryTextStyle(17, 26, weight: 500)
    /// A field label beside a record's value, and the folder tag.
    static let label = LibraryTextStyle(13, 17, weight: 500)
}
