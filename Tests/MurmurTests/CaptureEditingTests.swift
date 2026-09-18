import XCTest
@testable import MurmurKit

/// Intercepts requests *and keeps their bodies*, which the other stub in this suite deliberately
/// does not.
///
/// `URLProtocol` is handed a request whose `httpBody` has already been drained into
/// `httpBodyStream`, so `lastRequest?.httpBody` is `nil` for every request that had one. That is
/// not a curiosity here — it is a trap with teeth. The single most important assertion in this
/// file is "a rename does not mention `folderId`", and written against a `nil` body it passes for
/// the wrong reason, for ever, while every rename silently unfiles the recording it renamed. So
/// the stream is read here, and every test that looks at a body asserts the body is non-empty
/// first.
private final class BodyRecordingProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: (@Sendable (URLRequest) -> (Int, Data))?
    nonisolated(unsafe) static var lastRequest: URLRequest?
    nonisolated(unsafe) static var lastBody: Data?
    /// How many requests actually left the client. A client that refuses to send must be shown to
    /// have sent nothing, not merely to have thrown.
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

    /// `httpBody` first because a future SDK may stop draining it; the stream is where it actually
    /// is today.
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

/// Renaming, deleting and filing — the three things that can change or destroy a recording.
final class CaptureEditingTests: XCTestCase {

    private let base = URL(string: "https://example.test")!
    private let folderId = "7f3f0b1a-2c4d-4e6f-8a9b-0c1d2e3f4a5b"

    private func makeSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [BodyRecordingProtocol.self]
        return URLSession(configuration: config)
    }

    private func client() -> MurmurAPIClient {
        MurmurAPIClient(baseURL: base, deviceKey: "mk_test", session: makeSession())
    }

    override func setUp() {
        super.setUp()
        BodyRecordingProtocol.reset()
    }

    override func tearDown() {
        BodyRecordingProtocol.reset()
        super.tearDown()
    }

    /// The bytes the client actually put on the wire, decoded as a JSON object.
    ///
    /// Fails rather than returns empty when there was no body, so "the key is absent" can never be
    /// satisfied by "there was nothing to look in".
    private func sentBody() throws -> [String: Any] {
        let data = try XCTUnwrap(BodyRecordingProtocol.lastBody, "no request body was captured")
        XCTAssertFalse(data.isEmpty, "the request body was empty")
        return try XCTUnwrap(
            JSONSerialization.jsonObject(with: data) as? [String: Any],
            "the request body was not a JSON object"
        )
    }

    // MARK: - The absent/null distinction
    //
    // `folderId` absent and `folderId: null` are different instructions to the server: absent
    // leaves the filing alone, null unfiles. They decode to the same Swift value, so nothing
    // downstream of the encoder can tell them apart — these assertions have to be about bytes.

    func testARenameDoesNotMentionFolderIdAtAll() throws {
        let update = try CaptureUpdate.rename(to: "Thermodynamics, week 4")
        let data = try JSONEncoder().encode(update)
        let json = try XCTUnwrap(String(data: data, encoding: .utf8))

        // Proved first, so the absence assertion below cannot pass against an empty encoding.
        XCTAssertTrue(json.contains("\"title\":\"Thermodynamics, week 4\""), json)

        // The assertion the whole type exists for. `Encodable` synthesis on an optional field
        // would emit `"folderId":null` here, which unfiles the recording being renamed.
        XCTAssertFalse(json.contains("folderId"), "a rename must not mention folderId: \(json)")

        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(Set(object.keys), ["title"])
    }

    func testUnfilingSendsAnExplicitNullRatherThanOmittingTheKey() throws {
        let data = try JSONEncoder().encode(CaptureUpdate.file(into: nil))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])

        // The other half of the distinction. Omitting the key here would make "take it out of its
        // folder" a request that changes nothing, and the server would answer 400 because the body
        // mentions neither field.
        XCTAssertEqual(Set(object.keys), ["folderId"])
        XCTAssertTrue(object["folderId"] is NSNull, "expected an explicit null, got \(object)")
    }

    func testFilingSendsTheFolderIdAndNoTitle() throws {
        let data = try JSONEncoder().encode(CaptureUpdate.file(into: folderId))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])

        XCTAssertEqual(object["folderId"] as? String, folderId)
        // The mirror of the rename case: moving a recording between folders must not be able to
        // rewrite its name, and `"title":null` would be a 400 rather than a no-op.
        XCTAssertEqual(Set(object.keys), ["folderId"])
    }

    func testAFilingChosenInTheSheetEncodesTheSameBytesAsTheOptionalForm() throws {
        // The bottom sheet hands back a `Filing` rather than a `String?`, so that "the user closed
        // the sheet without choosing" stays expressible. These two must be the same request, or
        // the sheet has quietly become a second wire format.
        let fromSheet = try JSONEncoder().encode(CaptureUpdate.file(.folder(folderId)))
        let fromOptional = try JSONEncoder().encode(CaptureUpdate.file(into: folderId))
        XCTAssertEqual(fromSheet, fromOptional)

        let unfiledFromSheet = try JSONEncoder().encode(CaptureUpdate.file(.unfiled))
        let unfiledFromOptional = try JSONEncoder().encode(CaptureUpdate.file(into: nil))
        XCTAssertEqual(unfiledFromSheet, unfiledFromOptional)

        // Stated positively too, so the equality above cannot pass by both sides being empty.
        let object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: unfiledFromSheet) as? [String: Any]
        )
        XCTAssertEqual(Set(object.keys), ["folderId"])
        XCTAssertTrue(object["folderId"] is NSNull, "expected an explicit null, got \(object)")
    }

    func testAFilingOfUnchangedIsRefusedRatherThanEncodedAsAnEmptyBody() {
        // `.unchanged` is what a dismissed sheet means. Encoded it would be `{}`, which the server
        // answers 400 to; refused here it is a case the call site has to handle.
        XCTAssertThrowsError(try CaptureUpdate.file(.unchanged)) { error in
            XCTAssertEqual(error as? CaptureEditError, .nothingToChange)
        }
    }

    func testRenamingAndFilingAtOnceSendsBothKeys() throws {
        let update = CaptureUpdate(title: "Week 4", filing: .folder(folderId))
        let data = try JSONEncoder().encode(update)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])

        XCTAssertEqual(Set(object.keys), ["title", "folderId"])
    }

    func testRenamingOverTheWireSendsNoFolderIdKey() async throws {
        BodyRecordingProtocol.handler = { _ in
            (200, #"{"id":"cap_1","title":"Week 4","folderId":null}"#.data(using: .utf8)!)
        }

        _ = try await client().updateCapture(id: "cap_1", try CaptureUpdate.rename(to: "Week 4"))

        // Repeated against the real request rather than only against the encoder, because the
        // encoder is not the only thing between a rename and the server: a call site could pass
        // the wrong `CaptureUpdate`, and `httpBody` being drained into `httpBodyStream` means a
        // careless version of this assertion inspects nothing at all. See `sentBody()`.
        let object = try sentBody()
        XCTAssertEqual(Set(object.keys), ["title"])
        XCTAssertEqual(object["title"] as? String, "Week 4")

        let request = try XCTUnwrap(BodyRecordingProtocol.lastRequest)
        XCTAssertEqual(request.httpMethod, "PATCH")
        XCTAssertEqual(request.url?.path, "/api/captures/cap_1")
        XCTAssertEqual(request.value(forHTTPHeaderField: "authorization"), "Bearer mk_test")
        XCTAssertEqual(request.value(forHTTPHeaderField: "content-type"), "application/json")
    }

    // MARK: - Refusing a change the server would refuse

    func testABlankTitleIsRefusedBeforeAnythingIsSent() async {
        BodyRecordingProtocol.handler = { _ in (200, Data()) }

        // Whitespace, not the empty string: a name typed and then deleted with the space left
        // behind is the case that actually happens, and `isEmpty` alone would let it through.
        XCTAssertThrowsError(try CaptureUpdate.rename(to: "   \n\t ")) { error in
            XCTAssertEqual(error as? CaptureEditError, .blankTitle)
        }
        XCTAssertThrowsError(try CaptureUpdate.rename(to: "")) { error in
            XCTAssertEqual(error as? CaptureEditError, .blankTitle)
        }

        // Driven through the client rather than stopping at the factory, so that "nothing was
        // sent" is a claim about the request path and not about two lines that were never going
        // to make a request. The first version of this test asserted `requestCount == 0` after
        // building a value and nothing else, which is true however broken the refusal is.
        do {
            _ = try await client().updateCapture(id: "cap_1", CaptureUpdate.rename(to: " "))
            XCTFail("expected a throw")
        } catch let error as CaptureEditError {
            XCTAssertEqual(error, .blankTitle)
        } catch {
            XCTFail("wrong error type: \(error)")
        }
        XCTAssertEqual(BodyRecordingProtocol.requestCount, 0)
    }

    func testARenameIsTrimmedTheSameWayTheServerTrimsIt() throws {
        let update = try CaptureUpdate.rename(to: "  Lecture 4  ")
        // Otherwise " Lecture 4 " and "Lecture 4" are two differently-sorting rows for one thing.
        XCTAssertEqual(update.title, "Lecture 4")
    }

    func testAnUpdateThatSaysNothingIsRefusedWithoutARequest() async {
        BodyRecordingProtocol.handler = { _ in (200, Data()) }
        let update = CaptureUpdate()
        XCTAssertFalse(update.changesSomething)

        do {
            _ = try await client().updateCapture(id: "cap_1", update)
            XCTFail("expected a throw")
        } catch let error as CaptureEditError {
            XCTAssertEqual(error, .nothingToChange)
        } catch {
            XCTFail("wrong error type: \(error)")
        }
        // The point of refusing here is to save the round trip, so a throw after sending would be
        // the wrong fix passing the wrong test.
        XCTAssertEqual(BodyRecordingProtocol.requestCount, 0)
    }

    func testABlankFolderNameIsRefusedBeforeAnythingIsSent() async {
        BodyRecordingProtocol.handler = { _ in (200, Data()) }
        do {
            _ = try await client().createFolder(name: "  ")
            XCTFail("expected a throw")
        } catch let error as CaptureEditError {
            XCTAssertEqual(error, .blankFolderName)
        } catch {
            XCTFail("wrong error type: \(error)")
        }
        XCTAssertEqual(BodyRecordingProtocol.requestCount, 0)
    }

    func testAnUnknownFolderIsSurfacedAsTheServerWordedIt() async {
        BodyRecordingProtocol.handler = { _ in
            (400, #"{"error":"unknown_folder","detail":"no folder has that id"}"#.data(using: .utf8)!)
        }
        do {
            _ = try await client().updateCapture(id: "cap_1", .file(into: folderId))
            XCTFail("expected a throw")
        } catch let error as APIError {
            // Its own error rather than a 404, so a phone whose folder list is one sync stale
            // learns which thing was missing instead of retrying the same request.
            XCTAssertEqual(error, .rejected("no folder has that id"))
            XCTAssertFalse(error.isRetryable)
        } catch {
            XCTFail("wrong error type: \(error)")
        }
    }

    // MARK: - Deleting a recording

    func testDeletingACaptureUsesDeleteAndReturnsTheConfirmedId() async throws {
        BodyRecordingProtocol.handler = { _ in
            (200, #"{"deleted":true,"id":"cap_1"}"#.data(using: .utf8)!)
        }

        let deleted = try await client().deleteCapture(id: "cap_1")

        XCTAssertEqual(deleted, "cap_1")
        let request = try XCTUnwrap(BodyRecordingProtocol.lastRequest)
        XCTAssertEqual(request.httpMethod, "DELETE")
        XCTAssertEqual(request.url?.path, "/api/captures/cap_1")
        XCTAssertEqual(request.value(forHTTPHeaderField: "authorization"), "Bearer mk_test")
    }

    func testDeletingSomethingThatIsNotThereIsNotReportedAsSuccess() async {
        BodyRecordingProtocol.handler = { _ in (404, #"{"error":"not_found"}"#.data(using: .utf8)!) }
        do {
            _ = try await client().deleteCapture(id: "gone")
            XCTFail("expected a throw")
        } catch let error as APIError {
            XCTAssertEqual(error, .rejected("not_found"))
            // Nothing may retry a delete on the caller's behalf. A 404 means the row is untouched,
            // which is the safe direction, and the user is the only one who gets to ask again.
            XCTAssertFalse(error.isRetryable)
        } catch {
            XCTFail("wrong error type: \(error)")
        }
    }

    func testAnUnauthorisedDeleteIsRefusedBeforeItCouldHaveDeletedAnything() async {
        BodyRecordingProtocol.handler = { _ in
            (401, #"{"error":"unauthorized","reason":"revoked"}"#.data(using: .utf8)!)
        }
        do {
            _ = try await client().deleteCapture(id: "cap_1")
            XCTFail("expected a throw")
        } catch let error as APIError {
            XCTAssertEqual(error, .unauthorized)
        } catch {
            XCTFail("wrong error type: \(error)")
        }
    }

    // MARK: - Which slice of the library to list

    func testEverythingSendsNoFolderParameterAtAll() async throws {
        BodyRecordingProtocol.handler = { _ in (200, #"{"items":[]}"#.data(using: .utf8)!) }

        _ = try await client().listCaptures()

        let url = try XCTUnwrap(BodyRecordingProtocol.lastRequest?.url)
        // Not `?folderId=`. An empty value is `400 invalid_folder_id`, so the natural
        // `"?folderId=\(id ?? "")"` would break the library's default view and nothing else.
        XCTAssertNil(url.query)
        XCTAssertEqual(url.path, "/api/captures")
    }

    func testTheUnfiledViewSendsTheReservedWord() async throws {
        BodyRecordingProtocol.handler = { _ in (200, #"{"items":[]}"#.data(using: .utf8)!) }

        _ = try await client().listCaptures(in: .unfiled)

        let url = try XCTUnwrap(BodyRecordingProtocol.lastRequest?.url)
        XCTAssertEqual(url.query, "folderId=none")
    }

    func testAFolderViewSendsTheFolderId() async throws {
        BodyRecordingProtocol.handler = { _ in (200, #"{"items":[]}"#.data(using: .utf8)!) }

        _ = try await client().listCaptures(in: .folder(folderId))

        let url = try XCTUnwrap(BodyRecordingProtocol.lastRequest?.url)
        XCTAssertEqual(url.query, "folderId=\(folderId)")
    }

    func testTheThreeViewsAreThreeDifferentRequests() {
        // Stated as a property of the type, because the two that are easiest to conflate —
        // "everything" and "the unfiled ones" — differ only by whether a parameter exists.
        XCTAssertNil(FolderFilter.all.queryValue)
        XCTAssertEqual(FolderFilter.unfiled.queryValue, "none")
        XCTAssertEqual(FolderFilter.folder(folderId).queryValue, folderId)
        XCTAssertNil(FolderFilter.unfiled.folderId)
        XCTAssertEqual(FolderFilter.folder(folderId).folderId, folderId)
    }

    func testAnEmptyFolderAnswersWithNoItemsRatherThanAnError() async throws {
        // The server's documented behaviour for an id no folder has, and the reason the library
        // does not have to reconcile its folder list before it can list captures.
        BodyRecordingProtocol.handler = { _ in (200, #"{"items":[]}"#.data(using: .utf8)!) }

        let items = try await client().listCaptures(in: .folder(folderId))
        XCTAssertTrue(items.isEmpty)
    }

    // MARK: - Which folder a capture is in

    func testAListedCaptureCarriesItsFolder() async throws {
        let body = #"""
        {"items":[
          {"id":"cap_1","type":"lecture","title":"Organic Chemistry","startedAt":"2026-08-18T09:00:00.000Z",
           "durationSeconds":5400,"status":"ready","hasNotes":true,
           "folderId":"7f3f0b1a-2c4d-4e6f-8a9b-0c1d2e3f4a5b"},
          {"id":"cap_2","type":"lecture","title":"Unfiled one","startedAt":"2026-08-17T09:00:00.000Z",
           "durationSeconds":600,"status":"ready","hasNotes":false,"folderId":null}
        ]}
        """#.data(using: .utf8)!
        BodyRecordingProtocol.handler = { _ in (200, body) }

        let items = try await client().listCaptures()

        XCTAssertEqual(items.first?.folderId, folderId)
        XCTAssertNil(items.last?.folderId)
    }

    func testACaptureFromAServerWithoutFoldersReadsAsUnfiledNotAsAFailure() async throws {
        // No `folderId` key at all, which is what every deployment before this feature sends. An
        // old app meeting a new server and a new app meeting an old one are both ordinary; a
        // decode error here would empty the library rather than lose one field.
        let body = #"""
        {"items":[
          {"id":"cap_1","type":"lecture","title":"Organic Chemistry","startedAt":"2026-08-18T09:00:00.000Z",
           "durationSeconds":5400,"status":"ready","hasNotes":true}
        ]}
        """#.data(using: .utf8)!
        BodyRecordingProtocol.handler = { _ in (200, body) }

        let items = try await client().listCaptures()

        XCTAssertEqual(items.count, 1)
        XCTAssertNil(items.first?.folderId)
    }

    func testAFetchedCaptureCarriesItsFolderToo() async throws {
        let body = #"""
        {"id":"cap_1","type":"lecture","title":"Organic Chemistry","startedAt":"2026-08-18T09:00:00.000Z",
         "durationSeconds":5400,"status":"ready","hasNotes":false,
         "folderId":"7f3f0b1a-2c4d-4e6f-8a9b-0c1d2e3f4a5b",
         "transcript":null,"bookmarks":[],"notes":[]}
        """#.data(using: .utf8)!
        BodyRecordingProtocol.handler = { _ in (200, body) }

        let detail = try await client().fetchCapture(id: "cap_1")
        XCTAssertEqual(detail.folderId, folderId)
    }

    func testTheResponseToAChangeCarriesTheNewTitleAndFiling() async throws {
        BodyRecordingProtocol.handler = { _ in
            (200, #"{"id":"cap_1","title":"Week 4","folderId":"7f3f0b1a-2c4d-4e6f-8a9b-0c1d2e3f4a5b"}"#
                .data(using: .utf8)!)
        }

        let edited = try await client().updateCapture(id: "cap_1", .file(into: folderId))

        XCTAssertEqual(edited.id, "cap_1")
        XCTAssertEqual(edited.title, "Week 4")
        XCTAssertEqual(edited.folderId, folderId)
    }

    // MARK: - Folders

    private var folderListBody: Data {
        #"""
        {"items":[
          {"id":"7f3f0b1a-2c4d-4e6f-8a9b-0c1d2e3f4a5b","name":"Organic Chemistry","captureCount":12,
           "createdAt":"2026-09-01T09:00:00.000Z","updatedAt":"2026-09-02T09:00:00.000Z"},
          {"id":"8a4a1c2b-3d5e-4f7a-9b0c-1d2e3f4a5b6c","name":"Week 3","captureCount":0,
           "createdAt":"2026-09-03T09:00:00.000Z","updatedAt":"2026-09-03T09:00:00.000Z"},
          {"id":"9b5b2d3c-4e6f-4a8b-ac1d-2e3f4a5b6c7d","name":"Week 3","captureCount":2,
           "createdAt":"2026-09-04T09:00:00.000Z","updatedAt":"2026-09-04T09:00:00.000Z"}
        ]}
        """#.data(using: .utf8)!
    }

    func testListingFoldersCarriesTheCountEachOneHolds() async throws {
        BodyRecordingProtocol.handler = { [folderListBody] _ in (200, folderListBody) }

        let folders = try await client().listFolders()

        XCTAssertEqual(folders.count, 3)
        XCTAssertEqual(folders.first?.name, "Organic Chemistry")
        XCTAssertEqual(folders.first?.captureCount, 12)
        // An empty folder is zero, not one. The backend counts `captures.id` rather than `*`
        // precisely so a left join cannot report an empty folder as holding one recording, and
        // this is the client-side statement of the same thing — the count is what the warning
        // before deleting a folder is built on.
        XCTAssertEqual(folders[1].captureCount, 0)
        XCTAssertEqual(BodyRecordingProtocol.lastRequest?.url?.path, "/api/folders")
        XCTAssertEqual(BodyRecordingProtocol.lastRequest?.httpMethod, "GET")
    }

    func testTwoFoldersMayShareANameAndStayTwoFolders() async throws {
        BodyRecordingProtocol.handler = { [folderListBody] _ in (200, folderListBody) }

        let folders = try await client().listFolders()
        let weekThrees = folders.filter { $0.name == "Week 3" }

        // Duplicate names are allowed on purpose. Anything here that deduplicated by name would
        // hide a folder the user made and file the next recording somewhere they did not choose.
        XCTAssertEqual(weekThrees.count, 2)
        XCTAssertNotEqual(weekThrees.first?.id, weekThrees.last?.id)
    }

    func testAFoldersTimestampsDecodeWithTheRestOfTheApi() async throws {
        BodyRecordingProtocol.handler = { [folderListBody] _ in (200, folderListBody) }

        let folders = try await client().listFolders()
        let created = try XCTUnwrap(folders.first?.createdAt)

        // Through `CapturePayload.decoder`, so folders share one date strategy with captures
        // rather than quietly needing a second one.
        XCTAssertEqual(created, Date(timeIntervalSince1970: 1_788_253_200))  // 2026-09-01T09:00Z
    }

    func testCreatingAFolderPostsATrimmedName() async throws {
        let created = #"""
        {"id":"7f3f0b1a-2c4d-4e6f-8a9b-0c1d2e3f4a5b","name":"Week 4","captureCount":0,
         "createdAt":"2026-09-05T09:00:00.000Z","updatedAt":"2026-09-05T09:00:00.000Z"}
        """#.data(using: .utf8)!
        BodyRecordingProtocol.handler = { _ in (201, created) }

        let folder = try await client().createFolder(name: "  Week 4 ")

        XCTAssertEqual(folder.name, "Week 4")
        XCTAssertEqual(folder.captureCount, 0)
        let object = try sentBody()
        XCTAssertEqual(object["name"] as? String, "Week 4")
        XCTAssertEqual(BodyRecordingProtocol.lastRequest?.httpMethod, "POST")
        XCTAssertEqual(BodyRecordingProtocol.lastRequest?.url?.path, "/api/folders")
    }

    func testRenamingAFolderPatchesThatFolderOnly() async throws {
        let renamed = #"""
        {"id":"7f3f0b1a-2c4d-4e6f-8a9b-0c1d2e3f4a5b","name":"Organic Chem","captureCount":12,
         "createdAt":"2026-09-01T09:00:00.000Z","updatedAt":"2026-09-06T09:00:00.000Z"}
        """#.data(using: .utf8)!
        BodyRecordingProtocol.handler = { _ in (200, renamed) }

        let folder = try await client().renameFolder(id: folderId, name: "Organic Chem")

        XCTAssertEqual(folder.name, "Organic Chem")
        // The recordings in it are untouched — the count comes back unchanged because the name
        // lives on the folder row alone and nothing filed there was rewritten.
        XCTAssertEqual(folder.captureCount, 12)
        XCTAssertEqual(BodyRecordingProtocol.lastRequest?.httpMethod, "PATCH")
        XCTAssertEqual(BodyRecordingProtocol.lastRequest?.url?.path, "/api/folders/\(folderId)")
    }

    func testDeletingAFolderReportsHowManyRecordingsSurvivedIt() async throws {
        let body = #"{"deleted":true,"id":"7f3f0b1a-2c4d-4e6f-8a9b-0c1d2e3f4a5b","unfiled":12}"#
            .data(using: .utf8)!
        BodyRecordingProtocol.handler = { _ in (200, body) }

        let result = try await client().deleteFolder(id: folderId)

        // Twelve recordings moved to Unfiled. Not twelve recordings deleted — this is the one
        // endpoint whose obvious reading is the opposite of what it does, and `unfiled` is named
        // for where they went so that nothing downstream can render it as a body count.
        XCTAssertEqual(result.unfiled, 12)
        XCTAssertEqual(result.id, folderId)
        XCTAssertEqual(BodyRecordingProtocol.lastRequest?.httpMethod, "DELETE")
    }

    // MARK: - How long the phone waits on any of this
    //
    // All eight editing routes are fast: one indexed statement, no model anywhere. The bound that
    // matters is the upper one — handing an editing call `queueDrain` would put five and a half
    // minutes of patience behind a button somebody is standing over.

    func testEditingACaptureUsesTheStandardTimeoutAndNotTheQueueDrainOne() async throws {
        BodyRecordingProtocol.handler = { _ in
            (200, #"{"id":"cap_1","title":"Week 4","folderId":null}"#.data(using: .utf8)!)
        }

        _ = try await client().updateCapture(id: "cap_1", try CaptureUpdate.rename(to: "Week 4"))

        let request = try XCTUnwrap(BodyRecordingProtocol.lastRequest)
        XCTAssertEqual(request.timeoutInterval, MurmurAPITimeouts.default.standard)
        XCTAssertLessThan(request.timeoutInterval, MurmurAPITimeouts.default.queueDrain)
    }

    func testDeletingACaptureUsesTheStandardTimeout() async throws {
        BodyRecordingProtocol.handler = { _ in
            (200, #"{"deleted":true,"id":"cap_1"}"#.data(using: .utf8)!)
        }

        _ = try await client().deleteCapture(id: "cap_1")

        let request = try XCTUnwrap(BodyRecordingProtocol.lastRequest)
        // A cascade across four tables is still four indexed statements in one transaction, and
        // nowhere near a transcript's worth of bytes — so not `capturePayload` either.
        XCTAssertEqual(request.timeoutInterval, MurmurAPITimeouts.default.standard)
        XCTAssertLessThan(request.timeoutInterval, MurmurAPITimeouts.default.capturePayload)
    }

    func testEveryFolderCallUsesTheStandardTimeout() async throws {
        let folderBody = #"""
        {"id":"7f3f0b1a-2c4d-4e6f-8a9b-0c1d2e3f4a5b","name":"Week 4","captureCount":0,
         "createdAt":"2026-09-05T09:00:00.000Z","updatedAt":"2026-09-05T09:00:00.000Z"}
        """#.data(using: .utf8)!

        let deletedBody = #"{"deleted":true,"id":"7f3f0b1a-2c4d-4e6f-8a9b-0c1d2e3f4a5b","unfiled":0}"#
            .data(using: .utf8)!
        BodyRecordingProtocol.handler = { [folderListBody] request in
            switch request.httpMethod {
            case "GET": return (200, folderListBody)
            case "DELETE": return (200, deletedBody)
            default: return (200, folderBody)
            }
        }
        let client = self.client()

        _ = try await client.listFolders()
        XCTAssertEqual(
            BodyRecordingProtocol.lastRequest?.timeoutInterval, MurmurAPITimeouts.default.standard
        )
        _ = try await client.createFolder(name: "Week 4")
        XCTAssertEqual(
            BodyRecordingProtocol.lastRequest?.timeoutInterval, MurmurAPITimeouts.default.standard
        )
        _ = try await client.renameFolder(id: folderId, name: "Week 4")
        XCTAssertEqual(
            BodyRecordingProtocol.lastRequest?.timeoutInterval, MurmurAPITimeouts.default.standard
        )
        _ = try await client.deleteFolder(id: folderId)
        XCTAssertEqual(
            BodyRecordingProtocol.lastRequest?.timeoutInterval, MurmurAPITimeouts.default.standard
        )
        XCTAssertEqual(BodyRecordingProtocol.requestCount, 4)
    }
}
