import Foundation
import XCTest
@testable import MurmurKit

/// The D · Pastel Cards tokens in MurmurKit are a transcription of `design-tokens.json`, which is
/// normative. These read the JSON and compare, so a nudged hex is a failing test rather than a
/// quiet disagreement with the design file.
final class PastelTokensTests: XCTestCase {

    // MARK: - Reading the JSON

    private func tokens() throws -> [String: Any] {
        // Walk up to the directory holding Package.swift: the bundled harness compiles a copy of
        // this file from build/tests/tests/, two levels deeper than here.
        var root = URL(fileURLWithPath: #filePath).standardizedFileURL.deletingLastPathComponent()
        while !FileManager.default.fileExists(atPath: root.appendingPathComponent("Package.swift").path) {
            let parent = root.deletingLastPathComponent()
            guard parent.path != root.path else {
                XCTFail("could not find Package.swift above \(#filePath)")
                return [:]
            }
            root = parent
        }
        let data = try Data(contentsOf: root.appendingPathComponent("design-tokens.json"))
        return try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func colour(_ tokens: [String: Any], _ group: String) throws -> [String: Any] {
        let colours = try XCTUnwrap(tokens["color"] as? [String: Any])
        return try XCTUnwrap(colours[group] as? [String: Any])
    }

    // MARK: - HexColor

    func testHexColorParsesAndPrintsSixDigitHex() {
        XCTAssertEqual(HexColor(hex: "#8FCDBF"), HexColor(0x8FCDBF))
        XCTAssertEqual(HexColor(hex: "8fcdbf"), HexColor(0x8FCDBF))
        XCTAssertEqual(HexColor(0x8FCDBF).hexString, "#8FCDBF")
        XCTAssertNil(HexColor(hex: "#8FCD"))
        XCTAssertNil(HexColor(hex: "#GGGGGG"))
    }

    func testHexColorComponentsAreSRGBFractions() {
        let colour = HexColor(0xFF8000)
        XCTAssertEqual(colour.red, 1, accuracy: 0.0001)
        XCTAssertEqual(colour.green, 128.0 / 255, accuracy: 0.0001)
        XCTAssertEqual(colour.blue, 0, accuracy: 0.0001)
    }

    func testContrastIsTheWCAGRatio() {
        XCTAssertEqual(HexColor(0xFFFFFF).contrast(against: HexColor(0x000000)), 21, accuracy: 0.01)
        // DESIGN.md › Text greys: white on charcoal is 15.33.
        XCTAssertEqual(HexColor(0xFFFFFF).contrast(against: HexColor(0x252525)), 15.33, accuracy: 0.01)
        // Symmetric.
        XCTAssertEqual(
            HexColor(0x252525).contrast(against: HexColor(0xFFFFFF)),
            HexColor(0xFFFFFF).contrast(against: HexColor(0x252525)),
            accuracy: 0.0001
        )
    }

    // MARK: - The canonical tint mapping

    func testEveryStoredTintMapsToItsPastel() {
        XCTAssertEqual(FolderTint.sage.pastelTint, .teal)
        XCTAssertEqual(FolderTint.tan.pastelTint, .peach)
        XCTAssertEqual(FolderTint.clay.pastelTint, .salmon)
        XCTAssertEqual(FolderTint.slate.pastelTint, .cyan)
        XCTAssertEqual(FolderTint.moss.pastelTint, .lime)
        XCTAssertEqual(FolderTint.rose.pastelTint, .pink)
        XCTAssertEqual(FolderTint.none.pastelTint, .lilac)
    }

    func testTheMappingMatchesTheDesignTokens() throws {
        let mapping = try colour(try tokens(), "tint")
        XCTAssertEqual(mapping.count, FolderTint.allCases.count)
        for tint in FolderTint.allCases {
            XCTAssertEqual(mapping[tint.rawValue] as? String, tint.pastelTint.rawValue, "\(tint)")
        }
    }

    func testNoTwoTintsShareAPastel() {
        XCTAssertEqual(Set(FolderTint.allCases.map(\.pastelTint)).count, FolderTint.allCases.count)
    }

    // MARK: - Values

    func testEveryPastelMatchesTheDesignTokens() throws {
        let pastels = try colour(try tokens(), "pastel")
        XCTAssertEqual(pastels.count, PastelTint.allCases.count)
        for pastel in PastelTint.allCases {
            let entry = try XCTUnwrap(pastels[pastel.rawValue] as? [String: String], "\(pastel)")
            XCTAssertEqual(pastel.fill.hexString, entry["fill"], "\(pastel) fill")
            XCTAssertEqual(pastel.dateInk.hexString, entry["dateInk"], "\(pastel) dateInk")
            XCTAssertEqual(pastel.stageCurrent.hexString, entry["stageCurrent"], "\(pastel) stageCurrent")
        }
    }

    func testTheUserStatedFillsAreExact() {
        XCTAssertEqual(FolderTint.sage.pastelTint.fill, HexColor(0x8FCDBF))
        XCTAssertEqual(FolderTint.tan.pastelTint.fill, HexColor(0xF6CD8F))
        XCTAssertEqual(FolderTint.clay.pastelTint.fill, HexColor(0xF2AB93))
        XCTAssertEqual(FolderTint.slate.pastelTint.fill, HexColor(0x94DCE8))
        XCTAssertEqual(FolderTint.moss.pastelTint.fill, HexColor(0xE7EB9F))
        XCTAssertEqual(FolderTint.rose.pastelTint.fill, HexColor(0xE895B0))
        XCTAssertEqual(FolderTint.none.pastelTint.fill, HexColor(0xC893D6))
    }

    func testNeutralsAndTextMatchTheDesignTokens() throws {
        let all = try tokens()
        let neutral = try colour(all, "neutral")
        XCTAssertEqual(PastelToken.charcoal.hexString, neutral["charcoal"] as? String)
        XCTAssertEqual(PastelToken.sidebar.hexString, neutral["sidebar"] as? String)
        XCTAssertEqual(PastelToken.raised.hexString, neutral["raised"] as? String)
        XCTAssertEqual(PastelToken.control.hexString, neutral["control"] as? String)
        XCTAssertEqual(PastelToken.hairline.hexString, neutral["hairline"] as? String)
        XCTAssertEqual(PastelToken.stagePending.hexString, neutral["stagePending"] as? String)
        XCTAssertEqual(PastelToken.white.hexString, neutral["white"] as? String)

        let text = try colour(all, "text")
        XCTAssertEqual(PastelToken.textPrimary.hexString, text["primary"] as? String)
        XCTAssertEqual(PastelToken.textBody.hexString, text["body"] as? String)
        XCTAssertEqual(PastelToken.textSecondary.hexString, text["secondary"] as? String)
        XCTAssertEqual(PastelToken.textTertiary.hexString, text["tertiary"] as? String)
        XCTAssertEqual(PastelToken.textQuiet.hexString, text["quiet"] as? String)
        XCTAssertEqual(PastelToken.textFaint.hexString, text["faint"] as? String)
        XCTAssertEqual(PastelToken.inkOnCard.hexString, text["onCard"] as? String)
        XCTAssertEqual(PastelToken.inkOnCardSecondary.hexString, text["onCardSecondary"] as? String)

        let recording = try colour(all, "recording")
        XCTAssertEqual(PastelToken.recordingDot.hexString, recording["dot"] as? String)
        XCTAssertEqual(PastelToken.recordingRing.hexString, recording["ring"] as? String)
    }

    // MARK: - Contrast floors the Library relies on

    func testInkAndDateInkAreReadableOnEveryPastel() {
        for pastel in PastelTint.allCases {
            XCTAssertGreaterThanOrEqual(
                PastelToken.inkOnCard.contrast(against: pastel.fill), 6.5, "\(pastel) title ink")
            XCTAssertGreaterThanOrEqual(
                PastelToken.inkOnCardSecondary.contrast(against: pastel.fill), 4.5, "\(pastel) summary ink")
            XCTAssertGreaterThanOrEqual(
                pastel.dateInk.contrast(against: pastel.fill), 4.5, "\(pastel) date ink")
        }
    }

    func testEveryPastelReadsAsTextOnCharcoal() {
        for pastel in PastelTint.allCases {
            XCTAssertGreaterThanOrEqual(
                pastel.fill.contrast(against: PastelToken.charcoal), 4.5, "\(pastel) status words")
            XCTAssertGreaterThanOrEqual(
                pastel.fill.contrast(against: PastelToken.raised), 4.5, "\(pastel) rim on raised")
        }
    }

    func testTextGreysHoldOnTheGroundsTheLibraryPutsThemOn() {
        let greys = [
            PastelToken.textPrimary, PastelToken.textBody, PastelToken.textSecondary,
            PastelToken.textTertiary, PastelToken.textQuiet, PastelToken.textFaint,
        ]
        for grey in greys {
            XCTAssertGreaterThanOrEqual(grey.contrast(against: PastelToken.charcoal), 4.5)
            XCTAssertGreaterThanOrEqual(grey.contrast(against: PastelToken.sidebar), 4.5)
        }
        // Raised panels (rimmed cards, answers, records) never carry `faint`: 4.30:1.
        XCTAssertGreaterThanOrEqual(PastelToken.textTertiary.contrast(against: PastelToken.raised), 4.5)
        XCTAssertLessThan(PastelToken.textFaint.contrast(against: PastelToken.raised), 4.5)
        // Controls and banners carry white or tertiary, never quiet (4.44:1).
        XCTAssertGreaterThanOrEqual(PastelToken.textTertiary.contrast(against: PastelToken.control), 4.5)
        XCTAssertGreaterThanOrEqual(PastelToken.textSecondary.contrast(against: PastelToken.control), 4.5)
    }
}
