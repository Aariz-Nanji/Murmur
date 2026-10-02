import SwiftUI
import UIKit

/// The two typefaces the app draws in, and what happens when they are not there.
///
/// Figtree for display, Inter for everything else — both SIL OFL, both bundled as static
/// instances under `Resources/Fonts` with their licences beside them. Static instances rather than
/// the variable fonts: `UIFont(name:size:)` selects a face by PostScript name, and a variable
/// font's named instances are not reachable that way without going through `CTFontDescriptor` and
/// a variation-axis dictionary. Five files is the cheaper correctness.
///
/// The PostScript names below are the ones the shipped files actually declare, read out of the
/// files with CoreText rather than guessed from the filenames — the two differ often enough
/// (`Inter-Regular` vs `Inter_18pt-Regular`, and Figtree's 800 is `ExtraBold`, not `Extrabold`)
/// that guessing is how a font silently fails to load.
enum MurmurFontFace: String {

    // MARK: - Figtree — display only

    /// The screen title, and nothing else. 900.
    case displayBlack = "Figtree-Black"
    /// Card titles. 800.
    case displayExtraBold = "Figtree-ExtraBold"

    // MARK: - Inter — body and UI

    case textRegular = "Inter-Regular"
    case textMedium = "Inter-Medium"
    case textSemiBold = "Inter-SemiBold"

    /// What to draw in when the bundled file is missing.
    ///
    /// Never expected to fire — the files are in `UIAppFonts` and `MurmurFonts.audit()` says so at
    /// launch in debug — but a `!` here would mean a missing resource crashed the app on the
    /// library screen rather than rendering it in San Francisco. The weights are matched so the
    /// fallback is a different typeface at the same visual weight, not a different hierarchy.
    private var systemFallback: Font.Weight {
        switch self {
        case .displayBlack: return .black
        case .displayExtraBold: return .heavy
        case .textRegular: return .regular
        case .textMedium: return .medium
        case .textSemiBold: return .semibold
        }
    }

    /// The face at a literal point size, with no Dynamic Type scaling applied.
    ///
    /// Scaling is the caller's job — see `MurmurTextStyle`, which does it against the environment's
    /// `dynamicTypeSize` rather than against the process trait collection, because inside a
    /// SwiftUI body those two are not reliably the same thing.
    ///
    /// `monospacedDigits` asks the font for tabular figures, and it is not a nicety. Measured on
    /// the shipped files with CoreText, Figtree-Black's digits at 76pt advance between 32.68 and
    /// 49.78 points — a "1" is two thirds the width of a "0" — so a timer set in the default
    /// figures reflows every time a digit changes and the whole string shifts sideways once a
    /// second. With `kMonospacedNumbersSelector` every digit advances 48.64. Inter behaves the same
    /// way (31.54–49.88 becoming a uniform 49.24), which is why this is on the face rather than on
    /// one style.
    ///
    /// Asked for through a `UIFontDescriptor` feature rather than SwiftUI's
    /// `Font.monospacedDigit()`, which is defined against the system font and does nothing to a
    /// `Font` built from a custom `UIFont`. A face without the feature is unharmed — the descriptor
    /// resolves to the same font — so there is no fallback to write.
    func uiFont(fixedSize size: CGFloat, monospacedDigits: Bool = false) -> UIFont {
        let base = UIFont(name: rawValue, size: size)
            ?? .systemFont(ofSize: size, weight: UIFont.Weight(systemFallback))
        guard monospacedDigits else { return base }

        let descriptor = base.fontDescriptor.addingAttributes([
            .featureSettings: [[
                UIFontDescriptor.FeatureKey.type: kNumberSpacingType,
                UIFontDescriptor.FeatureKey.selector: kMonospacedNumbersSelector,
            ]],
        ])
        return UIFont(descriptor: descriptor, size: size)
    }
}

private extension UIFont.Weight {
    init(_ weight: Font.Weight) {
        switch weight {
        case .black: self = .black
        case .heavy: self = .heavy
        case .semibold: self = .semibold
        case .medium: self = .medium
        default: self = .regular
        }
    }
}

/// One line of type: a face, a size, how tall its line is and how tight its tracking.
///
/// A value rather than a `Font` because a `Font` cannot carry tracking or line height, and those
/// two are most of what makes this design look like itself — 64pt at default tracking is a
/// different typeface as far as the eye is concerned.
struct MurmurTextStyle: Equatable {

    let face: MurmurFontFace
    /// Point size at the default Dynamic Type setting (Large).
    let size: CGFloat
    /// The distance between baselines at that size. Taken from the design file, which sets it
    /// tighter than the font's own line height for display type and looser for body.
    let lineHeight: CGFloat
    /// Letter spacing in **em**, as the design file states it. Converted to points against the
    /// *scaled* size, so tracking stays proportional when the type grows — a fixed point tracking
    /// would leave a 120pt title spaced as if it were 64.
    let tracking: CGFloat
    /// Which of the system's text styles this scales alongside.
    let metrics: UIFont.TextStyle
    /// Whether the figures are tabular. Only ever true for something whose digits change while the
    /// user is looking at it — see `uiFont(fixedSize:monospacedDigits:)` for the measurements.
    var monospacedDigits: Bool = false
    /// The largest this is allowed to become, however far Dynamic Type is pushed.
    ///
    /// **Not a refusal to scale.** Every style below grows, and the ratio is the system's own; the
    /// cap only stops growth that has stopped helping. The screen title is the case that forces
    /// it: 64pt through `UIFontMetrics` at `accessibility5` is about 160pt, at which "Lectures"
    /// alone is wider than an iPhone and the library below it is off the bottom of the screen —
    /// so the title has grown to the point of hiding the content it titles. Capped at 96 it is
    /// still half again the default and everything under it is still reachable.
    ///
    /// The small styles carry generous caps because nothing breaks when a 13pt caption reaches
    /// 40pt; it wraps, and the card grows with it.
    let maxSize: CGFloat

    /// The size at a given Dynamic Type setting.
    ///
    /// Scaled from `dynamicTypeSize` rather than from `UIFontMetrics`' default trait collection.
    /// The two agree most of the time and disagree exactly where it matters: inside a
    /// `.dynamicTypeSize(...)` modifier, in a preview, and in an accessibility audit, the
    /// environment has been overridden and the process traits have not — so a view checked at
    /// `accessibility5` in a preview would render at Large and look fine.
    func scaledSize(for typeSize: DynamicTypeSize) -> CGFloat {
        let traits = UITraitCollection(preferredContentSizeCategory: typeSize.contentSizeCategory)
        return UIFontMetrics(forTextStyle: metrics)
            .scaledValue(for: size, compatibleWith: traits)
            .clamped(to: size...maxSize)
    }
}

private extension CGFloat {
    /// Clamped upward only. A style never renders *below* its design size — the small end of
    /// Dynamic Type shrinks system text, and a 12pt card footer taken down to 10 is unreadable
    /// for a saving nobody asked for.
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

// MARK: - The styles the library draws in

extension MurmurTextStyle {

    /// "Your Lectures". The one piece of display type on the screen.
    ///
    /// 64/60 is a negative leading — the lines overlap slightly — which is what makes a two-word
    /// title read as one block rather than as two lines that happen to be adjacent.
    static let display = MurmurTextStyle(
        face: .displayBlack, size: 64, lineHeight: 60, tracking: -0.045,
        metrics: .largeTitle, maxSize: 96
    )

    /// "Folders", "Settings" — a screen that is presented over another one.
    ///
    /// 46 rather than the library's 64, from the design file, and the difference is doing a job: a
    /// sheet sits over the library, so a title at the library's size would read as the same screen
    /// rather than as something laid on top of it. Same face and the same tight tracking, so it is
    /// recognisably the same family of screen.
    ///
    /// `maxSize: 72` against the display style's 96 for the same reason the display style is capped
    /// at all — see there. These screens have less below the fold to lose: Settings' first group
    /// would be off the bottom of an iPhone at `accessibility5` if this scaled unbounded, and the
    /// views that use it pair the cap with `minimumScaleFactor`.
    static let screenTitle = MurmurTextStyle(
        face: .displayBlack, size: 46, lineHeight: 46, tracking: -0.035,
        metrics: .largeTitle, maxSize: 72
    )

    /// The empty state's heading, and anything else that has to carry a screen on its own.
    static let title = MurmurTextStyle(
        face: .displayExtraBold, size: 28, lineHeight: 33, tracking: -0.025,
        metrics: .title1, maxSize: 52
    )

    /// The full-width card's title.
    static let cardTitle = MurmurTextStyle(
        face: .displayExtraBold, size: 27, lineHeight: 31, tracking: -0.025,
        metrics: .title2, maxSize: 48
    )

    /// A grid card's title.
    static let gridTitle = MurmurTextStyle(
        face: .displayExtraBold, size: 19, lineHeight: 23, tracking: -0.02,
        metrics: .headline, maxSize: 38
    )

    /// Running text: the empty state's explanation, the failure sentence on a card.
    static let body = MurmurTextStyle(
        face: .textRegular, size: 15, lineHeight: 22, tracking: 0,
        metrics: .body, maxSize: 34
    )

    /// `body` with tabular figures, for a timestamp set at body size — the bookmark list on the
    /// recording screen. A separate style for the same reason as `captionMutedTabular`:
    /// `.monospacedDigit()` is defined against the system font and does nothing to the custom
    /// `UIFont` `murmurText` installs, so asking for it there leaves the column ragged and says
    /// nothing about it.
    static let bodyTabular = MurmurTextStyle(
        face: .textRegular, size: 15, lineHeight: 22, tracking: 0,
        metrics: .body, monospacedDigits: true, maxSize: 34
    )

    /// A folder chip's label. Semibold when the chip is filled; see `chipInactive`.
    static let chip = MurmurTextStyle(
        face: .textSemiBold, size: 15, lineHeight: 18, tracking: 0,
        metrics: .subheadline, maxSize: 30
    )

    static let chipInactive = MurmurTextStyle(
        face: .textMedium, size: 15, lineHeight: 18, tracking: 0,
        metrics: .subheadline, maxSize: 30
    )

    /// The date above a full-width card's title, and its status pill. Tracked *open* rather than
    /// tight: it is set in capitals, and capitals at default tracking read as a single long word.
    static let caption = MurmurTextStyle(
        face: .textSemiBold, size: 13, lineHeight: 16, tracking: 0.02,
        metrics: .caption1, maxSize: 30
    )

    /// The footer under a full-width card's title — "52 min · Physics".
    static let captionMuted = MurmurTextStyle(
        face: .textMedium, size: 13, lineHeight: 16, tracking: 0,
        metrics: .caption1, maxSize: 30
    )

    /// `captionMuted` with tabular figures, for a column of timestamps. A separate style rather
    /// than `.monospacedDigit()` on the text: that modifier is defined against the system font and
    /// does nothing to the custom `UIFont` `murmurText` installs, so it would silently not align.
    static let captionMutedTabular = MurmurTextStyle(
        face: .textMedium, size: 13, lineHeight: 16, tracking: 0,
        metrics: .caption1, monospacedDigits: true, maxSize: 30
    )

    /// The same two lines on a grid card, where there is less room.
    static let micro = MurmurTextStyle(
        face: .textSemiBold, size: 12, lineHeight: 16, tracking: 0.02,
        metrics: .caption2, maxSize: 28
    )

    static let microMuted = MurmurTextStyle(
        face: .textMedium, size: 12, lineHeight: 16, tracking: 0,
        metrics: .caption2, maxSize: 28
    )

    // MARK: - The recording screen

    /// The running timer. The largest thing in the app, and the only tabular one.
    ///
    /// 76/76 rather than the display style's negative leading: this is one line, always, so there
    /// is no second line for a tight leading to pull up against — and the line height is what
    /// reserves the vertical room, so making it shorter than the type would clip the descender on
    /// nothing and crop the digits at large sizes.
    ///
    /// Tracked to -0.03, tighter than the 64pt title's -0.045 looks on letters, because a
    /// monospaced digit already carries its own side bearings: the same tracking that pulls
    /// "Lectures" into a block pulls "00:00:00" into a smear.
    ///
    /// `maxSize: 104` and not the display style's 96. This is the one number on the screen that a
    /// person across a lecture theatre might want to read, so it earns more growth than a title —
    /// but "00:00:00" is eight tabular figures wide, which at 104pt is about 400 points of text
    /// before tracking. That is wider than any iPhone, so the view pairs this cap with
    /// `minimumScaleFactor`; see `RecordingView.timer`.
    static let timer = MurmurTextStyle(
        face: .displayBlack, size: 76, lineHeight: 76, tracking: -0.03,
        metrics: .largeTitle, monospacedDigits: true, maxSize: 104
    )

    /// The line under the timer — when this started, and how much room is left.
    ///
    /// Tabular, for the same reason as the timer and a smaller one: it carries a clock time and a
    /// duration, both of which tick.
    static let timerFooter = MurmurTextStyle(
        face: .textMedium, size: 14, lineHeight: 18, tracking: 0.01,
        metrics: .subheadline, monospacedDigits: true, maxSize: 30
    )

    /// The label under each of the three recording controls.
    static let controlLabel = MurmurTextStyle(
        face: .textSemiBold, size: 12, lineHeight: 15, tracking: 0.03,
        metrics: .caption2, maxSize: 26
    )

    /// A bottom sheet's heading — "Move to folder".
    static let sheetTitle = MurmurTextStyle(
        face: .displayExtraBold, size: 22, lineHeight: 27, tracking: -0.02,
        metrics: .title3, maxSize: 44
    )

    /// A row in a bottom sheet: a folder's name, "Remove from folder".
    static let row = MurmurTextStyle(
        face: .textMedium, size: 16, lineHeight: 20, tracking: 0,
        metrics: .body, maxSize: 34
    )

    /// The same row when it is the one already chosen.
    static let rowSelected = MurmurTextStyle(
        face: .textSemiBold, size: 16, lineHeight: 20, tracking: 0,
        metrics: .body, maxSize: 34
    )
}

// MARK: - Applying one

extension View {
    /// Draw this text in one of the design's styles — face, size, tracking and line height
    /// together.
    ///
    /// A modifier rather than `.font(...)` at the call site, because `.font` carries only one of
    /// those four and the other three would then be three more lines to forget beside it.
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
            // the design's line height has to be turned into one by subtracting what the font
            // already occupies. Read off the resolved `UIFont` rather than estimated as
            // `size * 1.2`, because Figtree and Inter have different default leading and the
            // estimate would be wrong for at least one of them.
            //
            // Scaled with the type: a 60pt line height under 64pt text is a deliberate overlap,
            // and holding it fixed while the text grows would turn it into a collision.
            .lineSpacing(style.lineHeight * (size / style.size) - font.lineHeight)
    }
}

// MARK: - Did the fonts actually load?

enum MurmurFonts {

    /// Every face the app draws in, checked against what the bundle actually registered.
    ///
    /// Bundling a font is four separate things that must agree — the file is in the repo, it is in
    /// the target's Resources build phase, it is named in `UIAppFonts`, and the PostScript name in
    /// the code matches the one inside the file. Three out of four gives no error, no warning and
    /// no crash: `UIFont(name:size:)` returns nil and everything silently renders in San
    /// Francisco, which is close enough to notice only by comparing against the design.
    ///
    /// So the check is explicit and it runs at launch in debug builds. It cannot run as a unit
    /// test: the iOS target is not in `Package.swift`, so neither test runner compiles this file.
    static var missingFaces: [String] {
        let faces: [MurmurFontFace] = [
            .displayBlack, .displayExtraBold, .textRegular, .textMedium, .textSemiBold,
        ]
        return faces.filter { UIFont(name: $0.rawValue, size: 12) == nil }.map(\.rawValue)
    }

    /// Complains loudly, in debug, once, if any face failed to register.
    ///
    /// A `print` and not an `assertionFailure`: the app is perfectly usable in the fallback and
    /// halting the debugger on the library screen would be a worse trade than a line in the log
    /// that says exactly which of the four steps to go and check.
    static func audit() {
        #if DEBUG
        let missing = missingFaces
        guard !missing.isEmpty else { return }
        print("""
        [Murmur] These bundled faces did not register and are rendering as the system font: \
        \(missing.joined(separator: ", ")). Check that the .ttf is in the target's Resources \
        build phase and listed under UIAppFonts in Info.plist, and that the PostScript name in \
        MurmurFontFace matches the one inside the file.
        """)
        #endif
    }
}
