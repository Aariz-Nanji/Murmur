import XCTest
@testable import MurmurKit

/// Intercepts requests so the client is tested against exact responses rather than a live API.
private final class StubProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: (@Sendable (URLRequest) -> (Int, Data))?
    nonisolated(unsafe) static var lastRequest: URLRequest?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        Self.lastRequest = request
        let (status, body) = Self.handler?(request) ?? (200, Data())
        let response = HTTPURLResponse(
            url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
}

final class MurmurAPIClientTests: XCTestCase {

    private let base = URL(string: "https://example.test")!

    private func makeSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubProtocol.self]
        return URLSession(configuration: config)
    }

    private func payload() -> CapturePayload {
        CapturePayload(
            clientId: UUID(), type: .lecture, title: "Lecture",
            startedAt: Date(timeIntervalSince1970: 0), durationSeconds: 60,
            transcript: TranscriptPayload(fullText: "Hello.", segments: [], engine: "parakeet-tdt-v3")
        )
    }

    override func tearDown() {
        StubProtocol.handler = nil
        StubProtocol.lastRequest = nil
        super.tearDown()
    }

    func testSendsTheBearerTokenAndJsonContentType() async throws {
        StubProtocol.handler = { _ in (201, #"{"id":"abc","created":true}"#.data(using: .utf8)!) }
        let client = MurmurAPIClient(baseURL: base, deviceKey: "mk_test", session: makeSession())

        _ = try await client.sync(payload())

        let request = try XCTUnwrap(StubProtocol.lastRequest)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.path, "/api/captures")
        XCTAssertEqual(request.value(forHTTPHeaderField: "authorization"), "Bearer mk_test")
        XCTAssertEqual(request.value(forHTTPHeaderField: "content-type"), "application/json")
    }

    func testParsesACreatedResponse() async throws {
        StubProtocol.handler = { _ in (201, #"{"id":"cap_1","created":true}"#.data(using: .utf8)!) }
        let client = MurmurAPIClient(baseURL: base, deviceKey: "mk_test", session: makeSession())

        let outcome = try await client.sync(payload())
        XCTAssertEqual(outcome.id, "cap_1")
        XCTAssertTrue(outcome.created)
    }

    func testParsesAnIdempotentReplayAsSuccessNotFailure() async throws {
        StubProtocol.handler = { _ in (200, #"{"id":"cap_1","created":false}"#.data(using: .utf8)!) }
        let client = MurmurAPIClient(baseURL: base, deviceKey: "mk_test", session: makeSession())

        // 200 + created:false is what a resend looks like. Treating it as an error would make
        // the queue retry forever against a server that has already stored the lecture.
        let outcome = try await client.sync(payload())
        XCTAssertFalse(outcome.created)
        XCTAssertEqual(outcome.id, "cap_1")
    }

    func testUnauthorizedIsNotRetryable() async {
        StubProtocol.handler = { _ in (401, #"{"error":"unauthorized","reason":"revoked"}"#.data(using: .utf8)!) }
        let client = MurmurAPIClient(baseURL: base, deviceKey: "mk_bad", session: makeSession())

        do {
            _ = try await client.sync(payload())
            XCTFail("expected a throw")
        } catch let error as APIError {
            XCTAssertEqual(error, .unauthorized)
            // A revoked key will still be revoked in ten minutes. Retrying wastes battery and
            // hides the real problem from the user.
            XCTAssertFalse(error.isRetryable)
        } catch {
            XCTFail("wrong error type: \(error)")
        }
    }

    func testRejectedPayloadIsNotRetryable() async {
        StubProtocol.handler = { _ in
            (400, #"{"error":"invalid_payload","detail":"title must be a non-empty string"}"#.data(using: .utf8)!)
        }
        let client = MurmurAPIClient(baseURL: base, deviceKey: "mk_test", session: makeSession())

        do {
            _ = try await client.sync(payload())
            XCTFail("expected a throw")
        } catch let error as APIError {
            XCTAssertEqual(error, .rejected("title must be a non-empty string"))
            XCTAssertFalse(error.isRetryable)
        } catch {
            XCTFail("wrong error type: \(error)")
        }
    }

    func testServerErrorIsRetryable() async {
        StubProtocol.handler = { _ in (503, Data()) }
        let client = MurmurAPIClient(baseURL: base, deviceKey: "mk_test", session: makeSession())

        do {
            _ = try await client.sync(payload())
            XCTFail("expected a throw")
        } catch let error as APIError {
            XCTAssertEqual(error, .server(503))
            XCTAssertTrue(error.isRetryable)
        } catch {
            XCTFail("wrong error type: \(error)")
        }
    }

    func testRegistrationSendsTheBootstrapSecretHeader() async throws {
        StubProtocol.handler = { _ in
            (201, #"{"id":"dev_1","name":"iPhone","key":"mk_secret"}"#.data(using: .utf8)!)
        }
        let registration = try await MurmurAPIClient.register(
            name: "iPhone", baseURL: base, bootstrapSecret: "shhh", session: makeSession()
        )

        XCTAssertEqual(registration.key, "mk_secret")
        XCTAssertEqual(StubProtocol.lastRequest?.value(forHTTPHeaderField: "x-bootstrap-secret"), "shhh")
    }

    func testRegistrationWithoutTheSecretSurfacesForbidden() async {
        StubProtocol.handler = { _ in (403, #"{"error":"forbidden"}"#.data(using: .utf8)!) }
        do {
            _ = try await MurmurAPIClient.register(
                name: "iPhone", baseURL: base, bootstrapSecret: "wrong", session: makeSession()
            )
            XCTFail("expected a throw")
        } catch let error as APIError {
            XCTAssertEqual(error, .forbidden)
        } catch {
            XCTFail("wrong error type: \(error)")
        }
    }
}
