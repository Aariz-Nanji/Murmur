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
/// `@objcMembers` (inherited by subclasses) is what lets the runner find `test…` methods
/// through the Objective-C runtime, which is the same trick real XCTest uses.
@objcMembers
open class XCTestCase: NSObject {
    open func setUp() {}
    open func tearDown() {}

    // `required` so the runner can instantiate a suite from its metatype.
    public required override init() { super.init() }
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
