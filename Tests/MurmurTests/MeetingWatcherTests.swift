import XCTest
@testable import MurmurCore

private final class FakeEnvironment: MeetingEnvironment, @unchecked Sendable {
    var micInUse = false
    var running: Set<String> = []
    func isMicrophoneInUse() -> Bool { micInUse }
    func runningBundleIDs() -> Set<String> { running }
}

@MainActor
final class MeetingWatcherTests: XCTestCase {

    func testOffersOnceWhenACallStarts() {
        let env = FakeEnvironment()
        let watcher = MeetingWatcher(environment: env)
        var offers: [String] = []
        watcher.onOffer = { offers.append($0) }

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
        let watcher = MeetingWatcher(environment: env)
        var offers: [String] = []
        watcher.onOffer = { offers.append($0) }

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
        let watcher = MeetingWatcher(environment: env)
        var offers: [String] = []
        watcher.onOffer = { offers.append($0) }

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
        let watcher = MeetingWatcher(environment: env)
        var offers: [String] = []
        watcher.onOffer = { offers.append($0) }

        env.micInUse = true; env.running = ["us.zoom.xos"]
        watcher.poll()
        env.running = []
        watcher.poll()
        env.running = ["us.zoom.xos"]
        watcher.poll()

        XCTAssertEqual(offers.count, 2)
    }

    func testDictationNeverOffers() {
        let env = FakeEnvironment()
        let watcher = MeetingWatcher(environment: env)
        var offers: [String] = []
        watcher.onOffer = { offers.append($0) }

        watcher.dictationIsActive = true
        env.micInUse = true; env.running = ["us.zoom.xos"]
        watcher.poll()

        XCTAssertTrue(offers.isEmpty)
    }
}
