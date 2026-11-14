import XCTest
@testable import MurmurKit

/// Tests for the test harness itself.
///
/// `Tests/Harness` is a hand-written stand-in for XCTest, used because XCTest.framework ships
/// with Xcode rather than with the Command Line Tools. That makes it a dependency like any
/// other — and an unusually dangerous one, because a harness that quietly fails to *run* a test
/// looks exactly like a passing test.
///
/// This file exercises the parts of XCTest's surface the rest of the suite relies on. If any of
/// it stops working, the failure shows up here rather than as silently vanished coverage.
private struct SampleError: Error, Equatable {
    let code: Int
}

final class HarnessTests: XCTestCase {

    private var setUpRan = false
    private var throwingSetUpRan = false

    override func setUp() {
        setUpRan = true
    }

    override func setUpWithError() throws {
        throwingSetUpRan = true
    }

    // MARK: - Lifecycle

    func testBothSetUpHooksRun() {
        XCTAssertTrue(setUpRan, "setUp() did not run")
        XCTAssertTrue(throwingSetUpRan, "setUpWithError() did not run")
    }

    // MARK: - Async

    func testAsyncTestMethodActuallyRuns() async {
        // The original harness invoked tests through `perform(selector)`, an Objective-C message
        // send that cannot await. Async tests were not merely failing — they were never
        // discovered, so a suite full of them reported success having run nothing.
        try? await Task.sleep(for: .milliseconds(1))
        XCTAssertTrue(true)
    }

    func testAsyncThrowingTestMethodRuns() async throws {
        let value = try await produce()
        XCTAssertEqual(value, 42)
    }

    private func produce() async throws -> Int { 42 }

    // MARK: - Throwing tests

    func testThrowingTestMethodRuns() throws {
        let value = try alwaysSucceeds()
        XCTAssertEqual(value, "ok")
    }

    private func alwaysSucceeds() throws -> String { "ok" }

    // MARK: - XCTUnwrap

    func testUnwrapReturnsTheWrappedValue() throws {
        let optional: Int? = 7
        let unwrapped = try XCTUnwrap(optional)
        XCTAssertEqual(unwrapped, 7)
    }

    // There is deliberately no test for `XCTUnwrap(nil)` here.
    //
    // Real XCTest records a failure *and* throws, and this harness now matches that. So any test
    // that unwraps nil fails by definition — it cannot be written as a passing assertion, in
    // either runner. The behaviour is verified instead by deliberately breaking
    // `testUnwrapReturnsTheWrappedValue` and confirming the run reports it at the XCTUnwrap line;
    // see the commit that introduced this file.
    //
    // What matters for the suite is that it throws rather than force-unwrapping: a crash would
    // take the whole process down and lose every result scheduled after it.

    // MARK: - Error assertions

    func testAssertThrowsErrorCatchesTheThrownError() {
        XCTAssertThrowsError(try { throw SampleError(code: 3) }()) { error in
            XCTAssertEqual(error as? SampleError, SampleError(code: 3))
        }
    }

    func testAssertNoThrowAcceptsASucceedingExpression() {
        XCTAssertNoThrow(try alwaysSucceeds())
    }
}
