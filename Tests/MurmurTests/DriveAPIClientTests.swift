import XCTest
@testable import MurmurKit

/// Intercepts requests and keeps their bodies.
///
/// Its own copy, as `FolderEditingTests` explains: `URLProtocol` sees `httpBody` drained into
/// `httpBodyStream`, so a test that reads `httpBody` asserts against nil and passes for the wrong
/// reason. Every body assertion here reads the stream.
private final class DriveStubProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: (@Sendable (URLRequest) -> (Int, Data))?
    nonisolated(unsafe) static var lastRequest: URLRequest?
    nonisolated(unsafe) static var lastBody: Data?
    nonisolated(unsafe) static var requestCount = 0

    static func reset() {
        handler = nil
        lastRequest = nil
        lastBody = nil
        requestCount = 0
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        Self.lastRequest = request
        Self.lastBody = Self.readBody(of: request)
        Self.requestCount += 1

        let (status, body) = Self.handler?(request) ?? (200, Data())
        let response = HTTPURLResponse(
            url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }

    private static func readBody(of request: URLRequest) -> Data? {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let read = stream.read(&buffer, maxLength: buffer.count)
            if read <= 0 { break }
            data.append(contentsOf: buffer[0..<read])
        }
        return data
    }
}

/// Spec test 31: each client method sends the right method, path, body and bearer header, and
/// reads the documented response.
final class DriveAPIClientTests: XCTestCase {

    private let base = URL(string: "https://example.test")!

    private func client() -> MurmurAPIClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [DriveStubProtocol.self]
        return MurmurAPIClient(baseURL: base, deviceKey: "mk_test", session: URLSession(configuration: config))
    }

    override func tearDown() {
        DriveStubProtocol.reset()
        super.tearDown()
    }

    private func respond(_ status: Int, _ json: String) {
        let data = Data(json.utf8)
        DriveStubProtocol.handler = { _ in (status, data) }
    }

    private func sentBody() throws -> [String: Any] {
        let data = try XCTUnwrap(DriveStubProtocol.lastBody, "no body was sent")
        XCTAssertFalse(data.isEmpty, "the body was empty")
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    /// Method, path, query and bearer, for the request just sent.
    private func assertSent(
        _ method: String, _ path: String, query: [String: String] = [:],
        file: StaticString = #filePath, line: UInt = #line
    ) throws {
        let request = try XCTUnwrap(DriveStubProtocol.lastRequest, file: file, line: line)
        XCTAssertEqual(request.httpMethod, method, file: file, line: line)
        XCTAssertEqual(request.url?.path, path, file: file, line: line)
        XCTAssertEqual(request.value(forHTTPHeaderField: "authorization"), "Bearer mk_test", file: file, line: line)
        let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
        var sent: [String: String] = [:]
        for item in items { sent[item.name] = item.value ?? "" }
        XCTAssertEqual(sent, query, file: file, line: line)
    }

    // MARK: - Fixtures from the spec's shapes

    private let folder = """
        {"id":"ref-1","driveFolderId":"drv-1","name":"Murmur Notes",
         "url":"https://drive.google.com/drive/folders/drv-1","origin":"created"}
        """

    private var run: String {
        """
        {"id":"run-1","kind":"bulk","mode":"mirror","status":"running",
         "createdAt":"2026-11-20T09:15:00.000Z","finishedAt":null,"destination":\(folder),
         "counts":{"total":3,"pending":2,"running":1,"done":0,"unchanged":0,"skipped":0,"failed":0},
         "error":null,"nextPollMs":2000}
        """
    }

    private var connection: String {
        #"{"status":"active","email":"name@gmail.com","connectedAt":"2026-11-20T09:15:00.000Z","defaultFolder":\#(folder)}"#
    }

    private let start = #"{"sessionId":"s-1","authorizeUrl":"https://accounts.google.com/o/oauth2/v2/auth?x=1","callbackScheme":"murmur"}"#

    // MARK: - Connection

    func testGoogleConnection() async throws {
        respond(200, #"{"connection":\#(connection)}"#)
        let result = try await client().googleConnection()
        try assertSent("GET", "/api/google/connection")
        XCTAssertEqual(result?.email, "name@gmail.com")
        XCTAssertEqual(result?.defaultFolder?.id, "ref-1")
    }

    func testGoogleConnectionNullIsNotConnected() async throws {
        respond(200, #"{"connection":null}"#)
        let result = try await client().googleConnection()
        XCTAssertNil(result)
    }

    func testStartGoogleConnect() async throws {
        respond(200, start)
        let result = try await client().startGoogleConnect()
        try assertSent("POST", "/api/google/connection/start")
        XCTAssertEqual(try sentBody().count, 0)
        XCTAssertEqual(result.sessionId, "s-1")
        XCTAssertEqual(result.callbackScheme, "murmur")
    }

    func testGoogleSession() async throws {
        respond(200, #"{"status":"ok","error":null,"folders":[\#(folder)]}"#)
        let result = try await client().googleSession(id: "s-1")
        try assertSent("GET", "/api/google/sessions/s-1")
        XCTAssertEqual(result.status, .ok)
        XCTAssertEqual(result.folders.map(\.id), ["ref-1"])
    }

    func testDisconnectGoogle() async throws {
        respond(200, #"{"disconnected":true,"revoked":true,"cancelledRuns":1}"#)
        let result = try await client().disconnectGoogle()
        try assertSent("DELETE", "/api/google/connection")
        XCTAssertEqual(result, GoogleDisconnection(disconnected: true, revoked: true, cancelledRuns: 1))
    }

    func testSetDefaultFolder() async throws {
        respond(200, #"{"connection":\#(connection)}"#)
        let result = try await client().setDefaultFolder(ref: "ref-1")
        try assertSent("PUT", "/api/google/connection/default-folder")
        XCTAssertEqual(try sentBody() as NSDictionary, ["driveFolderRef": "ref-1"])
        XCTAssertEqual(DriveStubProtocol.lastRequest?.value(forHTTPHeaderField: "content-type"), "application/json")
        XCTAssertEqual(result.defaultFolder?.id, "ref-1")
    }

    // MARK: - Picker and folders

    func testStartPickerForAMapping() async throws {
        respond(200, start)
        _ = try await client().startPicker(target: .mapping(folderId: "f-math"), multiple: false)
        try assertSent("POST", "/api/google/picker/start")
        let body = try sentBody()
        XCTAssertEqual(body["target"] as? NSDictionary, ["kind": "mapping", "folderId": "f-math"])
        XCTAssertEqual(body["multiple"] as? Bool, false)
    }

    func testStartPickerDefaultsToOnePick() async throws {
        respond(200, start)
        _ = try await client().startPicker(target: .defaultFolder)
        XCTAssertEqual(try sentBody()["multiple"] as? Bool, false)
        XCTAssertEqual(try sentBody()["target"] as? NSDictionary, ["kind": "default"])
    }

    func testDriveFolders() async throws {
        respond(200, #"{"items":[\#(folder)]}"#)
        let result = try await client().driveFolders()
        try assertSent("GET", "/api/drive/folders")
        XCTAssertEqual(result.map(\.name), ["Murmur Notes"])
    }

    func testCreateDriveFolderInMyDriveWithAPairing() async throws {
        respond(201, #"{"folder":\#(folder)}"#)
        let requestId = UUID(uuidString: "2B1E8C1A-0000-4000-8000-000000000042")!
        let result = try await client().createDriveFolder(
            name: "Math", parent: DriveFolderRef.myDriveParent, requestId: requestId, mapFolderId: "f-math"
        )
        try assertSent("POST", "/api/drive/folders")
        XCTAssertEqual(try sentBody() as NSDictionary, [
            "name": "Math", "parent": "root",
            "requestId": "2b1e8c1a-0000-4000-8000-000000000042", "mapFolderId": "f-math",
        ])
        XCTAssertEqual(result.id, "ref-1")
    }

    func testCreateDriveFolderRepeatIs200AndOmitsAnAbsentMapping() async throws {
        respond(200, #"{"folder":\#(folder)}"#)
        _ = try await client().createDriveFolder(name: "Murmur", parent: "root", requestId: UUID(), mapFolderId: nil)
        XCTAssertFalse(try sentBody().keys.contains("mapFolderId"))
    }

    func testMappings() async throws {
        respond(200, #"{"items":[{"folderId":"f-math","folderName":"Math","driveFolder":\#(folder)}]}"#)
        let result = try await client().mappings()
        try assertSent("GET", "/api/drive/mappings")
        XCTAssertEqual(result.map(\.folderName), ["Math"])
    }

    func testSetMapping() async throws {
        respond(200, #"{"folderId":"f-math","driveFolder":\#(folder)}"#)
        let result = try await client().setMapping(folderId: "f-math", ref: "ref-1")
        try assertSent("PUT", "/api/drive/mappings/f-math")
        XCTAssertEqual(try sentBody() as NSDictionary, ["driveFolderRef": "ref-1"])
        XCTAssertEqual(result.id, "ref-1")
    }

    func testRemoveMapping() async throws {
        respond(200, #"{"folderId":"f-math","removed":true}"#)
        let removed = try await client().removeMapping(folderId: "f-math")
        try assertSent("DELETE", "/api/drive/mappings/f-math")
        XCTAssertTrue(removed)
    }

    // MARK: - Exports

    func testStartExport() async throws {
        respond(202, #"{"run":\#(run)}"#)
        let result = try await client().startExport(.bulk(mode: .mirror, timeZone: "Europe/London"))
        try assertSent("POST", "/api/exports")
        let body = try sentBody()
        XCTAssertEqual(body["kind"] as? String, "bulk")
        XCTAssertEqual(body["mode"] as? String, "mirror")
        XCTAssertEqual(body["timeZone"] as? String, "Europe/London")
        XCTAssertEqual(body["includeTranscript"] as? Bool, false)
        XCTAssertEqual(result.id, "run-1")
    }

    func testActiveExports() async throws {
        respond(200, #"{"items":[\#(run)]}"#)
        let result = try await client().activeExports()
        try assertSent("GET", "/api/exports", query: ["active": "true", "limit": "20"])
        XCTAssertEqual(result.map(\.id), ["run-1"])
    }

    func testExportDetailWithAFilter() async throws {
        respond(200, #"{"run":\#(run),"items":[]}"#)
        let result = try await client().export(id: "run-1", items: .all)
        try assertSent("GET", "/api/exports/run-1", query: ["items": "all"])
        XCTAssertEqual(result.run.id, "run-1")
    }

    func testExportDetailDefaultsToFailed() async throws {
        respond(200, #"{"run":\#(run),"items":[]}"#)
        _ = try await client().export(id: "run-1")
        try assertSent("GET", "/api/exports/run-1", query: ["items": "failed"])
    }

    func testRunExports() async throws {
        respond(200, #"{"steps":2,"active":1,"runs":[\#(run)]}"#)
        let result = try await client().runExports()
        try assertSent("POST", "/api/exports/run")
        XCTAssertEqual(try sentBody().count, 0)
        XCTAssertEqual(result.active, 1)
        // The route may work for up to its maxDuration of 60 s, so the request has to outlast it.
        XCTAssertGreaterThan(DriveStubProtocol.lastRequest?.timeoutInterval ?? 0, 60)
    }

    func testRetryExportNamedItems() async throws {
        respond(202, #"{"run":\#(run)}"#)
        _ = try await client().retryExport(id: "run-1", itemIds: ["i-1", "i-2"])
        try assertSent("POST", "/api/exports/run-1/retry")
        XCTAssertEqual(try sentBody()["itemIds"] as? [String], ["i-1", "i-2"])
    }

    func testRetryExportAllFailedSendsAnEmptyBody() async throws {
        respond(202, #"{"run":\#(run)}"#)
        _ = try await client().retryExport(id: "run-1")
        XCTAssertEqual(try sentBody().count, 0)
    }

    func testCancelExport() async throws {
        respond(200, #"{"run":\#(run)}"#)
        let result = try await client().cancelExport(id: "run-1")
        try assertSent("POST", "/api/exports/run-1/cancel")
        XCTAssertEqual(result.id, "run-1")
    }

    func testCaptureExports() async throws {
        respond(200, #"{"items":[{"destination":\#(folder),"docUrl":"https://docs.google.com/document/d/d1/edit","exportedAt":"2026-11-20T09:15:00Z"}]}"#)
        let result = try await client().captureExports(captureId: "cap-1")
        try assertSent("GET", "/api/captures/cap-1/exports")
        XCTAssertEqual(result.map(\.folderName), ["Murmur Notes"])
    }

    // MARK: - Failures

    func testASecondBulkExportIsAConflictCarryingTheRunningRunsId() async {
        respond(409, #"{"error":"export_in_progress","runId":"run-0"}"#)
        do {
            _ = try await client().startExport(.bulk(mode: .map))
            XCTFail("expected a throw")
        } catch let error as DriveAPIError {
            XCTAssertEqual(error, .conflict(code: .exportInProgress, runId: "run-0"))
            XCTAssertFalse(error.isRetryable)
            XCTAssertEqual(error.errorDescription, "An export is already running.")
        } catch {
            XCTFail("wrong error: \(error)")
        }
    }

    func testOtherConflictsHaveNoRunId() async {
        respond(409, #"{"error":"not_connected"}"#)
        do {
            _ = try await client().startPicker(target: .destination)
            XCTFail("expected a throw")
        } catch let error as DriveAPIError {
            XCTAssertEqual(error, .conflict(code: .notConnected, runId: nil))
            XCTAssertEqual(error.errorDescription, "Connect a Google account to export to Drive.")
        } catch {
            XCTFail("wrong error: \(error)")
        }
    }

    func testAnUnreadableConflictIsStillAConflict() async {
        respond(409, "not json")
        do {
            _ = try await client().startExport(.single(captureId: "c"))
            XCTFail("expected a throw")
        } catch let error as DriveAPIError {
            XCTAssertEqual(error, .conflict(code: .unknownValue, runId: nil))
        } catch {
            XCTFail("wrong error: \(error)")
        }
    }

    func testNotFoundIsRejected() async {
        respond(404, #"{"error":"not_found"}"#)
        do {
            _ = try await client().export(id: "someone-elses")
            XCTFail("expected a throw")
        } catch let error as APIError {
            XCTAssertEqual(error, .rejected("not_found"))
            XCTAssertFalse(error.isRetryable)
        } catch {
            XCTFail("wrong error: \(error)")
        }
    }

    func testNotConfiguredNamesTheSetting() async {
        respond(503, #"{"error":"not_configured","detail":"GOOGLE_TOKEN_KEY"}"#)
        do {
            _ = try await client().googleConnection()
            XCTFail("expected a throw")
        } catch let error as APIError {
            XCTAssertEqual(error, .notConfigured("GOOGLE_TOKEN_KEY"))
        } catch {
            XCTFail("wrong error: \(error)")
        }
    }

    func testAnUnreadableBodyIsRejected() async {
        respond(200, #"{"items":"nope"}"#)
        do {
            _ = try await client().activeExports()
            XCTFail("expected a throw")
        } catch let error as APIError {
            if case .rejected = error {} else { XCTFail("wrong case: \(error)") }
        } catch {
            XCTFail("wrong error: \(error)")
        }
    }

    func testTheClientIsADriveExporter() {
        let exporter: any DriveExporting = client()
        XCTAssertNotNil(exporter)
    }
}
