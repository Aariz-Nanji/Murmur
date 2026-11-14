import AppKit
import MurmurKit
import SwiftUI

/// The two typefaces the Library window draws in, and what happens when they are not there.
///
/// Figtree for display, Inter for everything else — both SIL OFL, both shipped under
/// `Resources/Fonts` and registered at launch by `ATSApplicationFontsPath` in `Info.plist`. Static
/// instances rather than variable fonts: `NSFont(name:size:)` selects a face by PostScript name,
/// and a variable font's named instances are not reachable that way without a `CTFontDescriptor`
/// and a variation-axis dictionary.
///
/// The raw values are the names the shipped files actually declare, read out of the files rather
/// than guessed from the filenames — the two differ often enough (`Inter-Regular` against
/// `Inter_18pt-Regular`; Figtree's 800 is `ExtraBold`, not `Extrabold`) that guessing is how a
/// font silently fails to load. This mirrors `ios/MurmurNotes/Design/MurmurTypography.swift`,
/// which cannot be shared: MurmurKit may not import SwiftUI, and that file imports UIKit.
enum MurmurFontFace: String {

    /// Figtree 800. The wordmark, the 42pt note title.
    case displayExtraBold = "Figtree-ExtraBold"
    /// Figtree 900. Not drawn on this window; carried so the family is complete in one place.
    case displayBlack = "Figtree-Black"

    case textRegular = "Inter-Regular"
    case textMedium = "Inter-Medium"
    case textSemiBold = "Inter-SemiBold"

    /// The artboards draw Figtree **700** for the list pane heading and the home headline.
    ///
    /// That face is not in this repository — only ExtraBold and Black are. `ExtraBold` is the
    /// nearest shipped weight and is **deliberately heavier than drawn**: text set in this style
    /// looking too heavy is a known placeholder, not a bug in the ramp. Once `Figtree-Bold.ttf`
    /// is dropped into `Resources/Fonts`, add a `displayBold = "Figtree-Bold"` case (and a
    /// `.bold` fallback weight), delete this alias, and nothing else needs to change because call
    /// sites only name `displayBold`.
    static let displayBold = MurmurFontFace.displayExtraBold

    /// The artboards draw Figtree **600** for a lecture title in the list. Same situation: heavier
    /// than drawn on purpose, awaiting `Figtree-SemiBold.ttf`, and fixed the same way (a real
    /// `displaySemiBold` case with a `.semibold` fallback).
    static let displaySemiBold = MurmurFontFace.displayExtraBold

    /// What to draw in when the file is missing, matched by weight.
    ///
    /// Not a `!`. A missing resource must render the window in San Francisco at a comparable
    /// weight — a different typeface at the same hierarchy — rather than crash the one screen the
    /// user opened. This is also what the two aliases above fall into if a font file is missing. `auditOnce()` is what makes that state visible instead of merely survivable.
    private var systemFallback: Font.Weight {
        switch self {
        case .displayBlack: return .black
        case .displayExtraBold: return .heavy
        case .textRegular: return .regular
        case .textMedium: return .medium
        case .textSemiBold: return .semibold
        }
    }

    /// Whether this face actually registered. Asked by `auditOnce()` and by `TabularFiguresTests`;
    /// `nsFont(size:monospacedDigits:)` makes the same check inline, through its own
    /// `NSFont(name:size:)`.
    ///
    /// `NSFont(name:size:)` answers nil for a name nothing registered, which is the only reliable
    /// test available: `Font.custom` does not — it falls back to the *system* font at the *default*
    /// weight and reports nothing, so a missing Figtree would silently flatten the hierarchy
    /// instead of keeping it in another typeface.
    var isAvailable: Bool { NSFont(name: rawValue, size: 12) != nil }

    /// The face as an `NSFont` at a literal point size, with tabular figures if asked.
    ///
    /// Tabular figures are requested as a font-descriptor feature (`kNumberSpacingType` /
    /// `kMonospacedNumbersSelector`) and the font is rebuilt from that descriptor. SwiftUI's
    /// `Font.monospacedDigit()` is not an option: it is defined against the system font and does
    /// nothing to a `Font` built from a custom face, so the columns this ramp exists to align
    /// would silently stay in Inter's proportional figures. A face without the feature is
    /// unharmed, since the descriptor resolves to the same font.
    ///
    /// When the file is missing the result is the system font at `systemFallback`'s weight, and
    /// the digit request is still honoured, through the system's own tabular variant.
    func nsFont(size: CGFloat, monospacedDigits: Bool = false) -> NSFont {
        guard let base = NSFont(name: rawValue, size: size) else {
            let weight = NSFont.Weight(systemFallback)
            return monospacedDigits
                ? .monospacedDigitSystemFont(ofSize: size, weight: weight)
                : .systemFont(ofSize: size, weight: weight)
        }
        guard monospacedDigits else { return base }

        let descriptor = base.fontDescriptor.addingAttributes([
            .featureSettings: [[
                NSFontDescriptor.FeatureKey.typeIdentifier: kNumberSpacingType,
                NSFontDescriptor.FeatureKey.selectorIdentifier: kMonospacedNumbersSelector,
            ]],
        ])
        return NSFont(descriptor: descriptor, size: size) ?? base
    }

    /// The face at a literal point size. No Dynamic Type scaling: this is a desktop window with a
    /// real titlebar, and the artboard's sizes are the sizes.
    ///
    /// Built from `nsFont` rather than `Font.custom`, because `Font.custom` cannot carry the
    /// tabular-figures feature. What is measured is the `NSFont`: `TabularFiguresTests` lays out
    /// digits in it and finds them uniform. That `Font(_: CTFont)` carries the descriptor's
    /// feature through into SwiftUI's rendering is **assumed, not measured** — SwiftUI text cannot
    /// be inspected from a test — and is checked by eye on the window.
    func font(size: CGFloat, monospacedDigits: Bool = false) -> Font {
        Font(nsFont(size: size, monospacedDigits: monospacedDigits) as CTFont)
    }
}

private extension NSFont.Weight {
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

/// One drawn text element: a face, a size, the line height the artboard specifies, and tracking.
///
/// A value rather than a `Font`, because a `Font` cannot carry the other three. Line height and
/// tracking are applied by `murmurText(_:)` below, so a view that sets the font and forgets the
/// leading is not a shape this ramp can take.
struct MurmurTextStyle {
    let face: MurmurFontFace
    let size: CGFloat
    /// As the artboard specifies it, in points.
    let lineHeight: CGFloat
    /// As the artboard specifies it, in **em**. Converted to points on application, because
    /// SwiftUI's `tracking` is absolute and the artboard's is relative.
    let tracking: CGFloat
    /// Tabular figures. On for anything that forms a column or changes in place — timestamps,
    /// durations, due dates, question numbers — because Inter's digits are proportional by
    /// default, so a changing number would shift its neighbours and a column would not line up.
    let monospacedDigits: Bool

    init(
        _ face: MurmurFontFace, size: CGFloat, lineHeight: CGFloat,
        tracking: CGFloat = 0, monospacedDigits: Bool = false
    ) {
        self.face = face
        self.size = size
        self.lineHeight = lineHeight
        self.tracking = tracking
        self.monospacedDigits = monospacedDigits
    }

    var font: Font { face.font(size: size, monospacedDigits: monospacedDigits) }

    /// What to pass to `lineSpacing`, derived rather than guessed.
    ///
    /// SwiftUI has no exact line-height setting for `Text`: `lineSpacing` is leading **added to**
    /// the font's own, so handing it `lineHeight - size` overshoots by the font's natural leading —
    /// at 17/29 that asks for 12 points where only the difference from the font's own line height (roughly 8) was wanted, and every paragraph on the note
    /// pane reads too airy. So the font's real line height is measured with AppKit and
    /// subtracted. The `* 1.2` branch is only reached when the face is missing, where the type is
    /// already wrong in a more visible way.
    var lineSpacing: CGFloat {
        guard let measured = NSFont(name: face.rawValue, size: size) else {
            return max(0, lineHeight - size * 1.2)
        }
        let natural = measured.ascender - measured.descender + measured.leading
        return max(0, lineHeight - natural)
    }
}

extension View {
    /// Apply a drawn text style: face, size, tracking and leading in one modifier.
    func murmurText(_ style: MurmurTextStyle) -> some View {
        self.font(style.font)
            .tracking(style.tracking * style.size)
            .lineSpacing(style.lineSpacing)
    }
}

/// Every text element the Library window draws, named for what it is rather than how big it is.
///
/// Transcribed from the Paper file: the window from "Library window" (`UC-0`), the note body from
/// "Note sections — Desktop" (`11G-0`), the home pane from "Home — detail pane" (`13J-0`). The
/// three artboards agree on the ramp; where a size appears twice it is one entry here.
enum MurmurType {

    // MARK: - The window chrome

    /// `Murmur`, in the sidebar. Figtree 800, 27/34, -0.03em.
    static let wordmark = MurmurTextStyle(.displayExtraBold, size: 27, lineHeight: 34, tracking: -0.03)
    /// A sidebar row's name, unselected. Inter 500, 14/18.
    static let rowLabel = MurmurTextStyle(.textMedium, size: 14, lineHeight: 18)
    /// A sidebar row's name, selected. Inter 600, 14/18.
    static let rowLabelSelected = MurmurTextStyle(.textSemiBold, size: 14, lineHeight: 18)
    /// A folder's capture count, and the list pane's `9 lectures`. Inter 400, 13/16.
    static let rowCount = MurmurTextStyle(.textRegular, size: 13, lineHeight: 16, monospacedDigits: true)
    /// The list pane's heading. Figtree 700 (see `displayBold`), 21/26, -0.02em.
    static let listHeading = MurmurTextStyle(.displayBold, size: 21, lineHeight: 26, tracking: -0.02)
    /// A toolbar control's label. Inter 500, 13/16.
    static let button = MurmurTextStyle(.textMedium, size: 13, lineHeight: 16)

    // MARK: - A lecture card in the list

    /// `TODAY · 09:05`. Inter 600, 12/16, +0.06em, upper case at the call site.
    static let stamp = MurmurTextStyle(.textSemiBold, size: 12, lineHeight: 16, tracking: 0.06, monospacedDigits: true)
    /// `1h 32m`, right-aligned beside the stamp. Inter 500, 12/16.
    static let cardDuration = MurmurTextStyle(.textMedium, size: 12, lineHeight: 16, monospacedDigits: true)
    /// A lecture's title in the list. Figtree 600 (see `displaySemiBold`), 17/23, -0.01em.
    static let lectureTitle = MurmurTextStyle(.displaySemiBold, size: 17, lineHeight: 23, tracking: -0.01)
    /// The one line under it — the note's opening, or its status. Inter 400, 13/19.
    static let cardSubtitle = MurmurTextStyle(.textRegular, size: 13, lineHeight: 19)

    // MARK: - The note header and body

    /// `MATH 2010 · TODAY · 1H 32M`, and every section eyebrow. Inter 600, 12/16, +0.07em.
    static let eyebrow = MurmurTextStyle(.textSemiBold, size: 12, lineHeight: 16, tracking: 0.07)
    /// The note's title. Figtree 800, 42/47, -0.035em.
    static let noteTitle = MurmurTextStyle(.displayExtraBold, size: 42, lineHeight: 47, tracking: -0.035)
    /// The summary, and the transcript. Inter 400, 17/29.
    static let noteBody = MurmurTextStyle(.textRegular, size: 17, lineHeight: 29)
    /// A key result's statement, in the callout. Inter 500, 21/30.
    static let calloutStatement = MurmurTextStyle(.textMedium, size: 21, lineHeight: 30)
    /// An outline heading, a definition's term, a generic record's first line, a diagram's title.
    /// Inter 600, 17/26.
    static let itemTitle = MurmurTextStyle(.textSemiBold, size: 17, lineHeight: 26)
    /// A practice question. Inter 500, 17/26.
    static let questionText = MurmurTextStyle(.textMedium, size: 17, lineHeight: 26)
    /// Body text inside a section — outline points, definitions, action items. Inter 400, 16/27.
    static let itemBody = MurmurTextStyle(.textRegular, size: 16, lineHeight: 27)
    /// A generic record's field value, which sits on a slightly tighter line than `itemBody`
    /// because it shares a lane with a label. Inter 400, 16/26.
    static let fieldValue = MurmurTextStyle(.textRegular, size: 16, lineHeight: 26)
    /// A field label in the marker lane — `AXES`, `CURVES`. Inter 600, 12/26, +0.04em.
    static let fieldLabel = MurmurTextStyle(.textSemiBold, size: 12, lineHeight: 26, tracking: 0.04)
    /// An outline item's timestamp in the marker lane. Inter 500, 13/26, tabular.
    static let marker = MurmurTextStyle(.textMedium, size: 13, lineHeight: 26, monospacedDigits: true)
    /// A practice question's number in the marker lane, drawn in `accent`. Inter 600, 13/26.
    static let markerNumber = MurmurTextStyle(.textSemiBold, size: 13, lineHeight: 26, monospacedDigits: true)
    /// A trailing value in the reserved slot — an action item's due date. Inter 500, 13/27, tabular.
    static let trailingValue = MurmurTextStyle(.textMedium, size: 13, lineHeight: 27, monospacedDigits: true)

    // MARK: - The home pane

    /// `FRIDAY · 17 OCTOBER`. Inter 600, 12/16, +0.09em — looser than `eyebrow`, as drawn.
    static let homeEyebrow = MurmurTextStyle(.textSemiBold, size: 12, lineHeight: 16, tracking: 0.09)
    /// The headline. Figtree 700 (see `displayBold`), 40/48, -0.02em.
    static let homeHeadline = MurmurTextStyle(.displayBold, size: 40, lineHeight: 48, tracking: -0.02)
    /// The line under it. Inter 400, 17/28.
    static let homeSubhead = MurmurTextStyle(.textRegular, size: 17, lineHeight: 28)
    /// A working row's title. Inter 600, 16/24.
    static let homeWorkingTitle = MurmurTextStyle(.textSemiBold, size: 16, lineHeight: 24)
    /// A working row's `MATH 2010 · Transcribing`. Inter 400, 13/20.
    static let homeWorkingDetail = MurmurTextStyle(.textRegular, size: 13, lineHeight: 20)
    /// A recent row's title. Inter 600, 17/26.
    static let homeRecentTitle = MurmurTextStyle(.textSemiBold, size: 17, lineHeight: 26)
    /// A recent row's summary. Inter 400, 15/24.
    static let homeRecentSummary = MurmurTextStyle(.textRegular, size: 15, lineHeight: 24)
    /// A recent row's trailing `Today · 1h 32m`. Inter 500, 13/26, tabular.
    static let homeRecentTrailing = MurmurTextStyle(.textMedium, size: 13, lineHeight: 26, monospacedDigits: true)
    /// The note at the foot of the pane. Inter 400, 14/23.
    static let homeFooter = MurmurTextStyle(.textRegular, size: 14, lineHeight: 23)

    // MARK: - Saying so when a face did not load

    /// Log any face that failed to register, once per launch.
    ///
    /// Meant to be called when the Library window is first shown — the only place these fonts are
    /// drawn, and therefore the only place the answer matters. Without it a missing file is a window that
    /// looks *slightly* wrong, which is the hardest kind of wrong to notice and the hardest to
    /// attribute: `Font.custom` reports nothing at all when it falls back.
    static func auditOnce() {
        guard !hasAudited else { return }
        hasAudited = true
        let missing = [
            MurmurFontFace.displayExtraBold, .displayBlack, .textRegular, .textMedium, .textSemiBold,
        ].filter { !$0.isAvailable }
        if missing.isEmpty {
            murmurLog(.info, Log.ui, "ui", "library fonts registered")
        } else {
            murmurLog(.error, Log.ui, "ui",
                      "library fonts missing: \(missing.map(\.rawValue).joined(separator: ", ")) — "
                      + "check Resources/Fonts and ATSApplicationFontsPath")
        }
    }

    nonisolated(unsafe) private static var hasAudited = false
}
