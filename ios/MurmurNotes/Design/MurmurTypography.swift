import SwiftUI
import UIKit

/// The one typeface the app draws in, and what happens when it is not there.
///
/// **Google Sans Flex** (D · Pastel Cards), shipped as the single variable file
/// `Resources/Fonts/GoogleSansFlex[ROND,opsz,slnt,wdth,wght].ttf` with its licence,
/// `OFL-GoogleSansFlex.txt`, beside it in the bundle. SIL Open Font License 1.1 with no Reserved Font
/// Name: bundling it in the app is allowed provided the licence travels with it and the font is
/// not sold on its own. "Google Sans" and "Google Sans Flex" are Google trademarks and may only
/// name the font (credits, licence files), never anything of Murmur's.
///
/// Weight comes from the file's named instances (`GoogleSansFlex-Regular`, `-Medium`, `-SemiBold`,
/// `-Bold` — read out of the file with CoreText, not guessed), and the `wght` axis is set
/// explicitly as well, so a system that resolves the name to the default instance still draws the
/// asked-for weight. Optical size is left to Core Text, which picks the display cut for large
/// titles by itself.
///
/// Hierarchy comes from size and the 400 / 700 contrast, never from a second family
/// (DESIGN.md › Typography). The four faces below are the whole ramp.
enum MurmurFontFace: CaseIterable {

    case regular
    case medium
    case semibold
    case bold

    /// The family the file declares. Used for the audit and for the fallback check.
    static let familyName = "Google Sans Flex"

    var postScriptName: String {
        switch self {
        case .regular: return "GoogleSansFlex-Regular"
        case .medium: return "GoogleSansFlex-Medium"
        case .semibold: return "GoogleSansFlex-SemiBold"
        case .bold: return "GoogleSansFlex-Bold"
        }
    }

    /// The `wght` axis value — design-tokens.json writes weights as 400 / 500 / 600 / 700.
    var axisWeight: CGFloat {
        switch self {
        case .regular: return 400
        case .medium: return 500
        case .semibold: return 600
        case .bold: return 700
        }
    }

    /// The system face at the same weight, which is what the design specifies as the fallback.
    ///
    /// Never expected to fire — the file is in `UIAppFonts` and `MurmurFonts.audit()` says so at
    /// launch in debug — but a missing resource must render the library in SF Pro rather than
    /// crash it, and at the same visual weight so the hierarchy survives.
    private var systemWeight: UIFont.Weight {
        switch self {
        case .regular: return .regular
        case .medium: return .medium
        case .semibold: return .semibold
        case .bold: return .bold
        }
    }

    /// 'wght' as the four-character code Core Text keys variation axes by.
    private static let weightAxis = NSNumber(value: 0x7767_6874)

    /// The face at a literal point size, with no Dynamic Type scaling applied.
    ///
    /// Scaling is the caller's job — see `MurmurTextStyle`, which does it against the environment's
    /// `dynamicTypeSize` rather than against the process trait collection.
    ///
    /// `monospacedDigits` asks the face for tabular figures (`tnum`). Every time, duration, count
    /// and timer uses it (DESIGN.md › The Tabular Clock Rule): proportional figures make a ticking
    /// clock shuffle sideways once a second.
    func uiFont(fixedSize size: CGFloat, monospacedDigits: Bool = false) -> UIFont {
        var attributes: [UIFontDescriptor.AttributeName: Any] = [
            .name: postScriptName,
            UIFontDescriptor.AttributeName(rawValue: kCTFontVariationAttribute as String):
                [Self.weightAxis: axisWeight],
        ]
        if monospacedDigits {
            attributes[.featureSettings] = [[
                UIFontDescriptor.FeatureKey.type: kNumberSpacingType,
                UIFontDescriptor.FeatureKey.selector: kMonospacedNumbersSelector,
            ]]
        }

        guard Self.isAvailable else {
            let fallback = UIFont.systemFont(ofSize: size, weight: systemWeight)
            guard monospacedDigits else { return fallback }
            return .monospacedDigitSystemFont(ofSize: size, weight: systemWeight)
        }
        return UIFont(descriptor: UIFontDescriptor(fontAttributes: attributes), size: size)
    }

    /// Whether the bundled file registered. Checked once: it cannot change while the app runs.
    static let isAvailable: Bool = {
        UIFont(name: MurmurFontFace.regular.postScriptName, size: 12)?.familyName == familyName
    }()
}

/// One role in the type ramp: a face, a size, a line height, tracking, and the text style it scales
/// with.
///
/// `metrics` and `maxSize` are what make the app honour Dynamic Type without breaking layouts the
/// design depends on. A custom font does not scale on its own; `UIFontMetrics` scales it against
/// the text style named in `design-tokens.json › type.ios.*.textStyle`, and `maxSize` caps it
/// where uncapped growth would push a title off the phone (the library title caps at 48).
struct MurmurTextStyle: Equatable {

    let face: MurmurFontFace
    /// At the default (Large) text size.
    let size: CGFloat
    /// The design's line height at `size`. Scaled with the text.
    let lineHeight: CGFloat
    /// In ems, as design-tokens.json writes it.
    let tracking: CGFloat
    let metrics: UIFont.TextStyle
    var monospacedDigits: Bool = false
    let maxSize: CGFloat

    func scaledSize(for typeSize: DynamicTypeSize) -> CGFloat {
        let traits = UITraitCollection(preferredContentSizeCategory: typeSize.contentSizeCategory)
        return UIFontMetrics(forTextStyle: metrics)
            .scaledValue(for: size, compatibleWith: traits)
            .clamped(to: size...maxSize)
    }
}

private extension CGFloat {
    func clamped(to range: ClosedRange<CGFloat>) -> CGFloat {
        Swift.min(Swift.max(self, range.lowerBound), range.upperBound)
    }
}

private extension DynamicTypeSize {
    var contentSizeCategory: UIContentSizeCategory {
        switch self {
        case .xSmall: return .extraSmall
        case .small: return .small
        case .medium: return .medium
        case .large: return .large
        case .xLarge: return .extraLarge
        case .xxLarge: return .extraExtraLarge
        case .xxxLarge: return .extraExtraExtraLarge
        case .accessibility1: return .accessibilityMedium
        case .accessibility2: return .accessibilityLarge
        case .accessibility3: return .accessibilityExtraLarge
        case .accessibility4: return .accessibilityExtraExtraLarge
        case .accessibility5: return .accessibilityExtraExtraExtraLarge
        // `DynamicTypeSize` is not frozen, so a future case has to land somewhere. Large is the
        // default setting and the one every design decision here was made against.
        @unknown default: return .large
        }
    }
}

// MARK: - The D · Pastel Cards ramp (design-tokens.json › type.ios)

extension MurmurTextStyle {

    /// "Lectures". 38 / 44, −0.01em, largeTitle, capped at 48.
    static let libraryTitle = MurmurTextStyle(
        face: .regular, size: 38, lineHeight: 44, tracking: -0.01,
        metrics: .largeTitle, maxSize: 48
    )

    /// Onboarding questions and full-screen headings. 34 / 40, largeTitle.
    static let onboardingTitle = MurmurTextStyle(
        face: .regular, size: 34, lineHeight: 40, tracking: -0.01,
        metrics: .largeTitle, maxSize: 52
    )

    /// A lecture's title on its own screen. 30 / 36 bold; wraps, never truncates.
    static let detailTitle = MurmurTextStyle(
        face: .bold, size: 30, lineHeight: 36, tracking: -0.01,
        metrics: .title1, maxSize: 52
    )

    /// Grid card title. 20 / 26, title3.
    static let cardTitleGrid = MurmurTextStyle(
        face: .regular, size: 20, lineHeight: 26, tracking: 0,
        metrics: .title3, maxSize: 36
    )

    /// Wide card and in-progress card title. 24 / 30, title2.
    static let cardTitleWide = MurmurTextStyle(
        face: .regular, size: 24, lineHeight: 30, tracking: 0,
        metrics: .title2, maxSize: 40
    )

    /// "Summary", "In notes", "2 marks". 20 / 26 bold, title3.
    static let sectionHeading = MurmurTextStyle(
        face: .bold, size: 20, lineHeight: 26, tracking: 0,
        metrics: .title3, maxSize: 36
    )

    /// The library's subtitle. 16 / 22, callout, drawn in `faint`.
    static let subtitle = MurmurTextStyle(
        face: .regular, size: 16, lineHeight: 22, tracking: 0,
        metrics: .callout, maxSize: 30
    )

    /// Dates and durations on a card. 15 / 20, subheadline, tabular.
    static let cardMeta = MurmurTextStyle(
        face: .regular, size: 15, lineHeight: 20, tracking: 0,
        metrics: .subheadline, monospacedDigits: true, maxSize: 30
    )

    /// The step's words beside the stage bars. 15 / 20 medium, subheadline.
    static let statusLine = MurmurTextStyle(
        face: .medium, size: 15, lineHeight: 20, tracking: 0,
        metrics: .subheadline, maxSize: 30
    )

    /// "Notes did not generate". 13 / 16 semibold, footnote.
    static let stateChip = MurmurTextStyle(
        face: .semibold, size: 13, lineHeight: 16, tracking: 0,
        metrics: .footnote, maxSize: 26
    )

    /// "Record". 17 / 22 semibold, headline.
    static let fabLabel = MurmurTextStyle(
        face: .semibold, size: 17, lineHeight: 22, tracking: 0,
        metrics: .headline, maxSize: 30
    )

    /// A filter chip's label. 15 / 18, subheadline; 500 when selected.
    static let filterChip = MurmurTextStyle(
        face: .regular, size: 15, lineHeight: 18, tracking: 0,
        metrics: .subheadline, maxSize: 30
    )
    static let filterChipSelected = MurmurTextStyle(
        face: .medium, size: 15, lineHeight: 18, tracking: 0,
        metrics: .subheadline, maxSize: 30
    )

    /// A mark's time on its tag. 15 / 18 medium, tabular.
    static let markTag = MurmurTextStyle(
        face: .medium, size: 15, lineHeight: 18, tracking: 0,
        metrics: .subheadline, monospacedDigits: true, maxSize: 28
    )

    /// A footnote under a group or a screen. 13 / 18, footnote.
    static let footnote = MurmurTextStyle(
        face: .regular, size: 13, lineHeight: 18, tracking: 0,
        metrics: .footnote, maxSize: 26
    )

    /// Primary and secondary buttons. 17 / 22 medium, headline-scaled.
    static let button = MurmurTextStyle(
        face: .medium, size: 17, lineHeight: 22, tracking: 0,
        metrics: .headline, maxSize: 30
    )

    // MARK: The note screen (boards 07, U5, F4)

    /// "Summary", "Results". 20 / 26 semibold, title3.
    static let noteHeading = MurmurTextStyle(
        face: .semibold, size: 20, lineHeight: 26, tracking: 0,
        metrics: .title3, maxSize: 36
    )

    /// A record's name on its pastel card. 17 / 22 semibold.
    static let noteRecordTitle = MurmurTextStyle(
        face: .semibold, size: 17, lineHeight: 22, tracking: 0,
        metrics: .body, maxSize: 34
    )

    /// A record's text on its pastel card. 16 / 23.
    static let noteRecordBody = MurmurTextStyle(
        face: .regular, size: 16, lineHeight: 23, tracking: 0,
        metrics: .callout, maxSize: 32
    )

    /// "You marked this · 27:41". 15 / 20 semibold, tabular.
    static let markHeading = MurmurTextStyle(
        face: .semibold, size: 15, lineHeight: 20, tracking: 0,
        metrics: .subheadline, monospacedDigits: true, maxSize: 30
    )

    /// A marked passage's time in the transcript. 15 / 20 semibold, tabular.
    static let markTimeMarked = markHeading

    /// Notes | Transcript | Marks. 16 / 20; 600 when selected.
    static let segment = MurmurTextStyle(
        face: .regular, size: 16, lineHeight: 20, tracking: 0,
        metrics: .callout, maxSize: 30
    )
    static let segmentSelected = MurmurTextStyle(
        face: .semibold, size: 16, lineHeight: 20, tracking: 0,
        metrics: .callout, maxSize: 30
    )

    /// The timer in the Lock Screen preview (board S2). 34 / 40 medium, tabular, fixed.
    static let lockPreviewTimer = MurmurTextStyle(
        face: .medium, size: 34, lineHeight: 40, tracking: -0.01,
        metrics: .largeTitle, monospacedDigits: true, maxSize: 34
    )

    /// The step panel's headline: "Writing science notes…". 20 / 26.
    static let stepHeadline = MurmurTextStyle(
        face: .regular, size: 20, lineHeight: 26, tracking: 0,
        metrics: .title3, maxSize: 36
    )
}

// MARK: - The roles the existing screens ask for, mapped onto the D ramp

/// Every name below predates the redesign and is still used by screens across the app — some of
/// them screens this change may not edit (Settings, Folders, the note screen). Remapping the values
/// here moves all of them to Google Sans Flex and the D sizes at once, which is the point of a
/// type ramp living in one file.
extension MurmurTextStyle {

    /// Was "Your Lectures" at 64pt Figtree Black. Now the D library title.
    static let display = libraryTitle

    /// Full-screen sheet headings (Settings, Folders). The onboarding title size.
    static let screenTitle = onboardingTitle

    /// Large headings inside a screen (empty states, the note title).
    static let title = detailTitle

    /// The featured card's title.
    static let cardTitle = cardTitleWide

    /// A grid card's title.
    static let gridTitle = cardTitleGrid

    /// Body text. 17 / 27, body.
    static let body = MurmurTextStyle(
        face: .regular, size: 17, lineHeight: 27, tracking: 0,
        metrics: .body, maxSize: 34
    )

    static let bodyTabular = MurmurTextStyle(
        face: .regular, size: 17, lineHeight: 27, tracking: 0,
        metrics: .body, monospacedDigits: true, maxSize: 34
    )

    /// Selected chip / emphasised short label.
    static let chip = filterChipSelected

    static let chipInactive = filterChip

    /// Small emphasised label (pills, group labels). The state-chip size.
    static let caption = stateChip

    /// Secondary line under a title. The card-meta size.
    static let captionMuted = MurmurTextStyle(
        face: .regular, size: 15, lineHeight: 20, tracking: 0,
        metrics: .subheadline, maxSize: 30
    )

    static let captionMutedTabular = cardMeta

    /// Smallest emphasised label.
    static let micro = MurmurTextStyle(
        face: .medium, size: 13, lineHeight: 16, tracking: 0,
        metrics: .footnote, maxSize: 26
    )

    /// Smallest plain text: footnotes.
    static let microMuted = footnote

    // MARK: - The recording screen

    /// The recording clock. 92 / 96, tabular, fixed: it is a clock, not reading text, and the
    /// design caps it at its own size (`maxSize: 92`).
    static let timer = MurmurTextStyle(
        face: .regular, size: 92, lineHeight: 96, tracking: -0.03,
        metrics: .largeTitle, monospacedDigits: true, maxSize: 92
    )

    /// "Started 10:59". 15 / 20 tabular.
    static let timerFooter = MurmurTextStyle(
        face: .regular, size: 15, lineHeight: 20, tracking: 0,
        metrics: .subheadline, monospacedDigits: true, maxSize: 30
    )

    /// "Pause", "Stop" under the 52pt controls. 15 / 20.
    static let controlLabel = MurmurTextStyle(
        face: .regular, size: 15, lineHeight: 20, tracking: 0,
        metrics: .subheadline, maxSize: 28
    )

    /// A sheet's heading ("Record into", "Move to folder"). 20 / 26 bold.
    static let sheetTitle = sectionHeading

    /// A settings or list row's title. 17 / 22, body.
    static let row = MurmurTextStyle(
        face: .regular, size: 17, lineHeight: 22, tracking: 0,
        metrics: .body, maxSize: 34
    )

    static let rowSelected = MurmurTextStyle(
        face: .medium, size: 17, lineHeight: 22, tracking: 0,
        metrics: .body, maxSize: 34
    )
}

// MARK: - Applying one

extension View {
    /// Set this text in a Murmur style, scaled for the current Dynamic Type size.
    func murmurText(_ style: MurmurTextStyle) -> some View {
        modifier(MurmurTextModifier(style: style))
    }
}

private struct MurmurTextModifier: ViewModifier {
    let style: MurmurTextStyle

    @Environment(\.dynamicTypeSize) private var typeSize

    func body(content: Content) -> some View {
        let size = style.scaledSize(for: typeSize)
        let font = style.face.uiFont(
            fixedSize: size, monospacedDigits: style.monospacedDigits
        )

        return content
            .font(Font(font))
            .tracking(style.tracking * size)
            // SwiftUI has no line-height control: `.lineSpacing` sets the *gap between* lines, so
            // the design's line height becomes one by subtracting what the font already occupies,
            // read off the resolved `UIFont` rather than estimated. Scaled with the type.
            .lineSpacing(max(0, style.lineHeight * (size / style.size) - font.lineHeight))
    }
}

// MARK: - Did the font actually load?

/// A launch-time check that the bundled face registered.
///
/// A font that fails to load does not fail loudly: `UIFont(name:)` answers nil, the fallback above
/// draws SF Pro, and the app looks almost right. Checking once at launch turns that into a line in
/// the debug console.
enum MurmurFonts {

    static var missingFaces: [String] {
        MurmurFontFace.allCases
            .filter { UIFont(name: $0.postScriptName, size: 12) == nil }
            .map(\.postScriptName)
    }

    static func audit() {
        #if DEBUG
        let missing = missingFaces
        guard !missing.isEmpty else { return }
        print("""
        [Murmur] These Google Sans Flex instances did not register and are rendering as the \
        system font: \(missing.joined(separator: ", ")). Check that the .ttf is in the target's \
        Resources build phase and listed under UIAppFonts in Info.plist.
        """)
        #endif
    }
}
