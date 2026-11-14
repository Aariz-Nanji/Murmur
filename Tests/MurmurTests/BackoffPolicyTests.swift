import XCTest
@testable import MurmurKit

final class BackoffPolicyTests: XCTestCase {

    private let policy = BackoffPolicy(base: 2, multiplier: 2, maximum: 300, maximumAttempts: 10, jitter: 0)

    func testFirstAttemptWaitsTheBaseDelay() {
        XCTAssertEqual(policy.delay(forAttempt: 1), 2, accuracy: 0.001)
    }

    func testDelayGrowsExponentially() {
        XCTAssertEqual(policy.delay(forAttempt: 2), 4, accuracy: 0.001)
        XCTAssertEqual(policy.delay(forAttempt: 3), 8, accuracy: 0.001)
        XCTAssertEqual(policy.delay(forAttempt: 4), 16, accuracy: 0.001)
    }

    func testDelayIsCapped() {
        // Without a ceiling the tenth retry would be over four hours away, which in practice
        // means the lecture never syncs.
        XCTAssertEqual(policy.delay(forAttempt: 20), 300, accuracy: 0.001)
    }

    func testAttemptZeroOrLessIsTreatedAsTheFirst() {
        XCTAssertEqual(policy.delay(forAttempt: 0), 2, accuracy: 0.001)
        XCTAssertEqual(policy.delay(forAttempt: -5), 2, accuracy: 0.001)
    }

    func testStopsRetryingAfterTheLimit() {
        XCTAssertTrue(policy.shouldRetry(after: 9))
        XCTAssertFalse(policy.shouldRetry(after: 10))
        XCTAssertFalse(policy.shouldRetry(after: 11))
    }

    func testJitterStaysWithinItsBand() {
        let jittered = BackoffPolicy(base: 10, multiplier: 1, maximum: 300, maximumAttempts: 10, jitter: 0.5)
        // Jitter exists so that a phone which lost Wi-Fi mid-lecture doesn't retry in lockstep
        // with every other queued capture. The band, not the value, is what's testable.
        for _ in 0..<200 {
            let delay = jittered.delay(forAttempt: 1)
            XCTAssertGreaterThanOrEqual(delay, 5)
            XCTAssertLessThanOrEqual(delay, 15)
        }
    }

    func testJitterNeverPushesADelayPastTheCeiling() {
        // The interesting case is an attempt already at the ceiling: jitter applied afterwards
        // would take it over, making `maximum` a suggestion rather than a bound. Sampled rather
        // than reasoned about, because the failure is probabilistic.
        let policy = BackoffPolicy(base: 10, multiplier: 2, maximum: 100, maximumAttempts: 20, jitter: 0.5)
        for attempt in 1...20 {
            for _ in 0..<50 {
                let delay = policy.delay(forAttempt: attempt)
                XCTAssertLessThanOrEqual(delay, 100)
                XCTAssertGreaterThanOrEqual(delay, 0)
            }
        }
    }

    func testStandardPolicyIsSaneForALecture() {
        let standard = BackoffPolicy.standard
        XCTAssertGreaterThan(standard.maximumAttempts, 5)
        XCTAssertLessThanOrEqual(standard.delay(forAttempt: 1), 10)
        XCTAssertLessThanOrEqual(standard.delay(forAttempt: 99), standard.maximum)
    }
}
