import Foundation
import XCTest
@testable import MurmurKit

/// A disabled button's label still has to be read: it says what the button would do, and the
/// reason it can't sits next to it. These hold the disabled faces to WCAG AA (4.5:1).
final class PastelButtonFaceTests: XCTestCase {

    func testADisabledLabelReachesAAOnItsFill() {
        for kind in PastelButtonFace.Kind.allCases {
            guard let fill = PastelButtonFace.disabledFill(kind) else { continue }
            XCTAssertGreaterThanOrEqual(
                PastelButtonFace.disabledLabel(kind).contrast(against: fill), 4.5, "\(kind)"
            )
        }
    }

    func testADisabledLabelWithNoFillReachesAAOnEveryGroundItSitsOn() {
        for kind in PastelButtonFace.Kind.allCases where PastelButtonFace.disabledFill(kind) == nil {
            for ground in PastelButtonFace.grounds {
                XCTAssertGreaterThanOrEqual(
                    PastelButtonFace.disabledLabel(kind).contrast(against: ground), 4.5,
                    "\(kind) on \(ground.hexString)"
                )
            }
        }
    }

    func testADisabledButtonDoesNotLookEnabled() {
        for kind in PastelButtonFace.Kind.allCases {
            let sameFill = PastelButtonFace.disabledFill(kind) == PastelButtonFace.fill(kind)
            let sameLabel = PastelButtonFace.disabledLabel(kind) == PastelButtonFace.label(kind)
            XCTAssertFalse(sameFill && sameLabel, "\(kind)")
        }
    }

    func testTheEnabledFacesAreTheDocumentedOnes() {
        XCTAssertEqual(PastelButtonFace.fill(.primary), PastelToken.white)
        XCTAssertEqual(PastelButtonFace.label(.primary), PastelToken.inkOnCard)
        XCTAssertEqual(PastelButtonFace.fill(.secondary), PastelToken.control)
        XCTAssertEqual(PastelButtonFace.label(.secondary), PastelToken.textPrimary)
        XCTAssertNil(PastelButtonFace.fill(.tertiary))
        XCTAssertEqual(PastelButtonFace.label(.tertiary), PastelToken.textSecondary)
    }
}
