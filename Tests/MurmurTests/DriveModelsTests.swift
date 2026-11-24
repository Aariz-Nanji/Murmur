import XCTest
@testable import MurmurKit

/// Spec test 30: every Drive export model decodes the documented JSON, including nulls and enum
/// values this build has never heard of.
///
/// The JSON literals are copied from the shapes in
/// `docs/superpowers/specs/2026-11-20-drive-export-design.md` ("API"), which is the contract the
/// backend workstreams code against. A field renamed on either side fails here first.
final class DriveModelsTests: XCTestCase {

    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try CapturePayload.decoder.decode(T.self, from: Data(json.utf8))
    }

    private let folderJSON = """
        {"id":"0b6f0a52-0000-4000-8000-000000000001","driveFolderId":"drv-math","name":"Maths",
         "url":"https://drive.google.com/drive/folders/drv-math","origin":"picked"}
        """

    // MARK: - DriveFolderRef

    func testDriveFolderRefDecodes() throws {
        let ref = try decode(DriveFolderRef.self, folderJSON)
        XCTAssertEqual(ref.id, "0b6f0a52-0000-4000-8000-000000000001")
        XCTAssertEqual(ref.driveFolderId, "drv-math")
        XCTAssertEqual(ref.name, "Maths")
        XCTAssertEqual(ref.url, URL(string: "https://drive.google.com/drive/folders/drv-math"))
        XCTAssertEqual(ref.origin, .picked)
    }

    func testAnUnknownFolderOriginDoesNotFailTheFolder() throws {
        let json = folderJSON.replacingOccurrences(of: "\"picked\"", with: "\"shared\"")
        XCTAssertEqual(try decode(DriveFolderRef.self, json).origin, .unknownValue)
    }

    // MARK: - Connection

    func testConnectionDecodesWithADefaultFolder() throws {
        let json = """
            {"status":"active","email":"name@gmail.com","connectedAt":"2026-11-20T09:15:00.000Z",
             "defaultFolder":\(folderJSON)}
            """
        let connection = try decode(GoogleConnection.self, json)
        XCTAssertEqual(connection.status, .active)
        XCTAssertEqual(connection.email, "name@gmail.com")
        XCTAssertEqual(connection.connectedAt, Date(timeIntervalSince1970: 1_795_166_100))
        XCTAssertEqual(connection.defaultFolder?.driveFolderId, "drv-math")
    }

    func testConnectionDecodesANullDefaultFolderAndNeedsReconnect() throws {
        // Without fractional seconds too: the decoder Folder uses accepts both.
        let json = """
            {"status":"needs_reconnect","email":"a@b.c","connectedAt":"2026-11-20T09:15:00Z",
             "defaultFolder":null}
            """
        let connection = try decode(GoogleConnection.self, json)
        XCTAssertEqual(connection.status, .needsReconnect)
        XCTAssertNil(connection.defaultFolder)
    }

    func testConnectionWithAnUnknownStatusStillDecodes() throws {
        let json = """
            {"status":"suspended","email":"a@b.c","connectedAt":"2026-11-20T09:15:00Z","defaultFolder":null}
            """
        XCTAssertEqual(try decode(GoogleConnection.self, json).status, .unknownValue)
    }

    // MARK: - Mappings

    func testFolderMappingDecodes() throws {
        let json = """
            {"folderId":"f-math","folderName":"Math","driveFolder":\(folderJSON)}
            """
        let mapping = try decode(FolderMapping.self, json)
        XCTAssertEqual(mapping.folderId, "f-math")
        XCTAssertEqual(mapping.folderName, "Math")
        XCTAssertEqual(mapping.driveFolder.name, "Maths")
    }

    // MARK: - Runs

    private func runJSON(status: String = "running", nextPollMs: String = "2000",
                         error: String = "null", finishedAt: String = "null",
                         destination: String? = nil) -> String {
        """
        {"id":"run-1","kind":"bulk","mode":"map","status":"\(status)",
         "createdAt":"2026-11-20T09:15:00.000Z","finishedAt":\(finishedAt),
         "destination":\(destination ?? folderJSON),
         "counts":{"total":214,"pending":175,"running":2,"done":35,"unchanged":5,"skipped":2,"failed":0},
         "error":\(error),"nextPollMs":\(nextPollMs)}
        """
    }

    func testRunSummaryDecodesAnActiveRun() throws {
        let run = try decode(ExportRunSummary.self, runJSON())
        XCTAssertEqual(run.id, "run-1")
        XCTAssertEqual(run.kind, .bulk)
        XCTAssertEqual(run.mode, .map)
        XCTAssertEqual(run.status, .running)
        XCTAssertNil(run.finishedAt)
        XCTAssertEqual(run.destination?.driveFolderId, "drv-math")
        XCTAssertEqual(run.counts, ExportRunSummary.Counts(
            total: 214, pending: 175, running: 2, done: 35, unchanged: 5, skipped: 2, failed: 0
        ))
        XCTAssertNil(run.error)
        XCTAssertEqual(run.nextPollMs, 2000)
        XCTAssertTrue(run.isActive)
    }

    func testRunSummaryDecodesAFailedRunWithNulls() throws {
        let json = runJSON(
            status: "failed", nextPollMs: "null",
            error: #"{"code":"destination_missing","message":"The Drive folder “Maths” can't be found. It may have been deleted or moved to the bin. Choose another folder."}"#,
            finishedAt: #""2026-11-20T09:20:00.000Z""#, destination: "null"
        )
        let run = try decode(ExportRunSummary.self, json)
        XCTAssertEqual(run.status, .failed)
        XCTAssertNil(run.nextPollMs)
        XCTAssertFalse(run.isActive)
        XCTAssertNil(run.destination)
        XCTAssertNotNil(run.finishedAt)
        XCTAssertEqual(run.error?.code, .destinationMissing)
        XCTAssertTrue(run.error?.message.hasPrefix("The Drive folder “Maths”") ?? false)
    }

    func testEveryDocumentedRunStatusDecodes() throws {
        let expected: [String: ExportRunStatus] = [
            "pending": .pending, "preparing": .preparing, "running": .running,
            "finished": .finished, "paused_reconnect": .pausedReconnect,
            "failed": .failed, "cancelled": .cancelled,
        ]
        for (raw, status) in expected {
            XCTAssertEqual(try decode(ExportRunSummary.self, runJSON(status: raw)).status, status, raw)
        }
    }

    func testUnknownFutureValuesDecodeToUnknownValueRatherThanFailingTheRun() throws {
        let json = runJSON(status: "archived", error: #"{"code":"quota_exceeded_v2","message":"Something new."}"#)
            .replacingOccurrences(of: #""kind":"bulk""#, with: #""kind":"scheduled""#)
            .replacingOccurrences(of: #""mode":"map""#, with: #""mode":"combined""#)
        let run = try decode(ExportRunSummary.self, json)
        XCTAssertEqual(run.status, .unknownValue)
        XCTAssertEqual(run.kind, .unknownValue)
        XCTAssertEqual(run.mode, .unknownValue)
        XCTAssertEqual(run.error?.code, .unknownValue)
        // The server's sentence is kept: it is from the closed table and is shown as sent.
        XCTAssertEqual(run.error?.message, "Something new.")
    }

    // MARK: - Items

    func testItemSummaryDecodesADoneItem() throws {
        let json = """
            {"id":"item-1","captureId":"cap-1","title":"Rates of reaction","folderName":"Chemistry",
             "status":"done","outcome":"updated","error":null,
             "docUrl":"https://docs.google.com/document/d/doc-1/edit"}
            """
        let item = try decode(ExportItemSummary.self, json)
        XCTAssertEqual(item.status, .done)
        XCTAssertEqual(item.outcome, .updated)
        XCTAssertEqual(item.folderName, "Chemistry")
        XCTAssertEqual(item.docUrl, URL(string: "https://docs.google.com/document/d/doc-1/edit"))
        XCTAssertNil(item.error)
    }

    func testItemSummaryDecodesASkippedItemWithNulls() throws {
        let json = """
            {"id":"item-2","captureId":"cap-2","title":"Unfiled","folderName":null,
             "status":"skipped","outcome":null,
             "error":{"code":"notes_not_ready","message":"Notes for this lecture aren't ready yet."},
             "docUrl":null}
            """
        let item = try decode(ExportItemSummary.self, json)
        XCTAssertEqual(item.status, .skipped)
        XCTAssertNil(item.outcome)
        XCTAssertNil(item.folderName)
        XCTAssertNil(item.docUrl)
        XCTAssertEqual(item.error?.code, .notesNotReady)
    }

    func testEveryOutcomeAndItemStatusDecodesAndUnknownOnesFallBack() throws {
        for (raw, outcome) in [("created", ExportOutcome.created), ("updated", .updated),
                               ("unchanged", .unchanged), ("recreated", .recreated),
                               ("adopted", .adopted), ("moved", .unknownValue)] {
            let json = #"{"id":"i","captureId":"c","title":"t","folderName":null,"status":"done","outcome":"\#(raw)","error":null,"docUrl":null}"#
            XCTAssertEqual(try decode(ExportItemSummary.self, json).outcome, outcome, raw)
        }
        for (raw, status) in [("pending", ExportItemStatus.pending), ("running", .running),
                              ("done", .done), ("skipped", .skipped), ("failed", .failed),
                              ("queued", .unknownValue)] {
            let json = #"{"id":"i","captureId":"c","title":"t","folderName":null,"status":"\#(raw)","outcome":null,"error":null,"docUrl":null}"#
            XCTAssertEqual(try decode(ExportItemSummary.self, json).status, status, raw)
        }
    }

    // MARK: - Error codes

    func testEveryCodeInTheSpecsErrorTableDecodes() throws {
        // The spec's "Error taxonomy" table, in order. `unknown` is a real code there; the
        // fallback for an unrecognised value is the separate `unknownValue`.
        let codes = [
            "not_configured", "not_connected", "no_default_folder", "needs_reconnect",
            "account_mismatch", "session_expired", "export_in_progress", "destination_missing",
            "destination_no_access", "storage_full", "rate_limited", "drive_unavailable",
            "notes_not_ready", "no_notes", "capture_deleted", "folder_not_exported", "cancelled",
            "unknown",
        ]
        XCTAssertEqual(ExportErrorCode.documented.map(\.rawValue), codes)
        for raw in codes {
            let error = try decode(ExportError.self, #"{"code":"\#(raw)","message":"m"}"#)
            XCTAssertEqual(error.code.rawValue, raw)
            XCTAssertNotEqual(error.code, .unknownValue)
        }
        XCTAssertEqual(try decode(ExportError.self, #"{"code":"unknown","message":"m"}"#).code, .unknown)
        XCTAssertEqual(try decode(ExportError.self, #"{"code":"brand_new","message":"m"}"#).code, .unknownValue)
    }

    // MARK: - Capture export locations

    func testCaptureExportLocationDecodesBothDestinationShapes() throws {
        let json = """
            {"items":[
              {"destination":\(folderJSON),"docUrl":"https://docs.google.com/document/d/doc-1/edit",
               "exportedAt":"2026-11-20T09:15:00.000Z"},
              {"destination":{"driveFolderId":"drv-gone","name":null},
               "docUrl":"https://docs.google.com/document/d/doc-2/edit","exportedAt":"2026-11-21T09:15:00Z"}
            ]}
            """
        struct Envelope: Decodable { let items: [CaptureExportLocation] }
        let items = try decode(Envelope.self, json).items
        XCTAssertEqual(items.count, 2)

        XCTAssertEqual(items[0].folder?.name, "Maths")
        XCTAssertEqual(items[0].driveFolderId, "drv-math")
        XCTAssertEqual(items[0].folderName, "Maths")
        XCTAssertEqual(items[0].docUrl, URL(string: "https://docs.google.com/document/d/doc-1/edit"))

        // A destination Murmur no longer has a row for (disconnected and reconnected, say).
        XCTAssertNil(items[1].folder)
        XCTAssertEqual(items[1].driveFolderId, "drv-gone")
        XCTAssertNil(items[1].folderName)
    }

    // MARK: - Session, start, drain, disconnect

    func testAuthStartDecodes() throws {
        let json = #"{"sessionId":"s-1","authorizeUrl":"https://accounts.google.com/o/oauth2/v2/auth?x=1","callbackScheme":"murmur"}"#
        let start = try decode(GoogleAuthStart.self, json)
        XCTAssertEqual(start.sessionId, "s-1")
        XCTAssertEqual(start.authorizeUrl.host, "accounts.google.com")
        XCTAssertEqual(start.callbackScheme, "murmur")
    }

    func testSessionResultDecodesEachStatus() throws {
        let ok = try decode(GoogleSessionResult.self, #"{"status":"ok","error":null,"folders":[\#(folderJSON)]}"#)
        XCTAssertEqual(ok.status, .ok)
        XCTAssertEqual(ok.folders.map(\.driveFolderId), ["drv-math"])

        let error = try decode(GoogleSessionResult.self,
            #"{"status":"error","error":{"code":"account_mismatch","message":"That's a different Google account."},"folders":[]}"#)
        XCTAssertEqual(error.status, .error)
        XCTAssertEqual(error.error?.code, .accountMismatch)

        XCTAssertEqual(try decode(GoogleSessionResult.self, #"{"status":"pending","error":null,"folders":[]}"#).status, .pending)
        XCTAssertEqual(try decode(GoogleSessionResult.self, #"{"status":"cancelled","error":null,"folders":[]}"#).status, .cancelled)
        XCTAssertEqual(try decode(GoogleSessionResult.self, #"{"status":"weird","error":null,"folders":[]}"#).status, .unknownValue)
    }

    func testDrainReportAndRunDetailAndDisconnectionDecode() throws {
        let report = try decode(ExportDrainReport.self, #"{"steps":3,"active":1,"runs":[\#(runJSON())]}"#)
        XCTAssertEqual(report.steps, 3)
        XCTAssertEqual(report.active, 1)
        XCTAssertEqual(report.runs.map(\.id), ["run-1"])

        let detail = try decode(ExportRunDetail.self, #"{"run":\#(runJSON()),"items":[]}"#)
        XCTAssertEqual(detail.run.id, "run-1")
        XCTAssertEqual(detail.items, [])

        let gone = try decode(GoogleDisconnection.self, #"{"disconnected":true,"revoked":false,"cancelledRuns":2}"#)
        XCTAssertEqual(gone, GoogleDisconnection(disconnected: true, revoked: false, cancelledRuns: 2))
    }

    func testCountsProcessedIsEverythingNotStillWaiting() {
        let counts = ExportRunSummary.Counts(
            total: 214, pending: 175, running: 2, done: 35, unchanged: 5, skipped: 2, failed: 0
        )
        // `unchanged` is a subset of `done`, so it is not added again.
        XCTAssertEqual(counts.processed, 37)
    }
}

/// The request bodies: a Swift mirror of what `POST /api/exports` and the picker start accept.
final class ExportRequestTests: XCTestCase {

    private func json(_ value: some Encodable) throws -> [String: Any] {
        let data = try JSONEncoder().encode(value)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    func testBulkMirrorBody() throws {
        let body = try json(ExportRequest.bulk(mode: .mirror, destination: "ref-1", timeZone: "Europe/London"))
        XCTAssertEqual(body["kind"] as? String, "bulk")
        XCTAssertEqual(body["mode"] as? String, "mirror")
        XCTAssertEqual(body["destination"] as? String, "ref-1")
        XCTAssertEqual(body["includeTranscript"] as? Bool, false)
        XCTAssertEqual(body["timeZone"] as? String, "Europe/London")
        // `unmapped` means nothing in mirror mode, so it is not sent.
        XCTAssertNil(body["unmapped"])
        XCTAssertNil(body["captureId"])
    }

    func testBulkMapBodyCarriesUnmappedAndOmitsAnAbsentDestination() throws {
        let body = try json(ExportRequest.bulk(mode: .map, unmapped: .skip, includeTranscript: true, timeZone: "UTC"))
        XCTAssertEqual(body["mode"] as? String, "map")
        XCTAssertEqual(body["unmapped"] as? String, "skip")
        XCTAssertEqual(body["includeTranscript"] as? Bool, true)
        // Absent, not null: the server reads absent as "the default folder".
        XCTAssertFalse(body.keys.contains("destination"))
    }

    func testSingleBody() throws {
        let body = try json(ExportRequest.single(captureId: "cap-1", destination: "ref-rev", timeZone: "Asia/Tokyo"))
        XCTAssertEqual(body["kind"] as? String, "single")
        XCTAssertEqual(body["captureId"] as? String, "cap-1")
        XCTAssertEqual(body["destination"] as? String, "ref-rev")
        XCTAssertNil(body["mode"])
        XCTAssertNil(body["unmapped"])
    }

    func testTimeZoneDefaultsToTheDevicesAndTranscriptsDefaultOff() {
        let request = ExportRequest.single(captureId: "cap-1")
        XCTAssertEqual(request.timeZone, TimeZone.current.identifier)
        XCTAssertFalse(request.includeTranscript)
        XCTAssertFalse(ExportRequest.bulk(mode: .mirror).includeTranscript)
    }

    func testPickTargets() throws {
        XCTAssertEqual(try json(PickTarget.defaultFolder) as NSDictionary, ["kind": "default"])
        XCTAssertEqual(try json(PickTarget.mapping(folderId: "f-1")) as NSDictionary, ["kind": "mapping", "folderId": "f-1"])
        XCTAssertEqual(try json(PickTarget.destination) as NSDictionary, ["kind": "destination"])
    }
}
