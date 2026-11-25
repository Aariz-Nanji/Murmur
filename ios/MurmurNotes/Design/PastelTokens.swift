import SwiftUI
import MurmurKit

/// The D · Pastel Cards tokens, transcribed from `design-tokens.json` at the repo root.
///
/// **The JSON is normative.** These are its colour values as 24-bit numbers, kept here until the
/// shared `MurmurKit/Design/DesignTokens.swift` from the redesign plan (Phase 0, Task 2) exists;
/// at that point this file becomes a thin `Color(HexColor)` bridge over it and the numbers live in
/// one Swift place, checked against the JSON by `DesignTokensTests`.
///
/// Numbers rather than `Color`s at the bottom layer so that contrast can be computed — the debug
/// gallery (`DesignGallery.swift`) prints the WCAG ratio of every text pair the app draws.
///
/// Together with `MurmurPalette.swift`, this is the only place in the app where a colour literal
/// may appear.
struct TokenColor: Equatable, Hashable, Sendable {
    let rgb: UInt32

    init(_ rgb: UInt32) { self.rgb = rgb & 0xFFFFFF }

    var red: Double { Double((rgb >> 16) & 0xFF) / 255 }
    var green: Double { Double((rgb >> 8) & 0xFF) / 255 }
    var blue: Double { Double(rgb & 0xFF) / 255 }

    /// sRGB explicitly — see `MurmurPalette`'s note on why.
    var color: Color { Color(.sRGB, red: red, green: green, blue: blue, opacity: 1) }

    var hexString: String { String(format: "#%06X", rgb) }

    /// WCAG 2.x relative luminance.
    var relativeLuminance: Double {
        func linear(_ c: Double) -> Double {
            c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }

    /// WCAG 2.x contrast ratio, 1…21.
    func contrast(against other: TokenColor) -> Double {
        let a = relativeLuminance, b = other.relativeLuminance
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }
}

/// The seven card colours. A card's pastel is its folder's tint (`FolderTint.pastel`), never its
/// subject. Lilac means unfiled — "No folder" — and no folder may be given it.
enum Pastel: String, CaseIterable, Sendable {
    case teal, peach, salmon, cyan, lime, pink, lilac

    var fillToken: TokenColor {
        switch self {
        case .teal: return TokenColor(0x8FCDBF)
        case .peach: return TokenColor(0xF6CD8F)
        case .salmon: return TokenColor(0xF2AB93)
        case .cyan: return TokenColor(0x94DCE8)
        case .lime: return TokenColor(0xE7EB9F)
        case .pink: return TokenColor(0xE895B0)
        case .lilac: return TokenColor(0xC893D6)
        }
    }

    /// Dates and durations on a filled card: each pastel's own muted ink, ≥ 4.5:1 on its fill.
    var dateInkToken: TokenColor {
        switch self {
        case .teal: return TokenColor(0x3E514D)
        case .peach: return TokenColor(0x655742)
        case .salmon: return TokenColor(0x5B463E)
        case .cyan: return TokenColor(0x435C60)
        case .lime: return TokenColor(0x66674B)
        case .pink: return TokenColor(0x503A41)
        case .lilac: return TokenColor(0x423645)
        }
    }

    /// The stage under way: the fill mixed half into the charcoal ground.
    var stageCurrentToken: TokenColor {
        switch self {
        case .teal: return TokenColor(0x5A7972)
        case .peach: return TokenColor(0x8E795A)
        case .salmon: return TokenColor(0x8C685C)
        case .cyan: return TokenColor(0x5C8086)
        case .lime: return TokenColor(0x868862)
        case .pink: return TokenColor(0x865D6A)
        case .lilac: return TokenColor(0x765C7E)
        }
    }

    var fill: Color { fillToken.color }
    var dateInk: Color { dateInkToken.color }
    var stageCurrent: Color { stageCurrentToken.color }

    /// Spoken and printed name, for the gallery and VoiceOver hints. Not a folder name.
    var name: String { rawValue.capitalized }
}

extension FolderTint {
    /// The user's mapping (design-tokens.json › color.tint). Unfiled is lilac.
    var pastel: Pastel {
        switch self {
        case .sage: return .teal
        case .tan: return .peach
        case .clay: return .salmon
        case .slate: return .cyan
        case .moss: return .lime
        case .rose: return .pink
        case .none: return .lilac
        }
    }
}

/// Charcoal neutrals. Surfaces are flat tonal layers: sidebar below ground below raised below
/// control. Depth is never a shadow (DESIGN.md › Elevation).
enum PastelNeutral {
    /// The ground of every screen.
    static let charcoal = TokenColor(0x252525)
    /// Below the ground: state-chip fill, ink on cards.
    static let sidebar = TokenColor(0x1C1C1C)
    /// Settings groups, failed / transcript-only cards, sheets.
    static let raised = TokenColor(0x2F2F2F)
    /// Rounded-square controls, secondary buttons, filter chips, banners, the offline bar.
    static let control = TokenColor(0x3B3B3B)
    static let hairline = TokenColor(0x333333)
    /// Unreached stage bars, and a control while pressed.
    static let stagePending = TokenColor(0x4A4A4A)
    /// The Record pill: darker than the ground so it reads as a hole you press.
    static let fab = TokenColor(0x161616)
    static let white = TokenColor(0xFFFFFF)
}

/// Six greys on charcoal. Each says where it may sit (DESIGN.md › Text greys on charcoal).
enum PastelText {
    static let primary = TokenColor(0xFFFFFF)
    static let body = TokenColor(0xF2F2F2)
    static let secondary = TokenColor(0xD6D6D6)
    /// Any surface, `control` included.
    static let tertiary = TokenColor(0xB5B5B5)
    /// Charcoal, sidebar and raised — **not** control (4.44:1).
    static let quiet = TokenColor(0xA3A3A3)
    /// Charcoal and sidebar only — **not** raised (4.30:1) or control (3.60:1).
    static let faint = TokenColor(0x929292)
    /// Titles and chips on a pastel.
    static let onCard = TokenColor(0x1C1C1C)
    /// A summary line on a pastel.
    static let onCardSecondary = TokenColor(0x2A2A2A)
    /// A label on a white button.
    static let onControlInverse = TokenColor(0x1C1C1C)
}

/// The one hue outside the pastels. Only ever means "recording now".
enum PastelRecording {
    static let dot = TokenColor(0xFF6B5E)
    /// Drawn around the dot whenever it sits on a pastel or on white (1.14–2.79:1 without it).
    static let ring = TokenColor(0x1C1C1C)
    static let ringWidth: CGFloat = 1.5
}

/// Radii, sizes and spacing from design-tokens.json that the iPhone uses.
enum PastelMetrics {
    static let cardRadius: CGFloat = 12
    static let chipRadius: CGFloat = 8
    static let smallButtonRadius: CGFloat = 10
    static let controlRadius: CGFloat = 14
    static let controlSize: CGFloat = 52
    static let markButtonSize: CGFloat = 88
    static let fabHeight: CGFloat = 60
    static let filterChipHeight: CGFloat = 36
    static let filterChipRadius: CGFloat = 12
    static let swatch: CGFloat = 10
    static let changedDot: CGFloat = 10
    static let recordingDot: CGFloat = 8
    static let outlineWidth: CGFloat = 2
    static let rimWidth: CGFloat = 2
    /// 6 on, 4 off.
    static let dash: [CGFloat] = [6, 4]
    static let stagePip = CGSize(width: 18, height: 4)
    static let stageSquare: CGFloat = 72
    static let screenMargin: CGFloat = 20
    static let titleMargin: CGFloat = 24
    static let cardGap: CGFloat = 12
    /// Leading 18, trailing 16, top 18, bottom 16.
    static let cardPadding = EdgeInsets(top: 18, leading: 18, bottom: 16, trailing: 16)
    static let primaryButtonHeight: CGFloat = 56
}
