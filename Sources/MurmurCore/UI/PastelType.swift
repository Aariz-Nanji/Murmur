import AppKit
import CoreText
import MurmurKit
import SwiftUI

/// Google Sans Flex for every Design D surface on the Mac (Library, popover, meeting offer, HUD,
/// Settings, onboarding), at literal point sizes.
///
/// One variable file (`Resources/Fonts/GoogleSansFlex[…].ttf`, registered at launch through
/// `ATSApplicationFontsPath`), with weight chosen through the `wght` axis and `opsz` left on
/// automatic so large titles get the display cut. `PastelCards.font` resolves through this type
/// too, so there is one place that decides the face: exact weights (400, 500, 600, 700), tabular
/// figures, and the drawn line heights.
enum PastelFont {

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
            murmurLog(.info, Log.ui, "ui", "design font registered: \(familyName)")
        } else {
            murmurLog(.error, Log.ui, "ui",
                      "design font missing: \(familyName). Check Resources/Fonts and ATSApplicationFontsPath")
        }
    }

    @MainActor private static var hasAudited = false
}

/// One drawn text element: size, line height, weight on the axis, tracking in em.
struct PastelTextStyle {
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
        PastelFont.nsFont(size: size, weight: weight, monospacedDigits: monospacedDigits)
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
    func pastelText(_ style: PastelTextStyle) -> some View {
        self.font(style.font)
            .tracking(style.tracking * style.size)
            .lineSpacing(style.lineSpacing)
            .padding(.vertical, style.verticalPadding)
    }
}

/// The Mac type ramp, one entry per role in `design-tokens.json › type.mac` that the app draws.
/// `PastelTypeTests` compares every entry with the JSON.
enum PastelType {
    static let wordmark = PastelTextStyle(22, 26, weight: 500)
    static let libraryTitle = PastelTextStyle(40, 44, tracking: -0.01)
    static let librarySubtitle = PastelTextStyle(15, 20)
    static let columnTitle = PastelTextStyle(28, 32)
    static let cardTitle = PastelTextStyle(21, 27)
    static let cardTitleWide = PastelTextStyle(27, 34)
    static let cardTitleNarrow = PastelTextStyle(17, 22)
    static let cardSummary = PastelTextStyle(15, 22)
    static let cardMeta = PastelTextStyle(13, 17)
    static let cardMetaNarrow = PastelTextStyle(12, 16)
    static let chip = PastelTextStyle(13, 17, weight: 500)
    static let progressTitle = PastelTextStyle(18, 24)
    static let statusLine = PastelTextStyle(13, 18)
    static let sidebarRow = PastelTextStyle(14, 18)
    static let sidebarRowSelected = PastelTextStyle(14, 18, weight: 500)
    static let sidebarCount = PastelTextStyle(13, 16, monospacedDigits: true)
    static let sidebarHeading = PastelTextStyle(13, 16, weight: 500)
    static let buttonSmall = PastelTextStyle(13, 16, weight: 500)
    static let button = PastelTextStyle(14, 18, weight: 500)
    static let readingTitle = PastelTextStyle(38, 44, weight: 700, tracking: -0.01)
    static let readingMeta = PastelTextStyle(15, 20)
    static let sectionHeading = PastelTextStyle(17, 22, weight: 700)
    static let body = PastelTextStyle(17, 30)
    static let outlineTime = PastelTextStyle(14, 30, monospacedDigits: true)
    static let resultStatement = PastelTextStyle(26, 34)
    static let bannerTitle = PastelTextStyle(15, 20, weight: 700)
    static let bannerBody = PastelTextStyle(14, 21)
    static let stageLabel = PastelTextStyle(11, 14)
    static let buttonLarge = PastelTextStyle(15, 18, weight: 500)
    static let popoverTitle = PastelTextStyle(22, 26)
    static let popoverTimer = PastelTextStyle(40, 42, weight: 500, tracking: -0.02, monospacedDigits: true)
    static let popoverBody = PastelTextStyle(13, 19)
    static let settingsGroup = PastelTextStyle(15, 18, weight: 500)
    static let settingsRowTitle = PastelTextStyle(13, 16, weight: 600)
    static let settingsRowDetail = PastelTextStyle(12, 17)
    static let settingsTab = PastelTextStyle(11, 14)
    static let settingsTabSelected = PastelTextStyle(11, 14, weight: 600)

    // Roles the tokens do not name. Each is an existing size at an existing weight, so nothing
    // here is a new step on the ramp.

    /// An outline heading, a definition's term, a question. Body size at medium weight.
    static let itemTitle = PastelTextStyle(17, 26, weight: 500)
    /// A field label beside a record's value, and the folder tag.
    static let label = PastelTextStyle(13, 17, weight: 500)

    /// A lecture's title on a popover card.
    static let popoverCardTitle = PastelTextStyle(15, 20)
    /// The meeting offer's title, and the popover's not-connected title.
    static let offerTitle = PastelTextStyle(17, 22)
    /// The offer's sentence under its title.
    static let offerBody = PastelTextStyle(14, 20)
    /// The statement in the popover's speech-model message.
    static let popoverStatement = PastelTextStyle(15, 21)
    /// The title of a popover message with nothing to do but wait.
    static let popoverMessageTitle = PastelTextStyle(15, 20, weight: 600)
    /// The title of the ink inset on the recording card.
    static let popoverInsetTitle = PastelTextStyle(14, 18, weight: 600)
    /// A state chip in a settings row.
    static let settingsChip = PastelTextStyle(12, 16, weight: 600)
    /// The dictation indicator's words and timer.
    static let indicator = PastelTextStyle(15, 20, weight: 500, monospacedDigits: true)
    /// A trailing value or status in a settings row, and a popup's face.
    static let settingsValue = PastelTextStyle(13, 16)
}
