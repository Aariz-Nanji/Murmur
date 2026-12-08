import AppKit
import CoreText
import XCTest
@testable import MurmurCore

/// Google Sans Flex ships as one variable file and the app picks weight through its `wght`
/// axis. These measure the `NSFont` the type ramp wraps; how SwiftUI draws it is checked by eye.
final class PastelTypeTests: XCTestCase {

    /// Registers the bundled file for this process, the way `ATSApplicationFontsPath` does in the
    /// app. A failure here is a failing test, not a skip.
    private static let registered: Bool = {
        var root = URL(fileURLWithPath: #filePath).standardizedFileURL.deletingLastPathComponent()
        while !FileManager.default.fileExists(atPath: root.appendingPathComponent("Package.swift").path) {
            let parent = root.deletingLastPathComponent()
            guard parent.path != root.path else { return false }
            root = parent
        }
        let directory = root.appendingPathComponent("Resources/Fonts")
        let files = ((try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.lastPathComponent.hasPrefix("GoogleSansFlex") && $0.pathExtension == "ttf" }
        guard !files.isEmpty else { return false }
        for file in files {
            var error: Unmanaged<CFError>?
            if !CTFontManagerRegisterFontsForURL(file as CFURL, .process, &error) {
                let code = error.map { CFErrorGetCode($0.takeRetainedValue()) }
                if code != CTFontManagerError.alreadyRegistered.rawValue { return false }
            }
        }
        return true
    }()

    private func width(_ text: String, _ font: NSFont) -> CGFloat {
        (text as NSString).size(withAttributes: [.font: font]).width
    }

    func testTheFontAndItsLicenceAreBundled() throws {
        XCTAssertTrue(Self.registered, "Google Sans Flex is missing from Resources/Fonts")
        XCTAssertTrue(PastelFont.isAvailable)
        var root = URL(fileURLWithPath: #filePath).standardizedFileURL.deletingLastPathComponent()
        while !FileManager.default.fileExists(atPath: root.appendingPathComponent("Package.swift").path) {
            root = root.deletingLastPathComponent()
        }
        // OFL 1.1 requires the licence to ship beside the font.
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: root.appendingPathComponent("Resources/Fonts/OFL-GoogleSansFlex.txt").path))
    }

    func testTheFaceIsGoogleSansFlexNotAFallback() {
        XCTAssertTrue(Self.registered)
        let font = PastelFont.nsFont(size: 17, weight: 400)
        XCTAssertEqual(font.familyName, PastelFont.familyName)
        XCTAssertEqual(font.pointSize, 17)
    }

    func testWeightIsChosenThroughTheAxis() {
        XCTAssertTrue(Self.registered)
        let regular = PastelFont.nsFont(size: 38, weight: 400)
        let medium = PastelFont.nsFont(size: 38, weight: 500)
        let bold = PastelFont.nsFont(size: 38, weight: 700)
        let sample = "Integration by parts"
        // A heavier instance of the same face sets wider. Equal widths would mean the axis was
        // ignored and every weight drew as Regular.
        XCTAssertGreaterThan(width(sample, medium), width(sample, regular))
        XCTAssertGreaterThan(width(sample, bold), width(sample, medium))
    }

    func testTabularFiguresAreUniform() {
        XCTAssertTrue(Self.registered)
        let font = PastelFont.nsFont(size: 14, weight: 400, monospacedDigits: true)
        let widths = Set("0123456789".map { (width(String($0), font) * 100).rounded() })
        XCTAssertEqual(widths.count, 1, "digits are not on one grid: \(widths)")
    }

    func testAMissingFaceFallsBackToTheSystemFontAtTheSameWeight() {
        let fallback = PastelFont.nsFont(family: "No Such Family 4B1D", size: 17, weight: 700)
        let system = NSFont.systemFont(ofSize: 17, weight: .bold)
        XCTAssertEqual(fallback.fontName, system.fontName)
        XCTAssertEqual(fallback.pointSize, 17)
    }

    func testTheRampMatchesTheDesignTokens() throws {
        var root = URL(fileURLWithPath: #filePath).standardizedFileURL.deletingLastPathComponent()
        while !FileManager.default.fileExists(atPath: root.appendingPathComponent("Package.swift").path) {
            root = root.deletingLastPathComponent()
        }
        let data = try Data(contentsOf: root.appendingPathComponent("design-tokens.json"))
        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let type = try XCTUnwrap(json["type"] as? [String: Any])
        let mac = try XCTUnwrap(type["mac"] as? [String: [String: Any]])

        let ramp: [String: PastelTextStyle] = [
            "wordmark": PastelType.wordmark,
            "libraryTitle": PastelType.libraryTitle,
            "librarySubtitle": PastelType.librarySubtitle,
            "columnTitle": PastelType.columnTitle,
            "cardTitle": PastelType.cardTitle,
            "cardTitleWide": PastelType.cardTitleWide,
            "cardTitleNarrow": PastelType.cardTitleNarrow,
            "cardSummary": PastelType.cardSummary,
            "cardMeta": PastelType.cardMeta,
            "cardMetaNarrow": PastelType.cardMetaNarrow,
            "chip": PastelType.chip,
            "progressTitle": PastelType.progressTitle,
            "statusLine": PastelType.statusLine,
            "sidebarRow": PastelType.sidebarRow,
            "sidebarRowSelected": PastelType.sidebarRowSelected,
            "sidebarCount": PastelType.sidebarCount,
            "sidebarHeading": PastelType.sidebarHeading,
            "buttonSmall": PastelType.buttonSmall,
            "button": PastelType.button,
            "readingTitle": PastelType.readingTitle,
            "readingMeta": PastelType.readingMeta,
            "sectionHeading": PastelType.sectionHeading,
            "body": PastelType.body,
            "outlineTime": PastelType.outlineTime,
            "resultStatement": PastelType.resultStatement,
            "bannerTitle": PastelType.bannerTitle,
            "bannerBody": PastelType.bannerBody,
            "stageLabel": PastelType.stageLabel,
            "buttonLarge": PastelType.buttonLarge,
            "popoverTitle": PastelType.popoverTitle,
            "popoverTimer": PastelType.popoverTimer,
            "popoverBody": PastelType.popoverBody,
            "settingsGroup": PastelType.settingsGroup,
            "settingsRowTitle": PastelType.settingsRowTitle,
            "settingsRowDetail": PastelType.settingsRowDetail,
            "settingsTab": PastelType.settingsTab,
            "settingsTabSelected": PastelType.settingsTabSelected,
        ]
        for (name, style) in ramp {
            let token = try XCTUnwrap(mac[name], name)
            XCTAssertEqual(Double(style.size), token["size"] as? Double, "\(name) size")
            XCTAssertEqual(Double(style.lineHeight), token["line"] as? Double, "\(name) line")
            XCTAssertEqual(Double(style.weight), token["weight"] as? Double, "\(name) weight")
            XCTAssertEqual(Double(style.tracking), (token["tracking"] as? Double) ?? 0, accuracy: 0.0001, "\(name) tracking")
            XCTAssertEqual(style.monospacedDigits, (token["tabular"] as? Bool) ?? false, "\(name) tabular")
        }
    }
}
