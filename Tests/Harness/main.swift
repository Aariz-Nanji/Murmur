// Discovers and runs every XCTestCase subclass, the way a test bundle would.
//
// Test discovery uses the Objective-C runtime: walk the loaded classes, keep the ones that
// descend from XCTestCase, and invoke every method whose selector starts with "test". That is
// the same mechanism real XCTest uses, which is why the test files need no annotations.

import Foundation
import ObjectiveC

struct TestResult {
    let suite: String
    let name: String
    let failures: [String]
    var passed: Bool { failures.isEmpty }
}

func discoverSuites() -> [XCTestCase.Type] {
    // Only look at classes defined in *this* binary. Enumerating every loaded class means
    // touching Objective-C internals that are not safe to introspect or message — doing so
    // crashes in the Foundation deallocation machinery.
    guard let image = class_getImageName(XCTestCase.self) else { return [] }

    var count: UInt32 = 0
    guard let names = objc_copyClassNamesForImage(image, &count) else { return [] }
    defer { free(UnsafeMutableRawPointer(names)) }

    var suites: [XCTestCase.Type] = []
    for index in 0..<Int(count) {
        let name = String(cString: names[index])
        guard let candidate = objc_getClass(name) as? AnyClass else { continue }

        // Walk up the hierarchy rather than using `is`, which would need a metatype cast.
        var superclass: AnyClass? = class_getSuperclass(candidate)
        while let current = superclass {
            if current == XCTestCase.self {
                if let suite = candidate as? XCTestCase.Type { suites.append(suite) }
                break
            }
            superclass = class_getSuperclass(current)
        }
    }
    return suites.sorted { String(describing: $0) < String(describing: $1) }
}

func testMethods(of suite: XCTestCase.Type) -> [Selector] {
    var count: UInt32 = 0
    guard let methods = class_copyMethodList(suite, &count) else { return [] }
    defer { free(methods) }

    var selectors: [Selector] = []
    for index in 0..<Int(count) {
        let selector = method_getName(methods[index])
        let name = NSStringFromSelector(selector)
        // Zero-argument methods only: a selector containing ':' takes parameters.
        if name.hasPrefix("test"), !name.contains(":") {
            selectors.append(selector)
        }
    }
    return selectors.sorted { NSStringFromSelector($0) < NSStringFromSelector($1) }
}

// MARK: - Run

var results: [TestResult] = []
let started = Date()

for suite in discoverSuites() {
    let suiteName = String(describing: suite)
    for selector in testMethods(of: suite) {
        let instance = suite.init()
        TestReporter.currentFailures = []
        instance.setUp()
        instance.perform(selector)
        instance.tearDown()
        results.append(TestResult(
            suite: suiteName,
            name: NSStringFromSelector(selector),
            failures: TestReporter.currentFailures
        ))
    }
}

// MARK: - Report

let failed = results.filter { !$0.passed }
var lastSuite = ""
for result in results where !result.passed {
    if result.suite != lastSuite {
        print("\n\(result.suite)")
        lastSuite = result.suite
    }
    print("  ✗ \(result.name)")
    for failure in result.failures {
        print("      \(failure)")
    }
}

let elapsed = String(format: "%.3f", Date().timeIntervalSince(started))
print("")
if failed.isEmpty {
    print("✓ \(results.count) tests passed in \(elapsed)s")
    exit(0)
} else {
    print("✗ \(failed.count) of \(results.count) tests failed in \(elapsed)s")
    exit(1)
}
