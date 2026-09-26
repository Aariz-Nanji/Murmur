import XCTest
@testable import MurmurCore

private final class FakeEnvironment: MeetingEnvironment, @unchecked Sendable {
    var micInUse = false
    var running: Set<String> = []
    var holdingMic: Set<String> = []
    func isMicrophoneInUse() -> Bool { micInUse }
    func runningBundleIDs() -> Set<String> { running }
    func bundleIDsUsingMicrophone() -> Set<String> { holdingMic }
}

/// In memory, so a test that suppresses an app does not leave a "Never" behind for the next run
/// of the suite to read back — which is exactly what `UserDefaults.standard` would do.
private final class FakeSuppressionStore: MeetingSuppressionStore, @unchecked Sendable {
    var stored: Set<String> = []
    func load() -> Set<String> { stored }
    func save(_ bundleIDs: Set<String>) { stored = bundleIDs }
}

@MainActor
final class MeetingWatcherTests: XCTestCase {

    func testOffersOnceWhenACallStarts() {
        let env = FakeEnvironment()
        let watcher = MeetingWatcher(environment: env, suppressionStore: FakeSuppressionStore())
        var offers: [String] = []
        watcher.onOffer = { offers.append($0); return true }

        env.micInUse = true
        env.running = ["us.zoom.xos"]
        watcher.poll()
        watcher.poll()
        watcher.poll()

        XCTAssertEqual(offers, ["us.zoom.xos"], "a single call must not prompt three times")
    }

    /// Leaving and rejoining is a new meeting. Without this the second class of the day is
    /// never offered.
    func testOffersAgainAfterTheCallEnds() {
        let env = FakeEnvironment()
        let watcher = MeetingWatcher(environment: env, suppressionStore: FakeSuppressionStore())
        var offers: [String] = []
        watcher.onOffer = { offers.append($0); return true }

        env.micInUse = true; env.running = ["us.zoom.xos"]
        watcher.poll()
        env.micInUse = false
        watcher.poll()
        env.micInUse = true
        watcher.poll()

        XCTAssertEqual(offers.count, 2)
    }

    func testSuppressingAnAppStopsItOffering() {
        let env = FakeEnvironment()
        let watcher = MeetingWatcher(environment: env, suppressionStore: FakeSuppressionStore())
        var offers: [String] = []
        watcher.onOffer = { offers.append($0); return true }

        watcher.suppress("us.zoom.xos")
        env.micInUse = true; env.running = ["us.zoom.xos"]
        watcher.poll()

        XCTAssertTrue(offers.isEmpty)
    }

    /// The mic can stay held after the meeting app that triggered the offer goes away — Zoom
    /// quits mid-call while a browser tab keeps the input device. Resetting `offering` only when
    /// the mic itself drops would leave it stuck true, and the next real meeting would never be
    /// offered.
    func testOffersAgainIfTheAppDisappearsWhileTheMicStaysHeld() {
        let env = FakeEnvironment()
        let watcher = MeetingWatcher(environment: env, suppressionStore: FakeSuppressionStore())
        var offers: [String] = []
        watcher.onOffer = { offers.append($0); return true }

        env.micInUse = true; env.running = ["us.zoom.xos"]
        watcher.poll()
        env.running = []
        watcher.poll()
        env.running = ["us.zoom.xos"]
        watcher.poll()

        XCTAssertEqual(offers.count, 2)
    }

    // MARK: - Which app the offer names

    /// Safari is always running and sorts before everything else, so picking the first name
    /// alphabetically named the wrong app on almost every real Mac — and "Never for Safari" then
    /// turned off an app that was not in the call.
    func testNamesTheAppHoldingTheMicrophoneRatherThanTheFirstAlphabetically() {
        let env = FakeEnvironment()
        let watcher = MeetingWatcher(environment: env, suppressionStore: FakeSuppressionStore())
        var offers: [String] = []
        watcher.onOffer = { offers.append($0); return true }

        env.micInUse = true
        env.running = ["us.zoom.xos", "com.apple.Safari"]
        env.holdingMic = ["us.zoom.xos"]
        watcher.poll()

        XCTAssertEqual(offers, ["us.zoom.xos"])
    }

    /// Nothing can say who holds the microphone — an older device, a helper process with no
    /// bundle ID. A dedicated meeting app is still better evidence than a browser.
    func testPrefersADedicatedMeetingAppWhenNobodyCanSayWhoHoldsTheMicrophone() {
        XCTAssertEqual(
            MeetingWatcher.trigger(
                running: ["com.apple.Safari", "us.zoom.xos", "com.google.Chrome"],
                usingMicrophone: [],
                suppressed: []
            ),
            "us.zoom.xos"
        )
    }

    /// The Google Meet case the browsers are in the list for: the call really is in Safari, and
    /// Teams is merely open, as it always is.
    func testNamesTheBrowserWhenTheBrowserIsTheOneInTheCall() {
        XCTAssertEqual(
            MeetingWatcher.trigger(
                running: ["com.apple.Safari", "com.microsoft.teams2"],
                usingMicrophone: ["com.apple.Safari"],
                suppressed: []
            ),
            "com.apple.Safari"
        )
    }

    func testTheNamedAppIsNeverOneTheUserSuppressed() {
        XCTAssertEqual(
            MeetingWatcher.trigger(
                running: ["us.zoom.xos", "com.apple.Safari"],
                usingMicrophone: ["us.zoom.xos"],
                suppressed: ["us.zoom.xos"]
            ),
            "com.apple.Safari"
        )
    }

    // MARK: - "Never" means never

    /// The only defence against a browser raising the prompt for every voice note is the Never
    /// button, and it is worth nothing if it forgets at every launch.
    func testNeverIsRememberedAcrossLaunches() {
        let store = FakeSuppressionStore()
        let env = FakeEnvironment()
        env.micInUse = true
        env.running = ["us.zoom.xos"]

        MeetingWatcher(environment: env, suppressionStore: store).suppress("us.zoom.xos")

        // A second watcher is what the next launch of the app looks like.
        let relaunched = MeetingWatcher(environment: env, suppressionStore: store)
        var offers: [String] = []
        relaunched.onOffer = { offers.append($0); return true }
        relaunched.poll()

        XCTAssertTrue(offers.isEmpty, "\"Never\" did not survive a relaunch")
    }

    func testTheStoreTheAppActuallyUsesRoundTrips() throws {
        let suite = "com.murmur.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = UserDefaultsSuppressionStore(defaults: defaults)
        XCTAssertTrue(store.load().isEmpty)
        store.save(["us.zoom.xos", "com.apple.Safari"])

        XCTAssertEqual(
            UserDefaultsSuppressionStore(defaults: defaults).load(),
            ["us.zoom.xos", "com.apple.Safari"]
        )
    }

    // MARK: - A failed start

    /// The offer is made on the edge of a call starting. If a start fails — no screen recording
    /// permission — the latch would otherwise hold for the rest of the class and the user's only
    /// way back to the offer would be to leave the call and rejoin it.
    func testAFailedStartCanBeOfferedAgainWithoutLeavingTheCall() {
        let env = FakeEnvironment()
        let watcher = MeetingWatcher(environment: env, suppressionStore: FakeSuppressionStore())
        var offers: [String] = []
        watcher.onOffer = { offers.append($0); return true }

        env.micInUse = true
        env.running = ["us.zoom.xos"]
        watcher.poll()
        watcher.allowAnotherOffer()
        watcher.poll()

        XCTAssertEqual(offers.count, 2)
    }

    /// **An offer that never reached the screen must not count as one.**
    ///
    /// The prompt refuses to paint over a message the user has not read — the explanation of why
    /// the last start failed, for instance. The latch used to be set before the handler ran, so
    /// that refusal spent the one offer a call gets: the user reads the explanation, fixes the
    /// permission, and is never offered again for the rest of the lecture, with no manual Start
    /// anywhere in the app by design.
    func testAnOfferTheScreenRefusedIsNotSpent() {
        let env = FakeEnvironment()
        let watcher = MeetingWatcher(environment: env, suppressionStore: FakeSuppressionStore())
        var attempts = 0
        var accepted = false
        watcher.onOffer = { _ in
            attempts += 1
            // Refused on the first tick, taken on the second — a message being dismissed in
            // between.
            defer { accepted = true }
            return accepted
        }

        env.micInUse = true
        env.running = ["us.zoom.xos"]
        watcher.poll()
        watcher.poll()

        XCTAssertEqual(attempts, 2, "the call is offered again until an offer actually lands")
    }

    func testDictationNeverOffers() {
        let env = FakeEnvironment()
        let watcher = MeetingWatcher(environment: env, suppressionStore: FakeSuppressionStore())
        var offers: [String] = []
        watcher.onOffer = { offers.append($0); return true }

        watcher.dictationIsActive = true
        env.micInUse = true; env.running = ["us.zoom.xos"]
        watcher.poll()

        XCTAssertTrue(offers.isEmpty)
    }
}
