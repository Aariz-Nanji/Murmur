import Foundation

/// The app icon: Icon 4, "Four Stages", in the colourways from the Paper board
/// "08 Four Stages · colour options" (file "Murmur — Redesign", page "Logo concepts").
///
/// One catalogue for both apps and for the icon generator (`Scripts/icon-art`), so the art the
/// build writes, the previews Settings draws and the names the system is asked for cannot drift.
/// Pure numbers here, because MurmurKit may not import CoreGraphics; each platform draws them.
///
/// **Default is Original.** The user has not picked a final colourway, so the shipped icon is the
/// board's baseline ("Concept 04 as chosen"). The board's own recommendation (Rose Ink) is an
/// alternate like the rest, one tap away in Settings.
public enum AppIconVariant: String, CaseIterable, Identifiable, Sendable {
    case original
    case roseInk
    case tealGlow
    case peachCard
    case lilacCard
    case fourFolders
    case stageProgression
    case paperLight

    public static let `default`: AppIconVariant = .original

    public var id: String { rawValue }

    public var isDefault: Bool { self == .default }

    /// The colourway's name on the board.
    public var name: String {
        switch self {
        case .original: return "Original"
        case .roseInk: return "Rose Ink"
        case .tealGlow: return "Teal Glow"
        case .peachCard: return "Peach Card"
        case .lilacCard: return "Lilac Card"
        case .fourFolders: return "Four Folders"
        case .stageProgression: return "Stage Progression"
        case .paperLight: return "Paper Light"
        }
    }

    /// What the picker calls it. The default is "Default", since that is what choosing it does:
    /// it hands the icon back to the one the app ships with.
    public var pickerTitle: String { isDefault ? AppIconText.defaultTitle : name }

    /// The iOS alternate icon set's name, which is also the string `setAlternateIconName(_:)`
    /// takes and `alternateIconName` returns. Nil for the default: the primary icon is not an
    /// alternate, and nil is how UIKit is told "the primary one".
    ///
    /// **These strings are persistent.** iOS remembers the last one chosen across updates, so
    /// renaming one strands everybody who picked it on an icon the app no longer has.
    public var alternateIconName: String? {
        switch self {
        case .original: return nil
        case .roseInk: return "AppIcon-RoseInk"
        case .tealGlow: return "AppIcon-TealGlow"
        case .peachCard: return "AppIcon-PeachCard"
        case .lilacCard: return "AppIcon-LilacCard"
        case .fourFolders: return "AppIcon-FourFolders"
        case .stageProgression: return "AppIcon-StageProgression"
        case .paperLight: return "AppIcon-PaperLight"
        }
    }

    /// The icon set's name in the iOS asset catalogue.
    public var assetName: String { alternateIconName ?? "AppIcon" }

    /// The variant UIKit reports. Nil (the primary icon) is the default; a name this build does not
    /// know, which only an icon removed in a later build could leave behind, also reads as default.
    public init(alternateIconName: String?) {
        guard let alternateIconName else { self = .default; return }
        self = Self.allCases.first { $0.alternateIconName == alternateIconName } ?? .default
    }

    /// The tile, 24-bit sRGB.
    public var tile: UInt32 {
        switch self {
        case .original, .roseInk: return 0xE895B0
        case .tealGlow, .fourFolders, .stageProgression: return 0x252525
        case .peachCard: return 0xF6CD8F
        case .lilacCard: return 0xC893D6
        case .paperLight: return 0xFFFFFF
        }
    }

    /// The four bars, left to right, 24-bit sRGB.
    public var bars: [UInt32] {
        switch self {
        case .original: return Array(repeating: 0x1C1C1C, count: 4)
        case .roseInk: return Array(repeating: 0x503A41, count: 4)
        case .tealGlow: return Array(repeating: 0x8FCDBF, count: 4)
        case .peachCard: return Array(repeating: 0x655742, count: 4)
        case .lilacCard: return Array(repeating: 0x423645, count: 4)
        case .fourFolders: return [0xC893D6, 0x94DCE8, 0xE7EB9F, 0xE895B0]
        // Three stages done and Notes still filling in, in the pink's stage-current tone.
        case .stageProgression: return [0xE895B0, 0xE895B0, 0xE895B0, 0x865D6A]
        case .paperLight: return Array(repeating: 0x865D6A, count: 4)
        }
    }
}

/// The mark's geometry: four rounded bars in a 100 × 100 box, exactly as the board draws them.
public enum AppIconGeometry {

    /// One bar, in the 100-unit box, origin top left.
    public struct Bar: Equatable, Sendable {
        public let x: Double
        public let y: Double
        public let width: Double
        public let height: Double
        public var cornerRadius: Double { width / 2 }
    }

    /// 60 px and up: bars 14 wide, heights 44 / 72 / 56 / 30.
    public static let regular: [Bar] = [
        Bar(x: 13, y: 28, width: 14, height: 44),
        Bar(x: 33, y: 14, width: 14, height: 72),
        Bar(x: 53, y: 22, width: 14, height: 56),
        Bar(x: 73, y: 35, width: 14, height: 30),
    ]

    /// The board's 29 and 16 px cut: bars 17 wide and taller, so they survive a handful of pixels.
    public static let small: [Bar] = [
        Bar(x: 10, y: 26, width: 17, height: 48),
        Bar(x: 31, y: 10, width: 17, height: 80),
        Bar(x: 52, y: 20, width: 17, height: 60),
        Bar(x: 73, y: 34, width: 17, height: 32),
    ]

    /// The mark's box as a fraction of the tile's side: 124 on a 180 tile.
    public static let markScale: Double = 124.0 / 180.0

    /// The board's tile radius, 40 on 180. iOS masks its own corners; this is for previews and the
    /// Mac tile.
    public static let tileCornerScale: Double = 40.0 / 180.0

    /// Below this many pixels across the tile, the small cut is drawn. The board pairs 60 with
    /// the regular bars and 29 / 16 with the small ones; 32 sits with 29.
    public static let smallCutThreshold: Double = 40

    public static func bars(forTilePixels pixels: Double) -> [Bar] {
        pixels < smallCutThreshold ? small : regular
    }
}

/// The picker's words, for both apps (the reason `DriveExportText` gives: the iOS target is not in
/// `Package.swift`, so a string in a SwiftUI view is untested).
public enum AppIconText {
    public static let sectionTitle = "App icon"
    public static let defaultTitle = "Default"

    public static let iOSFootnote = "Default is Original. iOS confirms the change with a short message."
    public static let iOSUnsupported = "This iPhone can't change Murmur's icon."
    public static func iOSFailure(_ reason: String) -> String { "The icon didn't change. \(reason)" }

    /// The Mac can only swap the icon of a running app without touching the signed bundle.
    public static let macFootnote = """
        Default is Original. Your choice shows in the Dock and in Murmur's windows while Murmur \
        is running. Finder, Launchpad and the Dock show Default while it isn't.
        """

    /// VoiceOver: "App icon, Rose Ink, selected".
    public static func accessibilityLabel(_ variant: AppIconVariant, selected: Bool) -> String {
        "\(sectionTitle), \(variant.pickerTitle)" + (selected ? ", selected" : "")
    }
}
