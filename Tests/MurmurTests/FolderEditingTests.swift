import XCTest
@testable import MurmurKit

/// Intercepts requests *and keeps their bodies*.
///
/// A copy of the one in `CaptureEditingTests`, and copied rather than shared for the reason stated
/// there: `URLProtocol` is handed a request whose `httpBody` has already been drained into
/// `httpBodyStream`, so `lastRequest?.httpBody` is nil for every request that had one. The single
/// most important assertion in this file is "a rename does not mention `tint`", and written against
/// a nil body it passes for the wrong reason, for ever, while every rename silently resets the
/// colour. So the stream is read here, and every test that looks at a body proves the body was
/// non-empty first.
///
/// (Both are `private`, so the two files each get their own. Hoisting it into a shared fixture
/// would be tidier and would put the trap one file away from the assertions that exist because of
/// it.)
private final class FolderBodyProtocol: URLProtocol, @unchecked Sendable {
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

// MARK: - The wrong implementations, kept so the assertions can be shown to fail
//
// **A correction, measured rather than assumed.** The received wisdom about this trap — written
// into `CaptureUpdate`'s own documentation and repeated when this task was set — is that Swift's
// synthesised `Encodable` turns an optional field into a JSON `null`. It does not. Synthesis emits
// `encodeIfPresent` for every `Optional` stored property, so `SynthesisedFolderUpdate` below
// produces `{"name":"Physics"}` and is, on this one point, *safe*.
//
// That was found by running it, and it matters in both directions. It means a discrimination proof
// built on synthesis proves nothing — the first version of this file asserted exactly that and the
// assertion failed, which is how the claim came to be checked. And it means the real hazard is a
// different pair of shapes, both of which are live in this codebase's history:
//
//  * `container.encode(optional, forKey:)` — `encode` where `encodeIfPresent` was meant. `Optional`
//    is itself `Encodable` and its conformance calls `encodeNil`, so this writes a null. One
//    character, no warning. `CaptureUpdate` calls this out and it is the accurate half of its note.
//  * `JSONEncoder().encode(["name": name, "tint": tint])` — a dictionary literal, which is what
//    `MurmurAPIClient.sendFolderName` actually did before this change (`["name": trimmed]`). Adding
//    a colour to that line makes the value type `String?` and every absent tint a null.
//
// Both are reproduced below and both are put through the identical check the real encoder is put
// through. `String?` rather than `FolderTint?` in all three because `FolderTint` deliberately is not
// `Encodable`; the trap is about what an `Optional` does to the *key*, which is the same whatever
// it wraps.

/// The shape everybody assumes is the bug. It is not — see above. Kept, and asserted against, so
/// that the correction is checked rather than remembered.
private struct SynthesisedFolderUpdate: Encodable {
    var name: String?
    var tint: String?
}

/// `encode` where `encodeIfPresent` was meant. **This one really does write a null.**
private struct SlippedFolderUpdate: Encodable {
    let name: String?
    let tint: String?

    enum CodingKeys: String, CodingKey { case name, tint }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(name, forKey: .name)
        try container.encode(tint, forKey: .tint)
    }
}

/// Renaming, recolouring, making and deleting folders.
final class FolderEditingTests: XCTestCase {

    private let base = URL(string: "https://example.test")!
    private let folderId = "7f3f0b1a-2c4d-4e6f-8a9b-0c1d2e3f4a5b"

    private func makeSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FolderBodyProtocol.self]
        return URLSession(configuration: config)
    }

    private func client() -> MurmurAPIClient {
        MurmurAPIClient(baseURL: base, deviceKey: "mk_test", session: makeSession())
    }

    override func setUp() {
        super.setUp()
        FolderBodyProtocol.reset()
    }

    override func tearDown() {
        FolderBodyProtocol.reset()
        super.tearDown()
    }

    /// The bytes the client actually put on the wire, decoded as a JSON object.
    ///
    /// Fails rather than returns empty when there was no body, so "the key is absent" can never be
    /// satisfied by "there was nothing to look in".
    private func sentBody() throws -> [String: Any] {
        let data = try XCTUnwrap(FolderBodyProtocol.lastBody, "no request body was captured")
        XCTAssertFalse(data.isEmpty, "the request body was empty")
        return try XCTUnwrap(
            JSONSerialization.jsonObject(with: data) as? [String: Any],
            "the request body was not a JSON object"
        )
    }

    private func keys(of update: FolderUpdate) throws -> Set<String> {
        let data = try JSONEncoder().encode(update)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        return Set(object.keys)
    }

    private func object(_ value: some Encodable) throws -> [String: Any] {
        let data = try JSONEncoder().encode(value)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    // MARK: - The absent/null distinction
    //
    // `tint` absent and `tint: null` are different instructions to the server: absent leaves the
    // colour where it is, null returns the folder to the derived one. They decode to the same Swift
    // value, so nothing downstream of the encoder can tell them apart — these assertions have to be
    // about bytes.

    func testARenameDoesNotMentionTintAtAll() throws {
        let update = try FolderUpdate.rename(to: "Organic Chemistry")
        let data = try JSONEncoder().encode(update)
        let json = try XCTUnwrap(String(data: data, encoding: .utf8))

        // Proved first, so the absence assertion below cannot pass against an empty encoding.
        XCTAssertTrue(json.contains("\"name\":\"Organic Chemistry\""), json)

        // The assertion this whole type exists for. `Encodable` synthesis on an optional field
        // emits `"tint":null` here, which resets a colour the user chose.
        XCTAssertFalse(json.contains("tint"), "a rename must not mention tint: \(json)")
        XCTAssertEqual(try keys(of: update), ["name"])
    }

    /// **The discrimination proof for the test above**, and the most important test in this file.
    ///
    /// Two implementations that get this wrong are encoded here and put through the *identical*
    /// check the real one is put through. Both must fail it. If either ever passes,
    /// `testARenameDoesNotMentionTintAtAll` is no longer discriminating and `FolderUpdate`'s
    /// hand-written encoder could be deleted without a single test going red.
    func testTheAbsenceCheckRejectsTheImplementationsThatWriteANull() throws {
        // 1. `encode` where `encodeIfPresent` was meant. One character.
        let slipped = SlippedFolderUpdate(name: "Organic Chemistry", tint: nil)
        let slippedObject = try object(slipped)
        XCTAssertEqual(
            Set(slippedObject.keys), ["name", "tint"],
            "the fixture is supposed to be the bug, and it is not producing it any more"
        )
        XCTAssertTrue(slippedObject["tint"] is NSNull)
        XCTAssertTrue(
            try XCTUnwrap(String(data: JSONEncoder().encode(slipped), encoding: .utf8))
                .contains("tint"),
            "the substring form of the check has stopped discriminating"
        )

        // 2. The dictionary literal, which is the shape this very client used to send a folder
        // name with. `["name": name, "tint": tint]` types as `[String: String?]`.
        let dictionary: [String: String?] = ["name": "Organic Chemistry", "tint": nil]
        let fromDictionary = try object(dictionary)
        XCTAssertEqual(Set(fromDictionary.keys), ["name", "tint"])
        XCTAssertTrue(fromDictionary["tint"] is NSNull)

        // And the real thing, judged by exactly the same standard, must not.
        XCTAssertEqual(try keys(of: FolderUpdate.rename(to: "Organic Chemistry")), ["name"])
    }

    /// **The correction, pinned.** Synthesised `Encodable` emits `encodeIfPresent` for an
    /// `Optional` stored property, so it *omits* the key rather than writing a null — which is the
    /// opposite of what this trap is usually described as.
    ///
    /// Asserted rather than left as a comment because it is load-bearing in an unobvious way: it is
    /// the reason `FolderCreation` below is allowed to hold a plain `FolderTint?`, and the reason
    /// the discrimination proof above had to be rebuilt around two other shapes. If a future Swift
    /// changes this, that reasoning needs revisiting and this is what will say so.
    func testSynthesisedEncodingOmitsRatherThanNullsAnOptional() throws {
        let synthesised = SynthesisedFolderUpdate(name: "Organic Chemistry", tint: nil)
        XCTAssertEqual(
            Set(try object(synthesised).keys), ["name"],
            """
            synthesised Encodable now writes a null for an absent optional. `FolderCreation` \
            holds one, and the reasoning about why that is safe needs revisiting.
            """
        )
    }

    func testGoingBackToAutomaticSendsAnExplicitNullRatherThanOmittingTheKey() throws {
        let update = try FolderUpdate.recolour(.derived)
        let object = try self.object(update)

        // The other half of the distinction. Omitting the key here would make "go back to the
        // derived colour" a request that changes nothing, and the server would answer 400 because
        // the body mentions neither field — leaving the user no way to undo a colour they picked.
        XCTAssertEqual(Set(object.keys), ["tint"])
        XCTAssertTrue(object["tint"] is NSNull, "expected an explicit null, got \(object)")
    }

    /// The two "no colour here" values are two different requests, byte for byte. Stated directly,
    /// because every other test in this section could pass while these two encoded the same.
    func testUnchangedAndDerivedAreNotTheSameRequest() throws {
        let unchanged = try JSONEncoder().encode(FolderUpdate(name: "Week 4", tinting: .unchanged))
        let derived = try JSONEncoder().encode(FolderUpdate(name: "Week 4", tinting: .derived))

        XCTAssertNotEqual(unchanged, derived)
        XCTAssertEqual(Set(try object(FolderUpdate(name: "Week 4", tinting: .unchanged)).keys), ["name"])
        XCTAssertEqual(
            Set(try object(FolderUpdate(name: "Week 4", tinting: .derived)).keys), ["name", "tint"]
        )
    }

    func testChoosingAColourSendsItsNameAndNoFolderName() throws {
        let object = try self.object(try FolderUpdate.recolour(.tint(.rose)))

        XCTAssertEqual(object["tint"] as? String, "rose")
        // The mirror of the rename case: recolouring a folder must not be able to rewrite what it
        // is called, and `"name":null` would be a 400 rather than a no-op.
        XCTAssertEqual(Set(object.keys), ["tint"])
    }

    func testEditingBothSendsBothKeys() throws {
        let object = try self.object(try FolderUpdate.edit(name: "Week 4", tinting: .tint(.slate)))

        XCTAssertEqual(Set(object.keys), ["name", "tint"])
        XCTAssertEqual(object["name"] as? String, "Week 4")
        XCTAssertEqual(object["tint"] as? String, "slate")
    }

    func testEditingWithAnUntouchedColourIsJustARename() throws {
        // What the edit sheet sends when the user typed a new name and did not go near the picker.
        XCTAssertEqual(try keys(of: FolderUpdate.edit(name: "Week 4", tinting: .unchanged)), ["name"])
    }

    func testARenameOverTheWireCarriesNoTintKey() async throws {
        FolderBodyProtocol.handler = { [renamedBody] _ in (200, renamedBody) }

        _ = try await client().renameFolder(id: folderId, name: "Organic Chem")

        // Repeated against the real request rather than only against the encoder, because the
        // encoder is not the only thing between a rename and the server: a call site could pass the
        // wrong `FolderUpdate`, and `httpBody` being drained into `httpBodyStream` means a careless
        // version of this assertion inspects nothing at all. See `sentBody()`.
        let object = try sentBody()
        XCTAssertEqual(Set(object.keys), ["name"])
        XCTAssertEqual(object["name"] as? String, "Organic Chem")

        let request = try XCTUnwrap(FolderBodyProtocol.lastRequest)
        XCTAssertEqual(request.httpMethod, "PATCH")
        XCTAssertEqual(request.url?.path, "/api/folders/\(folderId)")
        XCTAssertEqual(request.value(forHTTPHeaderField: "authorization"), "Bearer mk_test")
        XCTAssertEqual(request.value(forHTTPHeaderField: "content-type"), "application/json")
    }

    func testARecolourOverTheWireCarriesNoNameKey() async throws {
        FolderBodyProtocol.handler = { [renamedBody] _ in (200, renamedBody) }

        _ = try await client().updateFolder(id: folderId, try .recolour(.tint(.moss)))

        let object = try sentBody()
        XCTAssertEqual(Set(object.keys), ["tint"])
        XCTAssertEqual(object["tint"] as? String, "moss")
    }

    func testGoingBackToAutomaticOverTheWireSendsANull() async throws {
        FolderBodyProtocol.handler = { [renamedBody] _ in (200, renamedBody) }

        _ = try await client().updateFolder(id: folderId, try .recolour(.derived))

        let object = try sentBody()
        XCTAssertEqual(Set(object.keys), ["tint"])
        XCTAssertTrue(object["tint"] is NSNull, "expected an explicit null, got \(object)")
    }

    // MARK: - Refusing what the server would refuse

    func testAnUpdateThatSaysNothingIsRefusedWithoutARequest() async {
        FolderBodyProtocol.handler = { _ in (200, Data()) }
        let update = FolderUpdate()
        XCTAssertFalse(update.changesSomething)

        do {
            _ = try await client().updateFolder(id: folderId, update)
            XCTFail("expected a throw")
        } catch let error as CaptureEditError {
            XCTAssertEqual(error, .nothingToChange)
        } catch {
            XCTFail("wrong error type: \(error)")
        }
        // The point of refusing here is to save the round trip, so a throw after sending would be
        // the wrong fix passing the wrong test.
        XCTAssertEqual(FolderBodyProtocol.requestCount, 0)
    }

    /// "Go back to the derived colour" is an edit, not an empty body. Treating it as nothing would
    /// leave the user unable to undo a colour they had chosen.
    func testGoingBackToAutomaticCountsAsAChange() {
        XCTAssertTrue(FolderUpdate(tinting: .derived).changesSomething)
        XCTAssertFalse(FolderUpdate(tinting: .unchanged).changesSomething)
    }

    func testARecolourOfUnchangedIsRefusedRatherThanEncodedAsAnEmptyBody() {
        XCTAssertThrowsError(try FolderUpdate.recolour(.unchanged)) { error in
            XCTAssertEqual(error as? CaptureEditError, .nothingToChange)
        }
    }

    func testABlankFolderNameIsRefusedBeforeAnythingIsSent() async {
        FolderBodyProtocol.handler = { _ in (200, Data()) }

        // Whitespace, not the empty string: a name typed and then deleted with the space left
        // behind is the case that actually happens, and `isEmpty` alone would let it through.
        XCTAssertThrowsError(try FolderUpdate.rename(to: "   \n\t ")) { error in
            XCTAssertEqual(error as? CaptureEditError, .blankFolderName)
        }
        XCTAssertThrowsError(try FolderUpdate.edit(name: "", tinting: .tint(.sage))) { error in
            XCTAssertEqual(error as? CaptureEditError, .blankFolderName)
        }

        do {
            _ = try await client().renameFolder(id: folderId, name: " ")
            XCTFail("expected a throw")
        } catch let error as CaptureEditError {
            XCTAssertEqual(error, .blankFolderName)
        } catch {
            XCTFail("wrong error type: \(error)")
        }
        XCTAssertEqual(FolderBodyProtocol.requestCount, 0)
    }

    func testAFolderNameIsTrimmedTheSameWayTheServerTrimsIt() throws {
        XCTAssertEqual(try FolderUpdate.rename(to: "  Week 4  ").name, "Week 4")
        XCTAssertEqual(try FolderUpdate.edit(name: " Week 4 ", tinting: .derived).name, "Week 4")
        XCTAssertEqual(try FolderCreation(name: "  Week 4 ").name, "Week 4")
    }

    // MARK: - `none` is not a colour a folder may wear

    /// `FolderTint.none` is the unfiled neutral. The Postgres enum has no such member, so the
    /// server answers `400 invalid_payload`; refused here, the request cannot be built at all.
    func testTheUnfiledNeutralIsNotSettable() {
        XCTAssertThrowsError(try FolderUpdate.recolour(.tint(.none))) { error in
            XCTAssertEqual(error as? CaptureEditError, .unassignableTint)
        }
        XCTAssertThrowsError(try FolderUpdate.edit(name: "Week 4", tinting: .tint(.none))) { error in
            XCTAssertEqual(error as? CaptureEditError, .unassignableTint)
        }
        XCTAssertThrowsError(try FolderCreation(name: "Week 4", tint: FolderTint.none)) { error in
            XCTAssertEqual(error as? CaptureEditError, .unassignableTint)
        }
    }

    /// The backstop. `Tinting.tint(_:)` is a public case, so nothing stops a call site building
    /// `.tint(.none)` directly and handing it to the memberwise initialiser, which does not throw.
    /// The encoder is where that has to die, or the string "none" reaches the wire.
    func testAnUnassignableTintCannotBeEncodedEvenWhenBuiltByHand() {
        let built = FolderUpdate(name: "Week 4", tinting: .tint(.none))
        XCTAssertThrowsError(try JSONEncoder().encode(built)) { error in
            // `JSONEncoder` wraps nothing here — the error propagates out of `encode(to:)` as
            // thrown. Unwrapped rather than pattern-matched on `EncodingError`, because if this
            // ever becomes a wrapped error the test should say so rather than pass on a `default`.
            XCTAssertEqual(error as? CaptureEditError, .unassignableTint)
        }
    }

    /// The proof that the test above is about `none` and not about tints in general.
    func testTheOtherSixEncodeFine() throws {
        for tint in FolderTint.assignable {
            let object = try self.object(try FolderUpdate.recolour(.tint(tint)))
            XCTAssertEqual(object["tint"] as? String, tint.rawValue)
        }
        XCTAssertEqual(FolderTint.assignable.count, 6)
    }

    // MARK: - Making a folder
    //
    // On a create, absent `tint` and `tint: null` genuinely *are* the same request — there is no
    // existing colour for absence to preserve — which is why `FolderCreation` may hold an optional
    // where `FolderUpdate` may not.

    func testCreatingAFolderWithoutAColourSendsNoTintKey() async throws {
        FolderBodyProtocol.handler = { [createdBody] _ in (201, createdBody) }

        let folder = try await client().createFolder(name: "  Week 4 ")

        XCTAssertEqual(folder.name, "Week 4")
        let object = try sentBody()
        // Omitted rather than nulled, so a deployment older than colours sees exactly the body it
        // has always seen.
        XCTAssertEqual(Set(object.keys), ["name"])
        XCTAssertEqual(object["name"] as? String, "Week 4")
        XCTAssertEqual(FolderBodyProtocol.lastRequest?.httpMethod, "POST")
        XCTAssertEqual(FolderBodyProtocol.lastRequest?.url?.path, "/api/folders")
    }

    func testCreatingAFolderWithAColourSendsIt() async throws {
        FolderBodyProtocol.handler = { [createdBody] _ in (201, createdBody) }

        _ = try await client().createFolder(name: "Week 4", tint: .clay)

        let object = try sentBody()
        XCTAssertEqual(Set(object.keys), ["name", "tint"])
        XCTAssertEqual(object["tint"] as? String, "clay")
    }

    // MARK: - Reading a folder's colour back

    func testAChosenTintIsHonouredVerbatim() async throws {
        FolderBodyProtocol.handler = { [listBody] _ in (200, listBody) }

        let folders = try await client().listFolders()

        let coloured = try XCTUnwrap(folders.first { $0.name == "Organic Chemistry" })
        XCTAssertEqual(coloured.tint, .rose)
        XCTAssertEqual(coloured.displayTint, .rose)
        XCTAssertTrue(coloured.hasChosenTint)
        // And it is not merely what the derivation would have said anyway, or this test would pass
        // against an implementation that ignored the field entirely.
        XCTAssertNotEqual(FolderTint.derived(from: coloured.id), .rose)
    }

    func testANullTintMeansDeriveIt() async throws {
        FolderBodyProtocol.handler = { [listBody] _ in (200, listBody) }

        let folders = try await client().listFolders()

        let plain = try XCTUnwrap(folders.first { $0.name == "Week 3" })
        XCTAssertNil(plain.tint)
        XCTAssertFalse(plain.hasChosenTint)
        XCTAssertEqual(plain.displayTint, FolderTint.derived(from: plain.id))
    }

    /// A deployment older than this feature sends no `tint` key at all. An old app meeting a new
    /// server and a new app meeting an old one are both ordinary; a decode error here would empty
    /// the folder list rather than lose one field.
    func testAFolderFromAServerWithoutColoursDerivesRatherThanFailing() async throws {
        let body = #"""
        {"items":[
          {"id":"7f3f0b1a-2c4d-4e6f-8a9b-0c1d2e3f4a5b","name":"Physics","captureCount":3,
           "createdAt":"2026-09-01T09:00:00.000Z","updatedAt":"2026-09-02T09:00:00.000Z"}
        ]}
        """#.data(using: .utf8)!
        FolderBodyProtocol.handler = { _ in (200, body) }

        let folders = try await client().listFolders()

        XCTAssertEqual(folders.count, 1)
        XCTAssertNil(folders.first?.tint)
        XCTAssertEqual(folders.first?.displayTint, FolderTint.derived(from: folderId))
    }

    /// A tint this build has never heard of — a seventh colour added to the backend after this app
    /// shipped. One unknown colour must cost a colour, not the folder list: an empty folder list
    /// takes the chip row and the move sheet with it and leaves the user unable to file anything.
    func testAnUnknownTintDoesNotEmptyTheFolderList() async throws {
        let body = #"""
        {"items":[
          {"id":"7f3f0b1a-2c4d-4e6f-8a9b-0c1d2e3f4a5b","name":"Physics","tint":"aubergine",
           "captureCount":3,"createdAt":"2026-09-01T09:00:00.000Z",
           "updatedAt":"2026-09-02T09:00:00.000Z"},
          {"id":"8a4a1c2b-3d5e-4f7a-9b0c-1d2e3f4a5b6c","name":"Week 3","tint":"sage",
           "captureCount":0,"createdAt":"2026-09-03T09:00:00.000Z",
           "updatedAt":"2026-09-03T09:00:00.000Z"}
        ]}
        """#.data(using: .utf8)!
        FolderBodyProtocol.handler = { _ in (200, body) }

        let folders = try await client().listFolders()

        XCTAssertEqual(folders.count, 2, "one unreadable colour lost the whole list")
        XCTAssertNil(folders.first?.tint)
        XCTAssertEqual(folders.first?.displayTint, FolderTint.derived(from: folderId))
        // The folder beside it is untouched, so this is leniency about one field rather than about
        // the response.
        XCTAssertEqual(folders.last?.tint, .sage)
    }

    /// `none` is the unfiled neutral. The server cannot send it — the column refuses it — but if it
    /// ever did, honouring it would draw a real folder in a colour that means "no folder" and
    /// measures 1.57:1 against the ground: an invisible swatch and a card that lies.
    func testATintOfNoneFromTheServerIsNotHonoured() throws {
        let body = #"""
        {"id":"7f3f0b1a-2c4d-4e6f-8a9b-0c1d2e3f4a5b","name":"Physics","tint":"none",
         "captureCount":3,"createdAt":"2026-09-01T09:00:00.000Z",
         "updatedAt":"2026-09-02T09:00:00.000Z"}
        """#.data(using: .utf8)!

        let folder = try CapturePayload.decoder.decode(Folder.self, from: body)

        XCTAssertNil(folder.tint)
        XCTAssertNotEqual(folder.displayTint, FolderTint.none)
    }

    /// The property the whole picker rests on: whatever the server says, a folder is never drawn in
    /// the unfiled neutral. Checked over every reachable input rather than the one case above.
    func testAFolderIsNeverDisplayedInTheUnfiledNeutral() throws {
        for raw in ["none", "aubergine", "", "SAGE", "sage", "rose"] {
            let body = #"""
            {"id":"f-\#(raw)","name":"n","tint":"\#(raw)","captureCount":0,
             "createdAt":"2026-09-01T09:00:00.000Z","updatedAt":"2026-09-01T09:00:00.000Z"}
            """#.data(using: .utf8)!
            let folder = try CapturePayload.decoder.decode(Folder.self, from: body)
            XCTAssertNotEqual(folder.displayTint, FolderTint.none, "tint \"\(raw)\"")
        }
        // And for a folder with no colour at all.
        XCTAssertNotEqual(
            Folder(id: "f", name: "n", captureCount: 0, createdAt: .now, updatedAt: .now)
                .displayTint,
            FolderTint.none
        )
    }

    func testAssignableNamedAcceptsTheSixAndRefusesTheRest() {
        for tint in FolderTint.assignable {
            XCTAssertEqual(FolderTint.assignableNamed(tint.rawValue), tint)
        }
        XCTAssertNil(FolderTint.assignableNamed("none"))
        XCTAssertNil(FolderTint.assignableNamed("aubergine"))
        XCTAssertNil(FolderTint.assignableNamed(""))
        // Raw values are exact. A case-insensitive match here would accept a value the Postgres
        // enum would refuse, which is a colour that renders on the phone and 400s on save.
        XCTAssertNil(FolderTint.assignableNamed("Sage"))
    }

    func testAFolderRoundTripsThroughItsOwnCoding() throws {
        for tint in [FolderTint.rose, nil] {
            let folder = Folder(
                id: folderId, name: "Physics", tint: tint, captureCount: 4,
                createdAt: Date(timeIntervalSince1970: 1_788_253_200),
                updatedAt: Date(timeIntervalSince1970: 1_788_253_200)
            )
            let data = try CapturePayload.encoder.encode(folder)
            XCTAssertEqual(try CapturePayload.decoder.decode(Folder.self, from: data), folder)
        }
    }

    // MARK: - What the server says about a bad colour

    func testARejectedTintIsSurfacedAsTheServerWordedIt() async {
        FolderBodyProtocol.handler = { _ in
            (400, #"{"error":"invalid_payload","detail":"tint must be one of sage, tan, clay, slate, moss, rose, or null for the derived colour"}"#
                .data(using: .utf8)!)
        }
        do {
            _ = try await client().updateFolder(id: folderId, try .recolour(.tint(.sage)))
            XCTFail("expected a throw")
        } catch let error as APIError {
            XCTAssertEqual(
                error,
                .rejected("tint must be one of sage, tan, clay, slate, moss, rose, or null for the derived colour")
            )
            // Nothing may retry this: the payload is the problem, and resending it unchanged cannot
            // start working.
            XCTAssertFalse(error.isRetryable)
        } catch {
            XCTFail("wrong error type: \(error)")
        }
    }

    // MARK: - Timeouts
    //
    // Editing a folder is one indexed update with no model anywhere. The bound that matters is the
    // upper one: handing it `queueDrain` would put five and a half minutes of patience behind a
    // button somebody is standing over.

    func testEditingAFolderUsesTheStandardTimeout() async throws {
        FolderBodyProtocol.handler = { [renamedBody] _ in (200, renamedBody) }

        _ = try await client().updateFolder(id: folderId, try .edit(name: "Week 4", tinting: .tint(.tan)))

        let request = try XCTUnwrap(FolderBodyProtocol.lastRequest)
        XCTAssertEqual(request.timeoutInterval, MurmurAPITimeouts.default.standard)
        XCTAssertLessThan(request.timeoutInterval, MurmurAPITimeouts.default.queueDrain)
    }

    // MARK: - Fixtures

    /// The assertion is **on the bytes**, not on what they decode to. A body carrying
    /// `"subject": null` decodes to the same `nil` a missing key does, so decoding cannot tell the
    /// two apart — and the server can: absent preserves the subject, null throws it away.
    func testARenameCarriesNoSubjectKeyAtAll() throws {
        let update = try FolderUpdate.rename(to: "Chemistry")
        let json = String(decoding: try JSONEncoder().encode(update), as: UTF8.self)
        XCTAssertFalse(json.contains("subject"), json)
    }

    func testClearingASubjectWritesAnExplicitNull() throws {
        let update = FolderUpdate(name: nil, tinting: .unchanged, subjecting: .cleared)
        let json = String(decoding: try JSONEncoder().encode(update), as: UTF8.self)
        XCTAssertTrue(json.contains("\"subject\":null"), json)
    }

    func testChoosingASubjectWritesItsWireValue() throws {
        let update = FolderUpdate(name: nil, tinting: .unchanged, subjecting: .subject(.computerScience))
        let json = String(decoding: try JSONEncoder().encode(update), as: UTF8.self)
        XCTAssertTrue(json.contains("\"subject\":\"computer_science\""), json)
    }

    /// The whole point of three cases. Editing the name must not disturb the subject, and editing
    /// the subject must not disturb the colour.
    func testEditingTheNameLeavesSubjectAndTintUntouched() throws {
        let update = try FolderUpdate.edit(name: "Chem", tinting: .unchanged, subjecting: .unchanged)
        let json = String(decoding: try JSONEncoder().encode(update), as: UTF8.self)
        XCTAssertFalse(json.contains("subject"), json)
        XCTAssertFalse(json.contains("tint"), json)
        XCTAssertTrue(json.contains("\"name\":\"Chem\""), json)
    }

    func testASubjectOnlyEditWritesNoName() throws {
        let update = FolderUpdate(name: nil, tinting: .unchanged, subjecting: .subject(.science))
        let json = String(decoding: try JSONEncoder().encode(update), as: UTF8.self)
        XCTAssertFalse(json.contains("name"), json)
    }

    /// `.cleared` is an edit, not an empty body — it is how a user undoes a subject they picked.
    func testClearingCountsAsAChange() {
        let update = FolderUpdate(name: nil, tinting: .unchanged, subjecting: .cleared)
        XCTAssertTrue(update.changesSomething)
    }

    func testSayingNothingAtAllStillChangesNothing() {
        let update = FolderUpdate(name: nil, tinting: .unchanged, subjecting: .unchanged)
        XCTAssertFalse(update.changesSomething)
    }

    // MARK: - Choosing a subject
    //
    // `FolderEditIntent.subjecting(was:)` lives in the iOS app target, which `swift test` cannot
    // import, so the decision itself is `Subjecting.choosing(_:was:)` in MurmurKit and the intent
    // only forwards to it. These tests are therefore about the rule, not the sheet.

    /// Picking the subject a folder already has is not an edit, and must write no key — otherwise
    /// opening the sheet and pressing Save would rewrite the subject every time.
    func testChoosingTheSubjectAFolderAlreadyHasIsNotAnEdit() {
        XCTAssertEqual(FolderUpdate.Subjecting.choosing(.science, was: .science), .unchanged)
    }

    func testChoosingADifferentSubjectIsAnEdit() {
        XCTAssertEqual(FolderUpdate.Subjecting.choosing(.maths, was: .science), .subject(.maths))
    }

    /// "No subject" has to be reachable, or a subject picked by mistake can never be undone.
    func testClearingASubjectIsAnEdit() {
        XCTAssertEqual(FolderUpdate.Subjecting.choosing(nil, was: .science), .cleared)
    }

    /// A folder that never had one, left alone. No key, so no pointless write.
    func testLeavingAFolderWithoutASubjectAloneIsNotAnEdit() {
        XCTAssertEqual(FolderUpdate.Subjecting.choosing(nil, was: nil), .unchanged)
    }

    func testGivingAFolderItsFirstSubjectIsAnEdit() {
        XCTAssertEqual(FolderUpdate.Subjecting.choosing(.history, was: nil), .subject(.history))
    }

    /// End to end on the wire: save-without-touching must not mention `subject`, and clearing must
    /// send an explicit null. Without the first, every rename of a chemistry folder wipes it.
    func testAnUntouchedPickerWritesNoSubjectKeyAndClearingWritesNull() async throws {
        let reply = renamedBody
        FolderBodyProtocol.handler = { _ in (200, reply) }

        let untouched = FolderUpdate.Subjecting.choosing(.science, was: .science)
        _ = try await client().updateFolder(
            id: folderId, try FolderUpdate.edit(name: "Organic Chem", tinting: .unchanged, subjecting: untouched))
        let kept = try XCTUnwrap(FolderBodyProtocol.lastBody)
        XCTAssertFalse(kept.isEmpty)
        let keptObject = try XCTUnwrap(JSONSerialization.jsonObject(with: kept) as? [String: Any])
        XCTAssertNil(keptObject["subject"], "an untouched picker must not write the key")

        let cleared = FolderUpdate.Subjecting.choosing(nil, was: .science)
        _ = try await client().updateFolder(
            id: folderId, try FolderUpdate.edit(name: "Organic Chem", tinting: .unchanged, subjecting: cleared))
        let body = try XCTUnwrap(FolderBodyProtocol.lastBody)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertTrue(object["subject"] is NSNull, "clearing must write subject: null")
    }

    func testACreationWithASubjectEncodesIt() throws {
        let body = try JSONEncoder().encode(FolderCreation(name: "Chemistry", subject: .science))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertEqual(object["subject"] as? String, "science")
    }

    /// Asserted on the bytes: the shape actually sent is no `subject` key, as with `tint`.
    func testACreationWithoutASubjectWritesNoKey() throws {
        let body = try JSONEncoder().encode(FolderCreation(name: "Chemistry"))
        XCTAssertFalse(body.isEmpty)
        XCTAssertFalse(String(decoding: body, as: UTF8.self).contains("subject"))
    }

    /// Through the client, which is the only seam: `FoldersView` is in the app target. Proves the
    /// subject reaches the wire from `createFolder` and the returned folder carries it.
    func testCreatingAFolderWithASubjectSendsItAndReturnsIt() async throws {
        let reply = Data(#"""
        {"id":"7f3f0b1a-2c4d-4e6f-8a9b-0c1d2e3f4a5b","name":"Chemistry","tint":null,"subject":"science",
         "captureCount":0,"createdAt":"2026-09-05T09:00:00.000Z","updatedAt":"2026-09-05T09:00:00.000Z"}
        """#.utf8)
        FolderBodyProtocol.handler = { _ in (200, reply) }

        let folder = try await client().createFolder(name: "Chemistry", subject: .science)

        XCTAssertEqual(folder.subject, .science)
        let body = try XCTUnwrap(FolderBodyProtocol.lastBody)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertEqual(object["subject"] as? String, "science")
    }

    // MARK: - Choosing the request for a Save (`FolderUpdate.forEdit`)

    private func forEdit(
        renamed: Bool, _ tinting: FolderUpdate.Tinting = .unchanged,
        _ subjecting: FolderUpdate.Subjecting = .unchanged
    ) throws -> FolderUpdate? {
        try FolderUpdate.forEdit(name: " Physics ", renamed: renamed, tinting: tinting, subjecting: subjecting)
    }

    func testNothingChangedIsNoRequest() throws {
        XCTAssertNil(try forEdit(renamed: false))
    }

    func testARenameAloneWritesOnlyTheName() throws {
        let update = try XCTUnwrap(try forEdit(renamed: true))
        XCTAssertEqual(try object(update) as NSDictionary, ["name": "Physics"])
    }

    /// The branch a subject-only Save takes: it must not throw, and must write `subject` and
    /// neither `name` nor `tint`.
    func testASubjectAloneWritesOnlyTheSubject() throws {
        let update = try XCTUnwrap(try forEdit(renamed: false, .unchanged, .subject(.maths)))
        let data = try JSONEncoder().encode(update)
        XCTAssertFalse(data.isEmpty)
        XCTAssertEqual(try object(update) as NSDictionary, ["subject": "maths"])
    }

    func testClearingASubjectAloneWritesNull() throws {
        let update = try XCTUnwrap(try forEdit(renamed: false, .unchanged, .cleared))
        let object = try object(update)
        XCTAssertEqual(object.count, 1)
        XCTAssertTrue(object["subject"] is NSNull)
    }

    func testAColourAloneWritesOnlyTheTint() throws {
        let update = try XCTUnwrap(try forEdit(renamed: false, .tint(.rose)))
        XCTAssertEqual(try object(update) as NSDictionary, ["tint": "rose"])
    }

    func testARenameWithASubjectWritesBothAndNoTint() throws {
        let update = try XCTUnwrap(try forEdit(renamed: true, .unchanged, .subject(.history)))
        XCTAssertEqual(try object(update) as NSDictionary, ["name": "Physics", "subject": "history"])
    }

    func testEverythingAtOnceWritesAllThree() throws {
        let update = try XCTUnwrap(try forEdit(renamed: true, .derived, .cleared))
        let object = try object(update)
        XCTAssertEqual(object["name"] as? String, "Physics")
        XCTAssertTrue(object["tint"] is NSNull)
        XCTAssertTrue(object["subject"] is NSNull)
    }

    func testABlankNameStillThrowsWhenRenamed() {
        XCTAssertThrowsError(
            try FolderUpdate.forEdit(name: "  ", renamed: true, tinting: .unchanged, subjecting: .unchanged))
    }

    func testAnUnassignableTintStillThrowsWithoutARename() {
        XCTAssertThrowsError(try forEdit(renamed: false, .tint(.none), .subject(.maths)))
    }

    private var listBody: Data {
        #"""
        {"items":[
          {"id":"7f3f0b1a-2c4d-4e6f-8a9b-0c1d2e3f4a5b","name":"Organic Chemistry","tint":"rose",
           "captureCount":12,"createdAt":"2026-09-01T09:00:00.000Z",
           "updatedAt":"2026-09-02T09:00:00.000Z"},
          {"id":"8a4a1c2b-3d5e-4f7a-9b0c-1d2e3f4a5b6c","name":"Week 3","tint":null,
           "captureCount":0,"createdAt":"2026-09-03T09:00:00.000Z",
           "updatedAt":"2026-09-03T09:00:00.000Z"}
        ]}
        """#.data(using: .utf8)!
    }

    private var renamedBody: Data {
        #"""
        {"id":"7f3f0b1a-2c4d-4e6f-8a9b-0c1d2e3f4a5b","name":"Organic Chem","tint":"rose",
         "captureCount":12,"createdAt":"2026-09-01T09:00:00.000Z",
         "updatedAt":"2026-09-06T09:00:00.000Z"}
        """#.data(using: .utf8)!
    }

    private var createdBody: Data {
        #"""
        {"id":"7f3f0b1a-2c4d-4e6f-8a9b-0c1d2e3f4a5b","name":"Week 4","tint":null,
         "captureCount":0,"createdAt":"2026-09-05T09:00:00.000Z",
         "updatedAt":"2026-09-05T09:00:00.000Z"}
        """#.data(using: .utf8)!
    }
}
