import XCTest
@testable import MurmurKit

/// Spec test 32: `GoogleCallback` parses `murmur://google/done?...` and ignores anything else.
///
/// The parse is a convenience only. The app always asks `GET /api/google/sessions/:id` for the
/// real outcome, so what matters here is that nothing other than our own return URL is accepted,
/// and that the session id is safe to put in a path.
final class GoogleCallbackTests: XCTestCase {

    private let session = "6c4f1f0e-2b7a-4c1d-9a51-3f0e8d2c7b10"

    private func parse(_ string: String) -> (sessionId: String, result: GoogleCallback.Result)? {
        GoogleCallback.parse(URL(string: string)!)
    }

    func testParsesOk() throws {
        let parsed = try XCTUnwrap(parse("murmur://google/done?session=\(session)&result=ok"))
        XCTAssertEqual(parsed.sessionId, session)
        XCTAssertEqual(parsed.result, .ok)
    }

    func testParsesCancelled() throws {
        XCTAssertEqual(parse("murmur://google/done?session=\(session)&result=cancelled")?.result, .cancelled)
    }

    func testParsesAnErrorWithAndWithoutACode() {
        XCTAssertEqual(parse("murmur://google/done?session=\(session)&result=error&code=session_expired")?.result,
                       .error(.sessionExpired))
        XCTAssertEqual(parse("murmur://google/done?session=\(session)&result=error&code=brand_new")?.result,
                       .error(.unknownValue))
        XCTAssertEqual(parse("murmur://google/done?session=\(session)&result=error")?.result, .error(nil))
    }

    func testTheSessionIdIsReturnedLowercased() {
        XCTAssertEqual(parse("murmur://google/done?session=\(session.uppercased())&result=ok")?.sessionId, session)
    }

    func testIgnoresOtherSchemesHostsAndPaths() {
        XCTAssertNil(parse("https://google/done?session=\(session)&result=ok"))
        XCTAssertNil(parse("murmurx://google/done?session=\(session)&result=ok"))
        XCTAssertNil(parse("murmur://googlex/done?session=\(session)&result=ok"))
        XCTAssertNil(parse("murmur://evil.example/done?session=\(session)&result=ok"))
        XCTAssertNil(parse("murmur://google/done/more?session=\(session)&result=ok"))
        XCTAssertNil(parse("murmur://google/start?session=\(session)&result=ok"))
        XCTAssertNil(parse("murmur://google?session=\(session)&result=ok"))
    }

    func testIgnoresAMissingOrMalformedSession() {
        XCTAssertNil(parse("murmur://google/done?result=ok"))
        XCTAssertNil(parse("murmur://google/done?session=&result=ok"))
        // Not a uuid, and specifically not something that could walk up a path.
        XCTAssertNil(parse("murmur://google/done?session=..%2F..%2Fexports&result=ok"))
        XCTAssertNil(parse("murmur://google/done?session=abc&result=ok"))
    }

    func testIgnoresAMissingOrUnknownResult() {
        XCTAssertNil(parse("murmur://google/done?session=\(session)"))
        XCTAssertNil(parse("murmur://google/done?session=\(session)&result=maybe"))
    }

    func testTheSchemeIsTheOneTheServerSends() {
        XCTAssertEqual(GoogleCallback.scheme, "murmur")
    }
}
