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

    // MARK: - Reading captures

    private var listBody: Data {
        #"""
        {"items":[
          {"id":"cap_1","type":"lecture","title":"Organic Chemistry","startedAt":"2026-08-18T09:00:00.000Z",
           "durationSeconds":5400,"status":"ready","hasNotes":true},
          {"id":"cap_2","type":"meeting","title":"Standup","startedAt":"2026-08-17T09:00:00.000Z",
           "durationSeconds":600,"status":"generating","hasNotes":false}
        ]}
        """#.data(using: .utf8)!
    }

    func testListReturnsSummariesNewestFirstAsTheServerOrderedThem() async throws {
        StubProtocol.handler = { [listBody] _ in (200, listBody) }
        let client = MurmurAPIClient(baseURL: base, deviceKey: "mk_test", session: makeSession())

        let items = try await client.listCaptures()

        XCTAssertEqual(items.count, 2)
        // The server already sorts newest first; the client must not re-sort and quietly disagree.
        XCTAssertEqual(items.first?.title, "Organic Chemistry")
        XCTAssertEqual(items.first?.type, .lecture)
        XCTAssertEqual(items.first?.durationSeconds, 5400)
        XCTAssertTrue(items.first?.hasNotes == true)
        XCTAssertEqual(items.last?.status, "generating")
    }

    func testListSendsTheBearerTokenAndHitsTheRightPath() async throws {
        StubProtocol.handler = { [listBody] _ in (200, listBody) }
        let client = MurmurAPIClient(baseURL: base, deviceKey: "mk_test", session: makeSession())
        _ = try await client.listCaptures()

        let request = try XCTUnwrap(StubProtocol.lastRequest)
        XCTAssertEqual(request.url?.path, "/api/captures")
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(request.value(forHTTPHeaderField: "authorization"), "Bearer mk_test")
    }

    func testListSurfacesAnUnauthorizedDeviceRatherThanReturningEmpty() async {
        StubProtocol.handler = { _ in (401, #"{"error":"unauthorized","reason":"revoked"}"#.data(using: .utf8)!) }
        let client = MurmurAPIClient(baseURL: base, deviceKey: "mk_revoked", session: makeSession())
        do {
            _ = try await client.listCaptures()
            XCTFail("expected a throw")
        } catch let error as APIError {
            // An empty list would read as "you have no lectures", which is a lie and a bad one.
            XCTAssertEqual(error, .unauthorized)
        } catch {
            XCTFail("wrong error type: \(error)")
        }
    }

    func testFetchCaptureReturnsTranscriptBookmarksAndNotes() async throws {
        let body = #"""
        {"id":"cap_1","type":"lecture","title":"Organic Chemistry","startedAt":"2026-08-18T09:00:00.000Z",
         "durationSeconds":5400,"status":"ready","hasNotes":true,
         "transcript":{"fullText":"Entropy always increases.",
                       "segments":[{"text":"Entropy always increases.","startMs":0,"endMs":2400}],
                       "engine":"parakeet-tdt-v3"},
         "bookmarks":[{"atMs":120000,"label":"exam hint"},{"atMs":300000,"label":null}],
         "notes":[{"id":"note_1","model":"claude","generatedAt":"2026-08-18T10:00:00.000Z",
                   "sections":{"summary":"Stereochemistry.","keyPoints":["Chirality","R and S"]}}]}
        """#.data(using: .utf8)!
        StubProtocol.handler = { _ in (200, body) }
        let client = MurmurAPIClient(baseURL: base, deviceKey: "mk_test", session: makeSession())

        let detail = try await client.fetchCapture(id: "cap_1")

        XCTAssertEqual(detail.title, "Organic Chemistry")
        XCTAssertEqual(detail.transcript?.segments.first?.endMs, 2400)
        XCTAssertEqual(detail.bookmarks.count, 2)
        XCTAssertEqual(detail.bookmarks.first?.label, "exam hint")
        // A bookmark with no label is normal — the button records a moment without prompting.
        XCTAssertNil(detail.bookmarks.last?.label)
        XCTAssertEqual(detail.notes.first?.sections.summary, "Stereochemistry.")
        XCTAssertEqual(detail.notes.first?.sections.keyPoints, ["Chirality", "R and S"])
    }

    func testFetchCaptureCopesWithNoTranscriptAndNoNotes() async throws {
        // What every capture looks like today: synced, awaiting note generation.
        let body = #"""
        {"id":"cap_2","type":"lecture","title":"Fresh","startedAt":"2026-08-18T09:00:00.000Z",
         "durationSeconds":60,"status":"generating","hasNotes":false,
         "transcript":null,"bookmarks":[],"notes":[]}
        """#.data(using: .utf8)!
        StubProtocol.handler = { _ in (200, body) }
        let client = MurmurAPIClient(baseURL: base, deviceKey: "mk_test", session: makeSession())

        let detail = try await client.fetchCapture(id: "cap_2")
        XCTAssertNil(detail.transcript)
        XCTAssertTrue(detail.notes.isEmpty)
        XCTAssertTrue(detail.bookmarks.isEmpty)
    }

    func testFetchCaptureCarriesTheReasonAFailedGenerationGaveUp() async throws {
        // The whole of a failed regeneration, on the wire. Note what is *not* different: the
        // capture is `ready`, it has its notes, and their model and timestamp are unchanged —
        // because a regeneration that fails leaves all of that exactly as it was. `noteFailure`
        // is the only field that says anything happened at all, which is why it exists.
        let body = #"""
        {"id":"cap_1","type":"lecture","title":"Organic Chemistry","startedAt":"2026-08-18T09:00:00.000Z",
         "durationSeconds":5400,"status":"ready","hasNotes":true,
         "noteFailure":"The model would not write notes for this recording. Regenerating on a different model may work.",
         "transcript":null,"bookmarks":[],
         "notes":[{"id":"note_1","model":"gpt-5.6-luna","generatedAt":"2026-08-18T10:00:00.000Z",
                   "sections":{"summary":"Stereochemistry."}}]}
        """#.data(using: .utf8)!
        StubProtocol.handler = { _ in (200, body) }
        let client = MurmurAPIClient(baseURL: base, deviceKey: "mk_test", session: makeSession())

        let detail = try await client.fetchCapture(id: "cap_1")

        XCTAssertEqual(detail.status, "ready")
        XCTAssertEqual(detail.notes.count, 1)
        XCTAssertTrue(detail.noteFailure?.contains("would not write notes") == true)
    }

    func testACaptureWithNoFailureAndAnOlderServerBothDecodeAsNoFailure() async throws {
        // `listBody` above omits the field entirely, which is what a deployment predating it
        // sends. Absent must mean "nothing to report", not a decoding error that empties the
        // library.
        StubProtocol.handler = { [listBody] _ in (200, listBody) }
        let client = MurmurAPIClient(baseURL: base, deviceKey: "mk_test", session: makeSession())

        let items = try await client.listCaptures()

        XCTAssertEqual(items.count, 2)
        XCTAssertNil(items.first?.noteFailure)
    }

    func testListCarriesTheNoteSummaryAndDrawsNoLineWithoutOne() async throws {
        // The present case and the nothing-to-say case in one body, because they are the two
        // states a row has to draw: a sentence under the title, or the status wording instead.
        let body = #"""
        {"items":[
          {"id":"cap_1","type":"lecture","title":"Organic Chemistry","startedAt":"2026-08-18T09:00:00.000Z",
           "durationSeconds":5400,"status":"ready","hasNotes":true,
           "noteSummary":"Chirality, and why a mirror image is a different molecule."},
          {"id":"cap_2","type":"lecture","title":"Just recorded","startedAt":"2026-08-17T09:00:00.000Z",
           "durationSeconds":600,"status":"generating","hasNotes":false,"noteSummary":null}
        ]}
        """#.data(using: .utf8)!
        StubProtocol.handler = { _ in (200, body) }
        let client = MurmurAPIClient(baseURL: base, deviceKey: "mk_test", session: makeSession())

        let items = try await client.listCaptures()

        XCTAssertEqual(
            items.first?.noteSummary,
            "Chirality, and why a mirror image is a different molecule."
        )
        // Null is nil and not "", so a row can ask `noteSummary == nil` and get the right answer
        // rather than drawing a blank line where it promised a sentence.
        XCTAssertNil(items.last?.noteSummary)
    }

    func testAListWithoutTheSummaryKeyStillDecodesEveryCapture() async throws {
        // Pinned on the bytes, and on a body that omits the key entirely — which is what every
        // deployment older than the field sends, including whatever the user's phone is pointed
        // at on the day the app updates first. `listBody` above is exactly that body.
        //
        // The failure this exists to prevent is not a nil summary. It is a thrown decode: the
        // response decodes as `[CaptureSummary]`, so one unreadable field on one capture throws
        // the whole array and `listCaptures` reports `unreadable capture list` — an empty library
        // for a line of text under a title.
        StubProtocol.handler = { [listBody] _ in (200, listBody) }
        let client = MurmurAPIClient(baseURL: base, deviceKey: "mk_test", session: makeSession())

        let items = try await client.listCaptures()

        XCTAssertEqual(items.count, 2)
        XCTAssertEqual(items.first?.title, "Organic Chemistry")
        XCTAssertNil(items.first?.noteSummary)
        XCTAssertNil(items.last?.noteSummary)
    }

    func testASummaryOfAnUnexpectedShapeCostsTheLineAndNotTheList() async throws {
        // A server bug, a proxy that rewrote the body, a field that becomes an object on a later
        // deployment: whatever the cause, a row can lose its sentence. It must not take the other
        // captures with it, which is what a strict decode of this field would do.
        let body = #"""
        {"items":[
          {"id":"cap_1","type":"lecture","title":"Organic Chemistry","startedAt":"2026-08-18T09:00:00.000Z",
           "durationSeconds":5400,"status":"ready","hasNotes":true,"noteSummary":{"text":"Chirality."}},
          {"id":"cap_2","type":"lecture","title":"Standup","startedAt":"2026-08-17T09:00:00.000Z",
           "durationSeconds":600,"status":"ready","hasNotes":true,"noteSummary":"Sprint scope."}
        ]}
        """#.data(using: .utf8)!
        StubProtocol.handler = { _ in (200, body) }
        let client = MurmurAPIClient(baseURL: base, deviceKey: "mk_test", session: makeSession())

        let items = try await client.listCaptures()

        XCTAssertEqual(items.count, 2)
        XCTAssertNil(items.first?.noteSummary)
        XCTAssertEqual(items.first?.title, "Organic Chemistry")
        XCTAssertEqual(items.last?.noteSummary, "Sprint scope.")
    }

    /// A capture type this build has never heard of costs that capture's *type* and nothing else.
    ///
    /// Pinned on the bytes, and on an array, because the array is the blast radius: `listCaptures`
    /// decodes `[CaptureSummary]`, so a strict `CaptureType` decode turns one unknown word on one
    /// capture into `unreadable capture list` — a blank library. This is the `Folder.subject` bug
    /// with the library on the line instead of the folder chips.
    ///
    /// `.lecture` rather than a new `.unknown` case: `CaptureType` is also what `CapturePayload`
    /// sends, and a case that exists on the way in is a case that can go out into an enum Postgres
    /// refuses.
    func testAnUnknownCaptureTypeCostsTheTypeAndNotTheList() async throws {
        let body = #"""
        {"items":[
          {"id":"cap_1","type":"seminar","title":"Organic Chemistry","startedAt":"2026-08-18T09:00:00.000Z",
           "durationSeconds":5400,"status":"ready","hasNotes":true},
          {"id":"cap_2","type":"meeting","title":"Standup","startedAt":"2026-08-17T09:00:00.000Z",
           "durationSeconds":600,"status":"ready","hasNotes":true}
        ]}
        """#.data(using: .utf8)!
        StubProtocol.handler = { _ in (200, body) }
        let client = MurmurAPIClient(baseURL: base, deviceKey: "mk_test", session: makeSession())

        let items = try await client.listCaptures()

        // Both captures, in order — the unknown word is not allowed to take the known capture
        // with it, which is the whole assertion.
        XCTAssertEqual(items.count, 2)
        XCTAssertEqual(items.first?.title, "Organic Chemistry")
        XCTAssertEqual(items.first?.type, .lecture)
        XCTAssertEqual(items.last?.type, .meeting)
    }

    /// The other half of the line: a response with no `type` at all is broken rather than old, and
    /// must still throw. Without this, the tolerance above would quietly accept any shape.
    func testACaptureWithNoTypeAtAllIsStillAFailedDecode() async throws {
        let body = #"""
        {"items":[
          {"id":"cap_1","title":"Organic Chemistry","startedAt":"2026-08-18T09:00:00.000Z",
           "durationSeconds":5400,"status":"ready","hasNotes":true}
        ]}
        """#.data(using: .utf8)!
        StubProtocol.handler = { _ in (200, body) }
        let client = MurmurAPIClient(baseURL: base, deviceKey: "mk_test", session: makeSession())

        do {
            _ = try await client.listCaptures()
            XCTFail("a capture with no type should not decode")
        } catch {
            XCTAssertEqual(error as? APIError, .rejected("unreadable capture list"))
        }
    }

    func testListCarriesAFailureReasonPerCapture() async throws {
        let body = #"""
        {"items":[
          {"id":"cap_1","type":"lecture","title":"Organic Chemistry","startedAt":"2026-08-18T09:00:00.000Z",
           "durationSeconds":5400,"status":"ready","hasNotes":true,
           "noteFailure":"Note generation did not succeed after several attempts."},
          {"id":"cap_2","type":"meeting","title":"Standup","startedAt":"2026-08-17T09:00:00.000Z",
           "durationSeconds":600,"status":"ready","hasNotes":true,"noteFailure":null}
        ]}
        """#.data(using: .utf8)!
        StubProtocol.handler = { _ in (200, body) }
        let client = MurmurAPIClient(baseURL: base, deviceKey: "mk_test", session: makeSession())

        let items = try await client.listCaptures()

        // Two captures that are byte-for-byte identical on every other field. Without this one,
        // the library row for the first is indistinguishable from the row for the second.
        XCTAssertNotNil(items.first?.noteFailure)
        XCTAssertNil(items.last?.noteFailure)
    }

    // MARK: - How long the phone waits on a whole lecture (defect 1)
    //
    // The arithmetic and the relationships to the server's constants live in `NotesAPITests`,
    // next to the `ServerTiming` mirror they are derived from. What is here is the other half:
    // that the two requests which carry a transcript are stamped with the payload-sized bound and
    // not with the sixty-second default they used to inherit from `URLSession.shared`.

    func testSyncingATranscriptAsksForThePayloadTimeout() async throws {
        StubProtocol.handler = { _ in (201, #"{"id":"abc","created":true}"#.data(using: .utf8)!) }
        let client = MurmurAPIClient(baseURL: base, deviceKey: "mk_test", session: makeSession())

        _ = try await client.sync(payload())

        let request = try XCTUnwrap(StubProtocol.lastRequest)
        XCTAssertEqual(request.timeoutInterval, MurmurAPITimeouts.default.capturePayload)
    }

    func testFetchingACaptureAsksForThePayloadTimeoutToo() async throws {
        let body = #"""
        {"id":"cap_1","type":"lecture","title":"Organic Chemistry","startedAt":"2026-08-18T09:00:00.000Z",
         "durationSeconds":5400,"status":"ready","hasNotes":false,
         "transcript":null,"bookmarks":[],"notes":[]}
        """#.data(using: .utf8)!
        StubProtocol.handler = { _ in (200, body) }
        let client = MurmurAPIClient(baseURL: base, deviceKey: "mk_test", session: makeSession())

        _ = try await client.fetchCapture(id: "cap_1")

        let request = try XCTUnwrap(StubProtocol.lastRequest)
        // The same lecture coming back the other way, for the same reason.
        XCTAssertEqual(request.timeoutInterval, MurmurAPITimeouts.default.capturePayload)
    }

    func testListingCapturesDoesNotBorrowThePayloadTimeout() async throws {
        // A page of titles and timestamps carries no transcript, and somebody is watching a
        // spinner while it loads. Handing every request the most generous number available is the
        // blanket-constant mistake in the other direction.
        StubProtocol.handler = { [listBody] _ in (200, listBody) }
        let client = MurmurAPIClient(baseURL: base, deviceKey: "mk_test", session: makeSession())

        _ = try await client.listCaptures()

        let request = try XCTUnwrap(StubProtocol.lastRequest)
        XCTAssertEqual(request.timeoutInterval, MurmurAPITimeouts.default.standard)
        XCTAssertLessThan(request.timeoutInterval, MurmurAPITimeouts.default.capturePayload)
    }

    func testThePayloadTimeoutOutlastsTheServersBudgetForWritingATranscript() async throws {
        // Restated here because this file is where the captures endpoints are tested: the sync
        // may legitimately be silent for as long as the backend allows one to take, which is
        // DRAIN_BUDGET_MS − MAX_STEP_MS. Sixty seconds did not clear that either.
        XCTAssertGreaterThan(MurmurAPITimeouts.default.capturePayload, ServerTiming.syncBudget)
        XCTAssertLessThan(
            URLSessionConfiguration.default.timeoutIntervalForRequest, ServerTiming.syncBudget
        )
    }

    func testFetchCaptureMapsNotFoundToARejection() async {
        StubProtocol.handler = { _ in (404, #"{"error":"not_found"}"#.data(using: .utf8)!) }
        let client = MurmurAPIClient(baseURL: base, deviceKey: "mk_test", session: makeSession())
        do {
            _ = try await client.fetchCapture(id: "nope")
            XCTFail("expected a throw")
        } catch let error as APIError {
            XCTAssertEqual(error, .rejected("not_found"))
            XCTAssertFalse(error.isRetryable)
        } catch {
            XCTFail("wrong error type: \(error)")
        }
    }
}
