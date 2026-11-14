import XCTest
@testable import MurmurKit

/// What the library's card colours are allowed to depend on.
///
/// Two properties matter and they pull in opposite directions. **Determinism**: a folder must be
/// the same colour every time the user looks at it, on every launch, for ever — a library whose
/// colours reshuffle is worse than one with no colours, because the user has learned the wrong
/// thing. **Spread**: a realistic set of folders must not land on one or two hues, or the colour
/// carries no information and the cards are just noisy.
///
/// A note on what a weak version of these tests would look like, because one of them is in here
/// deliberately: asserting `derived(from: x) == derived(from: x)` inside a single process does
/// **not** test determinism in the sense that matters. Swift's `Hasher` is seeded once per
/// process, so an implementation built on `String.hashValue` — the obvious thing to reach for —
/// passes that assertion every time while giving a different answer after every app launch.
/// `testTintsAreFixedForEverAndNotSeededPerProcess` is the one that actually catches it.
final class FolderTintTests: XCTestCase {

    // MARK: - Determinism

    /// The weak half, kept because it is still worth knowing and labelled so nobody mistakes it
    /// for the strong one. It catches a derivation that consults a clock, a counter or a random
    /// source; it cannot catch per-process seeding.
    func testTheSameFolderAlwaysGetsTheSameTintWithinOneRun() {
        for name in Self.realisticNames {
            let first = FolderTint.derived(from: name)
            for _ in 0..<50 {
                XCTAssertEqual(FolderTint.derived(from: name), first, "\(name) changed colour mid-run")
            }
        }
    }

    /// The test that does the work.
    ///
    /// These values are pinned to the output of the FNV-1a implementation shipped with this
    /// change. They are not sacred numbers — they are a tripwire. Anything that alters the
    /// mapping trips it: swapping in `String.hashValue` (which would then also differ between
    /// runs of *this* test), reordering `FolderTint.assignable`, changing the multiplier, or
    /// hashing `unicodeScalars` instead of `utf8`.
    ///
    /// If the mapping is ever changed on purpose, this failing is correct and the change is a
    /// visible one: every folder in every user's library becomes a different colour.
    func testTintsAreFixedForEverAndNotSeededPerProcess() {
        let pinned: [String: FolderTint] = [
            "Physics": .clay,
            "Week 3": .moss,
            "a": .moss,
            "Organic Chemistry": .clay,
            "3f1c0b7e-5c2a-4f9d-9a3b-1d2e3f4a5b6c": .rose,
        ]
        for (identity, expected) in pinned {
            XCTAssertEqual(
                FolderTint.derived(from: identity), expected,
                """
                \(identity) now derives \(FolderTint.derived(from: identity)) rather than \
                \(expected). Either the hash changed or FolderTint.assignable was reordered; \
                both re-colour every folder in every library.
                """
            )
        }
    }

    /// The pinning above is only a tripwire if the pinned values could have been wrong. If every
    /// string derived the same tint, five pinned expectations would be four coincidences — so
    /// check that the pinned inputs do not all agree with each other.
    func testThePinnedExpectationsAreNotAllTheSameColour() {
        let pinned = ["Physics", "Week 3", "a", "Organic Chemistry", "3f1c0b7e-5c2a-4f9d-9a3b-1d2e3f4a5b6c"]
        XCTAssertGreaterThan(Set(pinned.map(FolderTint.derived(from:))).count, 1)
    }

    // MARK: - Spread

    /// A realistic library must use most of the palette.
    ///
    /// Written against folder **names** rather than ids, and that is the whole point of testing
    /// it: ids are uuids, which make any hash look uniform. Names are short, share prefixes and
    /// differ by a single trailing character, which is where a weak mixing function collapses.
    func testRealisticFolderNamesSpreadAcrossTheTints() {
        XCTAssertTrue(
            Self.isWellSpread(Self.realisticNames, by: FolderTint.derived(from:)),
            "distribution was \(Self.distribution(Self.realisticNames, by: FolderTint.derived(from:)))"
        )
    }

    /// **The discrimination proof for the test above.** A spread assertion that cannot fail is
    /// worth nothing, so here is a derivation that collapses everything onto one hue — exactly
    /// the outcome the user rejected — put through the identical check, which must reject it.
    func testTheSpreadCheckRejectsADerivationThatCollapses() {
        XCTAssertFalse(
            Self.isWellSpread(Self.realisticNames, by: { _ in .sage }),
            "the spread check passes a constant derivation, so it is not checking anything"
        )
        // And a two-hue version, which is the failure mode that actually happens — a hash whose
        // low bit is all that survives.
        XCTAssertFalse(
            Self.isWellSpread(Self.realisticNames, by: { $0.count.isMultiple(of: 2) ? .sage : .clay }),
            "the spread check passes a two-colour derivation"
        )
    }

    /// The adversarial case, on its own, because it is the one a real user has: six folders whose
    /// names differ only in the last character. A hash that leaks its input's tail straight into
    /// the low bits — or worse, a `name.count % 6` — puts these on two or three colours.
    func testConsecutiveWeekNamesDoNotCollapse() {
        let weeks = (1...6).map { "Week \($0)" }
        let used = Set(weeks.map(FolderTint.derived(from:)))
        XCTAssertGreaterThanOrEqual(
            used.count, 4,
            "Week 1…6 landed on only \(used.count) colours: \(weeks.map(FolderTint.derived(from:)))"
        )
    }

    /// The proof that the test above can fail: `count % 6` is the plausible wrong implementation,
    /// and it gives all six week names the same length and therefore the same colour.
    func testTheWeekCheckWouldRejectALengthBasedDerivation() {
        let weeks = (1...6).map { "Week \($0)" }
        let byLength = Set(weeks.map { FolderTint.assignable[$0.count % 6] })
        XCTAssertEqual(byLength.count, 1, "the adversarial fixture is no longer adversarial")
    }

    /// Uniform-ish over many inputs. Loose bounds on purpose: this is a hash, not a shuffle, and
    /// a test that demanded exact sixths would fail for a perfectly good one.
    func testIdsSpreadAcrossAllSixTints() {
        let ids = (0..<600).map { "folder-\($0)-\(Self.ids[$0 % Self.ids.count])" }
        let counts = Self.distribution(ids, by: FolderTint.derived(from:))
        XCTAssertEqual(counts.count, 6, "some tint is never used: \(counts)")
        for tint in FolderTint.assignable {
            let share = Double(counts[tint] ?? 0) / Double(ids.count)
            XCTAssertGreaterThan(share, 0.10, "\(tint) got \(share) of 600 ids")
            XCTAssertLessThan(share, 0.25, "\(tint) got \(share) of 600 ids")
        }
    }

    // MARK: - Unfiled

    /// Unfiled is an absence, not a seventh colour. Both spellings of "no folder" have to agree.
    func testUnfiledIsNeverATint() {
        XCTAssertEqual(FolderTint.forFolder(id: nil), FolderTint.none)
        // An empty string is what a decoding accident produces, and it is not a folder either.
        // Left to `derived` it would hash happily and paint an unfiled card sage.
        XCTAssertEqual(FolderTint.forFolder(id: ""), FolderTint.none)
    }

    /// `none` must be unreachable from the derivation, or an unfiled-looking card appears in the
    /// middle of a filed library. Checked over enough inputs that a one-in-seven mistake — the
    /// shape you get from `allCases` where `assignable` was meant — cannot survive.
    func testAFolderIsNeverGivenTheUnfiledColour() {
        for i in 0..<2000 {
            XCTAssertNotEqual(FolderTint.derived(from: "folder-\(i)"), FolderTint.none)
        }
        for name in Self.realisticNames {
            XCTAssertNotEqual(FolderTint.forFolder(id: name), FolderTint.none)
        }
    }

    /// The mistake the test above is aimed at, made explicit: `allCases` includes `none` and
    /// `assignable` does not, and indexing the wrong one is a one-character slip.
    func testAssignableIsAllCasesWithoutUnfiled() {
        XCTAssertEqual(FolderTint.assignable.count, 6)
        XCTAssertEqual(FolderTint.allCases.count, 7)
        XCTAssertFalse(FolderTint.assignable.contains(.none))
        XCTAssertEqual(Set(FolderTint.allCases).subtracting(FolderTint.assignable), [.none])
    }

    /// The order is indexed into, so it is part of the contract rather than a listing.
    func testTheAssignableOrderIsPinned() {
        XCTAssertEqual(FolderTint.assignable, [.sage, .tan, .clay, .slate, .moss, .rose])
    }

    // MARK: - Fixtures and the shared check

    /// The spread rule, written once so the real derivation and the deliberately bad ones are
    /// judged by exactly the same standard. Anything else and the discrimination proof proves
    /// nothing about the test it is paired with.
    ///
    /// "Well spread" is: at least five of the six colours appear, and no colour takes more than
    /// a third. Not stricter, because a hash over twenty-five strings is allowed to be lumpy.
    private static func isWellSpread(
        _ inputs: [String], by derive: (String) -> FolderTint
    ) -> Bool {
        let counts = distribution(inputs, by: derive)
        guard counts.count >= 5 else { return false }
        guard let most = counts.values.max() else { return false }
        return Double(most) / Double(inputs.count) <= 1.0 / 3.0
    }

    private static func distribution(
        _ inputs: [String], by derive: (String) -> FolderTint
    ) -> [FolderTint: Int] {
        var counts: [FolderTint: Int] = [:]
        for input in inputs { counts[derive(input), default: 0] += 1 }
        return counts
    }

    /// Names off a real student's phone rather than `["a", "b", "c"]`: short, overlapping,
    /// several sharing a prefix and differing only in a trailing digit.
    private static let realisticNames = [
        "Physics", "Chemistry", "Biology", "Maths", "History", "Economics",
        "Week 1", "Week 2", "Week 3", "Week 4", "Week 5", "Week 6",
        "Lectures", "Seminars", "Tutorials", "Labs", "Revision",
        "Term 1", "Term 2", "Michaelmas",
        "Organic Chemistry", "Linear Algebra", "Thermodynamics", "Statistics",
        "Philosophy of Mind",
    ]

    /// Fixed id fragments rather than `UUID()`, so a failure can be reproduced from the file.
    private static let ids = [
        "3f1c0b7e", "5c2a4f9d", "9a3b1d2e", "3f4a5b6c", "0e7d8c9b",
        "1a2b3c4d", "deadbeef", "cafebabe", "00000001", "ffffffff",
    ]
}
