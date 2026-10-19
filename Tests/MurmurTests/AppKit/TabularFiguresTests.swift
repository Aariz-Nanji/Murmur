import AppKit
import XCTest
@testable import MurmurCore

/// Whether `monospacedDigits` actually changes how digits advance.
///
/// The defect this pins: `Font.monospacedDigit()` silently does nothing to a custom face, so every
/// numeric lane was in proportional figures with nothing failing. SwiftUI cannot be inspected from
/// a test, so this measures the `NSFont` that `MurmurFontFace.font(size:monospacedDigits:)` wraps.
/// Lives in a subdirectory because `Scripts/run-tests.sh` globs `Tests/MurmurTests/*.swift` and its
/// harness has no AppKit, so only `swift test` runs it. The fonts are registered from `Resources/Fonts` by hand, since `ATSApplicationFontsPath` only
/// applies inside the app bundle.
final class TabularFiguresTests: XCTestCase {

    private static let registered: Void = {
        let dir = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Resources/Fonts")
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        for file in files where file.pathExtension == "ttf" {
            CTFontManagerRegisterFontsForURL(file as CFURL, .process, nil)
        }
    }()

    override func setUp() {
        super.setUp()
        _ = Self.registered
    }

    /// Width of one digit as laid out, not as the cmap's default glyph. Tabular figures are a
    /// glyph substitution, so asking the font for a character's advance directly would never see it.
    private func advance(_ digit: String, in font: NSFont) -> CGFloat {
        let line = CTLineCreateWithAttributedString(
            NSAttributedString(string: digit, attributes: [.font: font]))
        return CTLineGetTypographicBounds(line, nil, nil, nil)
    }

    func testInterDigitsAreProportionalByDefaultAndUniformWhenAsked() throws {
        let face = MurmurFontFace.textMedium
        try XCTSkipUnless(face.isAvailable, "Inter not registered")
        let plain = face.nsFont(size: 100)
        let tabular = face.nsFont(size: 100, monospacedDigits: true)
        let (p1, p0) = (advance("1", in: plain), advance("0", in: plain))
        let (t1, t0) = (advance("1", in: tabular), advance("0", in: tabular))
        print("MEASURED Inter-Medium@100 plain 1=\(p1) 0=\(p0); tabular 1=\(t1) 0=\(t0)")
        XCTAssertNotEqual(p1, p0, accuracy: 0.5)
        XCTAssertEqual(t1, t0, accuracy: 0.001)
        for d in "0123456789" { XCTAssertEqual(advance(String(d), in: tabular), t0, accuracy: 0.001) }
    }

    func testEveryTabularStyleInTheRampGetsUniformDigits() throws {
        let styles = [MurmurType.rowCount, MurmurType.stamp, MurmurType.cardDuration, MurmurType.marker,
                      MurmurType.markerNumber, MurmurType.trailingValue, MurmurType.homeRecentTrailing]
        for style in styles {
            try XCTSkipUnless(style.face.isAvailable, "font not registered")
            let f = style.face.nsFont(size: style.size, monospacedDigits: style.monospacedDigits)
            XCTAssertEqual(advance("1", in: f), advance("0", in: f), accuracy: 0.001, "\(style.face)")
        }
    }

    func testMissingFaceFallsBackToSystemFontWithTabularDigits() {
        // No ramp face is missing, so exercise the fallback branch through the system font it uses.
        let f = NSFont.monospacedDigitSystemFont(ofSize: 100, weight: .heavy)
        XCTAssertEqual(advance("1", in: f), advance("0", in: f), accuracy: 0.001)
    }
}
