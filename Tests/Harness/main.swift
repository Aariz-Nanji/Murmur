// Runs every test in the generated registry.
//
// The registry (`GeneratedRegistry.swift`) is produced by Scripts/run-tests.sh from the test
// sources immediately before compilation. See `RegisteredTest` in XCTest.swift for why discovery
// is generated rather than done through the Objective-C runtime — the short version is that
// `perform(selector)` cannot run an `async` test, and failed to run them *silently*.

import Foundation

struct TestResult {
    let suite: String
    let name: String
    let failures: [String]
    var passed: Bool { failures.isEmpty }
}

// MARK: - Run

var results: [TestResult] = []
let started = Date()
let registered = makeRegisteredTests()

// A registry that came back empty means the generator matched nothing — a broken regex, a renamed
// file, a changed class declaration. Reporting "0 tests passed" as success is precisely the
// silent-failure mode this harness exists to prevent, so treat it as fatal.
if registered.isEmpty {
    print("✗ no tests were discovered — the registry generator matched nothing")
    exit(1)
}

for test in registered {
    TestReporter.currentFailures = []
    await test.run()
    results.append(TestResult(
        suite: test.suite,
        name: test.name,
        failures: TestReporter.currentFailures
    ))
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
