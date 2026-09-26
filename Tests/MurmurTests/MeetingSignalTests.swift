import XCTest
@testable import MurmurCore

final class MeetingSignalTests: XCTestCase {

    private let zoom = "us.zoom.xos"

    func testOffersWhenTheMicIsHeldByAMeetingApp() {
        XCTAssertTrue(MeetingSignal.shouldOffer(
            microphoneInUse: true, runningBundleIDs: [zoom],
            ourOwnDictationActive: false, suppressed: []
        ))
    }

    /// The mic alone is not evidence: Voice Memos, GarageBand and this app's own dictation all
    /// hold the input device without a meeting happening.
    func testDoesNotOfferForTheMicAlone() {
        XCTAssertFalse(MeetingSignal.shouldOffer(
            microphoneInUse: true, runningBundleIDs: ["com.apple.VoiceMemos"],
            ourOwnDictationActive: false, suppressed: []
        ))
    }

    /// Teams runs permanently. A running meeting app with an idle microphone is a person who
    /// has not joined anything.
    func testDoesNotOfferForAMeetingAppThatIsMerelyOpen() {
        XCTAssertFalse(MeetingSignal.shouldOffer(
            microphoneInUse: false, runningBundleIDs: ["com.microsoft.teams2"],
            ourOwnDictationActive: false, suppressed: []
        ))
    }

    /// Dictation holds the microphone every time it is used. Prompting then would make the
    /// feature unusable for the thing this app already does well.
    func testOurOwnDictationNeverOffers() {
        XCTAssertFalse(MeetingSignal.shouldOffer(
            microphoneInUse: true, runningBundleIDs: [zoom],
            ourOwnDictationActive: true, suppressed: []
        ))
    }

    func testAnAppTheUserSuppressedNeverOffers() {
        XCTAssertFalse(MeetingSignal.shouldOffer(
            microphoneInUse: true, runningBundleIDs: [zoom],
            ourOwnDictationActive: false, suppressed: [zoom]
        ))
    }

    /// Suppressing one app must not suppress the others.
    func testSuppressionIsPerApp() {
        XCTAssertTrue(MeetingSignal.shouldOffer(
            microphoneInUse: true, runningBundleIDs: [zoom, "com.microsoft.teams2"],
            ourOwnDictationActive: false, suppressed: [zoom]
        ))
    }

    /// The browser list only ever narrows the known list — an entry in one and not the other
    /// would rank an app the watcher never sees.
    func testTheBrowserListIsPartOfTheKnownList() {
        XCTAssertTrue(MeetingSignal.browserApps.isSubset(of: MeetingSignal.knownMeetingApps))
    }

    func testTheKnownListCoversZoomTeamsAndTheBrowsers() {
        for id in ["us.zoom.xos", "com.microsoft.teams2",
                   "com.google.Chrome", "com.apple.Safari"] {
            XCTAssertTrue(MeetingSignal.knownMeetingApps.contains(id), id)
        }
    }
}
