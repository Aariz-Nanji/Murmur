// A minimal stand-in for XCTest.
//
// Why this exists: XCTest.framework ships with Xcode, not with the Command Line Tools, so on a
// machine with no Xcode there is no way to run a normal test bundle. Rather than water the
// tests down to something bespoke, this provides just enough of XCTest's surface that the test
// files in Tests/MurmurTests compile and run **unmodified** — and go on working as real XCTest
// tests the moment someone opens the package in Xcode.
//
// It is deliberately not a general-purpose test framework: it covers exactly the assertions
// Murmur's tests use, and nothing else.

import Foundation

/// Base class for a group of tests.
///
/// Still an `@objcMembers NSObject` subclass so these files remain ordinary XCTest the moment
/// someone opens the package in Xcode, even though this harness no longer uses the Objective-C
/// runtime to find tests — see `RegisteredTest` below for why it stopped.
@objcMembers
open class XCTestCase: NSObject {
    open func setUp() {}
    open func tearDown() {}

    /// Throwing variants. Real XCTest offers both; a test whose fixture setup can fail — creating
    /// a temporary directory, say — wants the throwing one so the failure is reported rather than
    /// silently leaving a broken fixture behind.
    ///
    /// This harness calls `setUpWithError()` before `setUp()`, and tears down in the reverse
    /// order. No suite here overrides both, so the ordering is unobservable in practice; it is
    /// written down so it stays deliberate rather than accidental.
    open func setUpWithError() throws {}
    open func tearDownWithError() throws {}

    // `required` so the runner can instantiate a suite from its metatype.
    public required override init() { super.init() }
}

/// Thrown by `XCTUnwrap`. Carries the call site so the runner reports the line that actually
/// failed rather than the line inside the runner that caught it.
public struct XCTUnwrapError: Error {
    public let message: String
    public let file: StaticString
    public let line: UInt
}

/// One runnable test, as emitted by the generator in `Scripts/run-tests.sh`.
///
/// Tests used to be discovered through the Objective-C runtime, the way real XCTest does. That
/// worked until the suite grew `async` tests: `perform(selector)` is a synchronous message send,
/// an `async` method is not exposed as a plain selector, and the result was that async tests were
/// never discovered *and never reported missing*. A suite of them passed having run nothing.
/// Generating an explicit registry trades a little machinery for the guarantee that every test in
/// the file is actually called.
public struct RegisteredTest {
    public let suite: String
    public let name: String
    public let run: () async -> Void

    public init(suite: String, name: String, run: @escaping () async -> Void) {
        self.suite = suite
        self.name = name
        self.run = run
    }
}

/// Collects failures for the test currently running.
public enum TestReporter {
    nonisolated(unsafe) static var currentFailures: [String] = []

    static func record(_ message: String, file: StaticString, line: UInt) {
        let name = URL(fileURLWithPath: "\(file)").lastPathComponent
        currentFailures.append("\(name):\(line): \(message)")
    }
}

// MARK: - Assertions

public func XCTAssertTrue(
    _ expression: @autoclosure () throws -> Bool,
    _ message: @autoclosure () -> String = "",
    file: StaticString = #filePath,
    line: UInt = #line
) {
    guard let value = try? expression() else {
        return TestReporter.record("XCTAssertTrue threw. \(message())", file: file, line: line)
    }
    if !value {
        TestReporter.record("XCTAssertTrue failed. \(message())", file: file, line: line)
    }
}

public func XCTAssertFalse(
    _ expression: @autoclosure () throws -> Bool,
    _ message: @autoclosure () -> String = "",
    file: StaticString = #filePath,
    line: UInt = #line
) {
    guard let value = try? expression() else {
        return TestReporter.record("XCTAssertFalse threw. \(message())", file: file, line: line)
    }
    if value {
        TestReporter.record("XCTAssertFalse failed. \(message())", file: file, line: line)
    }
}

public func XCTAssertEqual<T: Equatable>(
    _ expression1: @autoclosure () throws -> T,
    _ expression2: @autoclosure () throws -> T,
    _ message: @autoclosure () -> String = "",
    file: StaticString = #filePath,
    line: UInt = #line
) {
    guard let lhs = try? expression1(), let rhs = try? expression2() else {
        return TestReporter.record("XCTAssertEqual threw. \(message())", file: file, line: line)
    }
    if lhs != rhs {
        TestReporter.record("XCTAssertEqual failed: (\(lhs)) is not equal to (\(rhs)). \(message())",
                            file: file, line: line)
    }
}

/// The inverse, and not redundant: some of what this suite asserts is that two numbers have
/// deliberately *not* been collapsed into one — a request timeout that must not be the system
/// default it used to inherit, for instance. `XCTAssertFalse(a == b)` says the same thing and
/// prints neither value when it fails.
public func XCTAssertNotEqual<T: Equatable>(
    _ expression1: @autoclosure () throws -> T,
    _ expression2: @autoclosure () throws -> T,
    _ message: @autoclosure () -> String = "",
    file: StaticString = #filePath,
    line: UInt = #line
) {
    guard let lhs = try? expression1(), let rhs = try? expression2() else {
        return TestReporter.record("XCTAssertNotEqual threw. \(message())", file: file, line: line)
    }
    if lhs == rhs {
        TestReporter.record("XCTAssertNotEqual failed: (\(lhs)) is equal to (\(rhs)). \(message())",
                            file: file, line: line)
    }
}

public func XCTAssertEqual<T: FloatingPoint>(
    _ expression1: @autoclosure () throws -> T,
    _ expression2: @autoclosure () throws -> T,
    accuracy: T,
    _ message: @autoclosure () -> String = "",
    file: StaticString = #filePath,
    line: UInt = #line
) {
    guard let lhs = try? expression1(), let rhs = try? expression2() else {
        return TestReporter.record("XCTAssertEqual threw. \(message())", file: file, line: line)
    }
    if !(abs(lhs - rhs) <= accuracy) {
        TestReporter.record(
            "XCTAssertEqual failed: (\(lhs)) is not equal to (\(rhs)) ± \(accuracy). \(message())",
            file: file, line: line
        )
    }
}

// Generic over the wrapped type rather than taking `Any?`: an `Any?` parameter silently
// wraps a non-optional argument, so `value != nil` would always be true.
public func XCTAssertNil<T>(
    _ expression: @autoclosure () throws -> T?,
    _ message: @autoclosure () -> String = "",
    file: StaticString = #filePath,
    line: UInt = #line
) {
    guard let outer = try? expression() else { return }
    TestReporter.record("XCTAssertNil failed: expected nil, got \(outer). \(message())",
                        file: file, line: line)
}

public func XCTAssertNotNil<T>(
    _ expression: @autoclosure () throws -> T?,
    _ message: @autoclosure () -> String = "",
    file: StaticString = #filePath,
    line: UInt = #line
) {
    // Bound in two steps: `try?` produces a double optional, and unwrapping it in one
    // `if let` leaves the inner comparison ambiguous when T is itself optional.
    let outer: T?? = try? expression()
    guard let inner = outer, inner != nil else {
        return TestReporter.record("XCTAssertNotNil failed. \(message())", file: file, line: line)
    }
}

public func XCTAssertGreaterThan<T: Comparable>(
    _ expression1: @autoclosure () throws -> T,
    _ expression2: @autoclosure () throws -> T,
    _ message: @autoclosure () -> String = "",
    file: StaticString = #filePath,
    line: UInt = #line
) {
    guard let lhs = try? expression1(), let rhs = try? expression2() else { return }
    if !(lhs > rhs) {
        TestReporter.record("XCTAssertGreaterThan failed: (\(lhs)) is not greater than (\(rhs)). \(message())",
                            file: file, line: line)
    }
}

public func XCTAssertGreaterThanOrEqual<T: Comparable>(
    _ expression1: @autoclosure () throws -> T,
    _ expression2: @autoclosure () throws -> T,
    _ message: @autoclosure () -> String = "",
    file: StaticString = #filePath,
    line: UInt = #line
) {
    guard let lhs = try? expression1(), let rhs = try? expression2() else { return }
    if !(lhs >= rhs) {
        TestReporter.record(
            "XCTAssertGreaterThanOrEqual failed: (\(lhs)) is less than (\(rhs)). \(message())",
            file: file, line: line
        )
    }
}

public func XCTAssertLessThan<T: Comparable>(
    _ expression1: @autoclosure () throws -> T,
    _ expression2: @autoclosure () throws -> T,
    _ message: @autoclosure () -> String = "",
    file: StaticString = #filePath,
    line: UInt = #line
) {
    guard let lhs = try? expression1(), let rhs = try? expression2() else { return }
    if !(lhs < rhs) {
        TestReporter.record("XCTAssertLessThan failed: (\(lhs)) is not less than (\(rhs)). \(message())",
                            file: file, line: line)
    }
}

public func XCTAssertLessThanOrEqual<T: Comparable>(
    _ expression1: @autoclosure () throws -> T,
    _ expression2: @autoclosure () throws -> T,
    _ message: @autoclosure () -> String = "",
    file: StaticString = #filePath,
    line: UInt = #line
) {
    guard let lhs = try? expression1(), let rhs = try? expression2() else { return }
    if !(lhs <= rhs) {
        TestReporter.record(
            "XCTAssertLessThanOrEqual failed: (\(lhs)) is greater than (\(rhs)). \(message())",
            file: file, line: line
        )
    }
}

public func XCTFail(
    _ message: @autoclosure () -> String = "",
    file: StaticString = #filePath,
    line: UInt = #line
) {
    TestReporter.record("XCTFail: \(message())", file: file, line: line)
}

// MARK: - Unwrapping and error assertions

/// Unwrap an optional, failing the test instead of crashing the whole run.
///
/// The difference matters: a force-unwrap of nil takes the process down, so every test scheduled
/// after it never runs and the report shows a crash rather than one failure.
///
/// It both **records a failure and throws**, which is what real XCTest does. Matching that
/// exactly matters more than it might seem: the point of this harness is that a test behaves
/// identically here and in Xcode, so a suite cannot pass under one and fail under the other.
/// An earlier version only threw, and the difference showed up the moment Xcode was installed.
public func XCTUnwrap<T>(
    _ expression: @autoclosure () throws -> T?,
    _ message: @autoclosure () -> String = "",
    file: StaticString = #filePath,
    line: UInt = #line
) throws -> T {
    guard let value = try expression() else {
        let description = "XCTUnwrap failed: expected a non-nil value. \(message())"
        TestReporter.record(description, file: file, line: line)
        throw XCTUnwrapError(message: description, file: file, line: line)
    }
    return value
}

/// Assert that an expression throws, optionally inspecting what it threw.
public func XCTAssertThrowsError<T>(
    _ expression: @autoclosure () throws -> T,
    _ message: @autoclosure () -> String = "",
    file: StaticString = #filePath,
    line: UInt = #line,
    _ handler: (any Error) -> Void = { _ in }
) {
    do {
        _ = try expression()
        TestReporter.record("XCTAssertThrowsError failed: no error was thrown. \(message())",
                            file: file, line: line)
    } catch {
        handler(error)
    }
}

public func XCTAssertNoThrow<T>(
    _ expression: @autoclosure () throws -> T,
    _ message: @autoclosure () -> String = "",
    file: StaticString = #filePath,
    line: UInt = #line
) {
    do {
        _ = try expression()
    } catch {
        TestReporter.record("XCTAssertNoThrow failed: threw \(error). \(message())",
                            file: file, line: line)
    }
}

// MARK: - Running one test

/// Runs a single test with its fixture hooks, turning anything thrown into a recorded failure.
///
/// Called from the generated registry rather than by hand. `body` is `async throws` so one shape
/// covers sync, throwing, async and async-throwing tests; the generator emits the matching
/// `try`/`await` prefix so no call site gets a spurious warning.
public func runTestCase(
    _ instance: XCTestCase,
    _ body: () async throws -> Void
) async {
    do {
        try instance.setUpWithError()
        instance.setUp()
        try await body()
    } catch is XCTUnwrapError {
        // Already recorded at the XCTUnwrap call site, with the right line. Recording again here
        // would report the same failure twice.
    } catch {
        TestReporter.record("test threw an unexpected error: \(error)", file: #filePath, line: #line)
    }

    // Teardown runs even when the body threw: a test that fails halfway must still release its
    // temporary directory, or the next test inherits the mess and fails for the wrong reason.
    instance.tearDown()
    do {
        try instance.tearDownWithError()
    } catch {
        TestReporter.record("tearDownWithError threw: \(error)", file: #filePath, line: #line)
    }
}

/// The `@MainActor`-suite counterpart of `runTestCase(_:_:)`.
///
/// A suite marked `@MainActor` isolates its instances, so building one in the registry's
/// nonisolated closure and only later calling into it — the shape `runTestCase(_:_:)` uses —
/// makes the instance a non-`Sendable` value crossing into this actor mid-flight, which Swift 6's
/// region checker rejects as a data-race risk. Taking the *type* instead and constructing the
/// instance in here, already on the actor, means nothing non-`Sendable` ever crosses a boundary.
@MainActor
public func runTestCase<T: XCTestCase>(
    onMainActor type: T.Type,
    _ body: @MainActor (T) async throws -> Void
) async {
    let instance = type.init()
    do {
        try instance.setUpWithError()
        instance.setUp()
        try await body(instance)
    } catch is XCTUnwrapError {
        // Already recorded at the XCTUnwrap call site, with the right line. Recording again here
        // would report the same failure twice.
    } catch {
        TestReporter.record("test threw an unexpected error: \(error)", file: #filePath, line: #line)
    }

    instance.tearDown()
    do {
        try instance.tearDownWithError()
    } catch {
        TestReporter.record("tearDownWithError threw: \(error)", file: #filePath, line: #line)
    }
}
