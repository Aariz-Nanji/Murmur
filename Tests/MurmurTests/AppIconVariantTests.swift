import XCTest
@testable import MurmurKit
@testable import MurmurCore

/// The Icon 4 catalogue both apps and the icon generator read, and the Mac's stored choice.
final class AppIconVariantTests: XCTestCase {

    // MARK: - Catalogue

    func testDefaultIsOriginalAndComesFirst() {
        XCTAssertEqual(AppIconVariant.default, .original)
        XCTAssertEqual(AppIconVariant.allCases.first, .original)
        XCTAssertEqual(AppIconVariant.allCases.count, 8)
    }

    func testNamesAreTheBoardsInOrder() {
        XCTAssertEqual(AppIconVariant.allCases.map(\.name), [
            "Original", "Rose Ink", "Teal Glow", "Peach Card",
            "Lilac Card", "Four Folders", "Stage Progression", "Paper Light",
        ])
        XCTAssertEqual(AppIconVariant.original.pickerTitle, "Default")
        XCTAssertEqual(AppIconVariant.roseInk.pickerTitle, "Rose Ink")
    }

    /// These strings are what iOS persists; they must match the icon sets in Assets.xcassets and
    /// ASSETCATALOG_COMPILER_ALTERNATE_APPICON_NAMES exactly.
    func testAlternateIconNamesAreStableAndDefaultIsNil() {
        XCTAssertNil(AppIconVariant.original.alternateIconName)
        XCTAssertEqual(AppIconVariant.original.assetName, "AppIcon")
        XCTAssertEqual(AppIconVariant.allCases.compactMap(\.alternateIconName), [
            "AppIcon-RoseInk", "AppIcon-TealGlow", "AppIcon-PeachCard", "AppIcon-LilacCard",
            "AppIcon-FourFolders", "AppIcon-StageProgression", "AppIcon-PaperLight",
        ])
        let names = AppIconVariant.allCases.map(\.assetName)
        XCTAssertEqual(Set(names).count, names.count)
    }

    func testReadingBackWhatUIKitReports() {
        XCTAssertEqual(AppIconVariant(alternateIconName: nil), .original)
        for variant in AppIconVariant.allCases {
            XCTAssertEqual(AppIconVariant(alternateIconName: variant.alternateIconName), variant)
        }
        // An icon a later build removed reads as Default rather than as nothing selected.
        XCTAssertEqual(AppIconVariant(alternateIconName: "AppIcon-Retired"), .original)
    }

    func testColoursAreTheBoards() {
        XCTAssertEqual(AppIconVariant.original.tile, 0xE895B0)
        XCTAssertEqual(AppIconVariant.original.bars, [0x1C1C1C, 0x1C1C1C, 0x1C1C1C, 0x1C1C1C])
        XCTAssertEqual(AppIconVariant.roseInk.bars.first, 0x503A41)
        XCTAssertEqual(AppIconVariant.tealGlow.tile, 0x252525)
        XCTAssertEqual(AppIconVariant.tealGlow.bars.first, 0x8FCDBF)
        XCTAssertEqual(AppIconVariant.peachCard.tile, 0xF6CD8F)
        XCTAssertEqual(AppIconVariant.peachCard.bars.first, 0x655742)
        XCTAssertEqual(AppIconVariant.lilacCard.tile, 0xC893D6)
        XCTAssertEqual(AppIconVariant.lilacCard.bars.first, 0x423645)
        XCTAssertEqual(AppIconVariant.fourFolders.bars, [0xC893D6, 0x94DCE8, 0xE7EB9F, 0xE895B0])
        XCTAssertEqual(AppIconVariant.stageProgression.bars, [0xE895B0, 0xE895B0, 0xE895B0, 0x865D6A])
        XCTAssertEqual(AppIconVariant.paperLight.tile, 0xFFFFFF)
        XCTAssertEqual(AppIconVariant.paperLight.bars.first, 0x865D6A)
        for variant in AppIconVariant.allCases { XCTAssertEqual(variant.bars.count, 4) }
    }

    func testGeometryIsTheBoards() {
        XCTAssertEqual(AppIconGeometry.regular.map(\.x), [13, 33, 53, 73])
        XCTAssertEqual(AppIconGeometry.regular.map(\.height), [44, 72, 56, 30])
        XCTAssertTrue(AppIconGeometry.regular.allSatisfy { $0.width == 14 && $0.cornerRadius == 7 })
        XCTAssertTrue(AppIconGeometry.small.allSatisfy { $0.width == 17 && $0.cornerRadius == 8.5 })
        // Every bar is centred on the box's horizontal midline.
        for bar in AppIconGeometry.regular + AppIconGeometry.small {
            XCTAssertEqual(bar.y + bar.height / 2, 50)
        }
        XCTAssertEqual(AppIconGeometry.bars(forTilePixels: 25.75), AppIconGeometry.small)
        XCTAssertEqual(AppIconGeometry.bars(forTilePixels: 51.5), AppIconGeometry.regular)
    }

    func testVoiceOverLabel() {
        XCTAssertEqual(AppIconText.accessibilityLabel(.roseInk, selected: true), "App icon, Rose Ink, selected")
        XCTAssertEqual(AppIconText.accessibilityLabel(.original, selected: false), "App icon, Default")
    }

    func testMacCopyStatesTheLimitation() {
        XCTAssertTrue(AppIconText.macFootnote.contains("while Murmur is running"))
        XCTAssertTrue(AppIconText.macFootnote.contains("Finder, Launchpad and the Dock show Default"))
    }

    // MARK: - Mac persistence

    @MainActor
    func testMacChoiceRoundTripsThroughUserDefaults() throws {
        let suite = "AppIconVariantTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        XCTAssertEqual(AppSettings(defaults: defaults).appIcon, .original, "fresh domain reads Default")

        AppSettings(defaults: defaults).appIcon = .stageProgression
        XCTAssertEqual(AppSettings(defaults: defaults).appIcon, .stageProgression, "survives a relaunch")
        XCTAssertEqual(defaults.string(forKey: "appIcon"), "stageProgression")

        AppSettings(defaults: defaults).appIcon = .original
        XCTAssertEqual(AppSettings(defaults: defaults).appIcon, .original)
        XCTAssertNil(defaults.object(forKey: "appIcon"), "Default leaves nothing behind")
    }

    /// An upgrade, or a downgrade from a build with more colourways, must not fail to load.
    @MainActor
    func testUnknownStoredValueReadsAsDefault() throws {
        let suite = "AppIconVariantTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        defaults.set("neonSomething", forKey: "appIcon")
        XCTAssertEqual(AppSettings(defaults: defaults).appIcon, .original)
        defaults.set(42, forKey: "appIcon")
        XCTAssertEqual(AppSettings(defaults: defaults).appIcon, .original)
    }
}
