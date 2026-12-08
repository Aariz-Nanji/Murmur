import Foundation

// Design D · Pastel Cards, as values.
//
// A transcription of `design-tokens.json` at the repository root, which is normative: where this
// file and the JSON disagree, the JSON wins and `PastelTokensTests` fails. Kept in MurmurKit, with
// no SwiftUI, so the mapping from a stored folder tint to its pastel is one tested fact rather
// than one per platform. Each platform turns a `HexColor` into its own `Color`.

/// An sRGB colour as `0xRRGGBB`.
public struct HexColor: Equatable, Hashable, Sendable {

    public let rgb: UInt32

    public init(_ rgb: UInt32) {
        self.rgb = rgb & 0xFFFFFF
    }

    /// `#RRGGBB` or `RRGGBB`. Nil for anything else.
    public init?(hex: String) {
        let digits = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        guard digits.count == 6, let value = UInt32(digits, radix: 16) else { return nil }
        self.init(value)
    }

    public var red: Double { Double((rgb >> 16) & 0xFF) / 255 }
    public var green: Double { Double((rgb >> 8) & 0xFF) / 255 }
    public var blue: Double { Double(rgb & 0xFF) / 255 }

    public var hexString: String { String(format: "#%06X", rgb) }

    /// WCAG 2 relative luminance.
    public var relativeLuminance: Double {
        func linear(_ channel: Double) -> Double {
            channel <= 0.03928 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }

    /// WCAG 2 contrast ratio, 1 to 21. Symmetric.
    public func contrast(against other: HexColor) -> Double {
        let lighter = max(relativeLuminance, other.relativeLuminance)
        let darker = min(relativeLuminance, other.relativeLuminance)
        return (lighter + 0.05) / (darker + 0.05)
    }
}

/// The seven pastels. A card's pastel comes from its folder's stored tint and nothing else.
public enum PastelTint: String, CaseIterable, Sendable {
    case teal, peach, salmon, cyan, lime, pink, lilac

    /// The card fill, the folder swatch, a done stage segment, status words on charcoal.
    public var fill: HexColor {
        switch self {
        case .teal: return HexColor(0x8FCDBF)
        case .peach: return HexColor(0xF6CD8F)
        case .salmon: return HexColor(0xF2AB93)
        case .cyan: return HexColor(0x94DCE8)
        case .lime: return HexColor(0xE7EB9F)
        case .pink: return HexColor(0xE895B0)
        case .lilac: return HexColor(0xC893D6)
        }
    }

    /// The date and duration lines on a filled card: quieter than the title, still above 4.5:1.
    public var dateInk: HexColor {
        switch self {
        case .teal: return HexColor(0x3E514D)
        case .peach: return HexColor(0x655742)
        case .salmon: return HexColor(0x5B463E)
        case .cyan: return HexColor(0x435C60)
        case .lime: return HexColor(0x66674B)
        case .pink: return HexColor(0x503A41)
        case .lilac: return HexColor(0x423645)
        }
    }

    /// The stage segment under way: the pastel mixed halfway into charcoal.
    public var stageCurrent: HexColor {
        switch self {
        case .teal: return HexColor(0x5A7972)
        case .peach: return HexColor(0x8E795A)
        case .salmon: return HexColor(0x8C685C)
        case .cyan: return HexColor(0x5C8086)
        case .lime: return HexColor(0x868862)
        case .pink: return HexColor(0x865D6A)
        case .lilac: return HexColor(0x765C7E)
        }
    }
}

extension FolderTint {

    /// The canonical mapping, identical on every surface. Unfiled is lilac, so no folder shares
    /// the colour that means "no folder".
    public var pastelTint: PastelTint {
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

/// The neutrals, text greys and the one red. DESIGN.md says where each may sit.
public enum PastelToken {

    // Neutral
    public static let charcoal = HexColor(0x252525)
    public static let sidebar = HexColor(0x1C1C1C)
    public static let raised = HexColor(0x2F2F2F)
    public static let control = HexColor(0x3B3B3B)
    public static let hairline = HexColor(0x333333)
    public static let stagePending = HexColor(0x4A4A4A)
    public static let white = HexColor(0xFFFFFF)

    // Text on charcoal
    public static let textPrimary = HexColor(0xFFFFFF)
    public static let textBody = HexColor(0xF2F2F2)
    public static let textSecondary = HexColor(0xD6D6D6)
    public static let textTertiary = HexColor(0xB5B5B5)
    public static let textQuiet = HexColor(0xA3A3A3)
    /// Only on `charcoal` or `sidebar`: 4.30:1 on `raised`.
    public static let textFaint = HexColor(0x929292)

    // Ink on a pastel
    public static let inkOnCard = HexColor(0x1C1C1C)
    public static let inkOnCardSecondary = HexColor(0x2A2A2A)

    // Recording, and nothing else
    public static let recordingDot = HexColor(0xFF6B5E)
    public static let recordingRing = HexColor(0x1C1C1C)
}
