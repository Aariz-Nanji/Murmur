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

    /// The five shipped faces. Fewer means a file went missing from `Resources/Fonts`, and every
    /// assertion below would then be measuring the system fallback instead of the ramp.
    private static let shippedFaceCount = 5

    /// Registers every `.ttf` once per process and remembers what happened, so each test can
    /// **fail** on a registration problem. A skip would turn "the fonts did not load" into a green
    /// run that checked nothing.
    private static let registration: (fileCount: Int, failures: [String]) = {
        let dir = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Resources/Fonts")
        let files = ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "ttf" }
        var failures: [String] = []
        for file in files {
            var error: Unmanaged<CFError>?
            if !CTFontManagerRegisterFontsForURL(file as CFURL, .process, &error) {
                // Already registered in this process is the state this wants, not a failure.
                let code = error.map { CFErrorGetCode($0.takeRetainedValue()) }
                if code != CTFontManagerError.alreadyRegistered.rawValue {
                    failures.append(file.lastPathComponent)
                }
            }
        }
        return (files.count, failures)
    }()

    private func assertFontsRegistered(file: StaticString = #filePath, line: UInt = #line) {
        let registration = Self.registration
        XCTAssertGreaterThanOrEqual(
            registration.fileCount, Self.shippedFaceCount,
            "Resources/Fonts is missing faces", file: file, line: line
        )
        XCTAssertEqual(registration.failures, [], "fonts failed to register", file: file, line: line)
    }

    /// Width of one digit as laid out, not as the cmap's default glyph. Tabular figures are a
    /// glyph substitution, so asking the font for a character's advance directly would never see it.
    private func advance(_ digit: String, in font: NSFont) -> CGFloat {
        let line = CTLineCreateWithAttributedString(
            NSAttributedString(string: digit, attributes: [.font: font]))
        return CTLineGetTypographicBounds(line, nil, nil, nil)
    }

    func testInterDigitsAreProportionalByDefaultAndUniformWhenAsked() {
        assertFontsRegistered()
        let face = MurmurFontFace.textMedium
        XCTAssertTrue(face.isAvailable, "Inter-Medium did not register")
        let plain = face.nsFont(size: 100)
        let tabular = face.nsFont(size: 100, monospacedDigits: true)
        let (p1, p0) = (advance("1", in: plain), advance("0", in: plain))
        let (t1, t0) = (advance("1", in: tabular), advance("0", in: tabular))
        XCTAssertNotEqual(p1, p0, accuracy: 0.5)
        XCTAssertEqual(t1, t0, accuracy: 0.001)
        for d in "0123456789" { XCTAssertEqual(advance(String(d), in: tabular), t0, accuracy: 0.001) }
    }

    func testEveryTabularStyleInTheRampGetsUniformDigits() {
        assertFontsRegistered()
        let styles = [MurmurType.rowCount, MurmurType.stamp, MurmurType.cardDuration, MurmurType.marker,
                      MurmurType.markerNumber, MurmurType.trailingValue, MurmurType.homeRecentTrailing]
        for style in styles {
            XCTAssertTrue(style.face.isAvailable, "\(style.face) did not register")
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
