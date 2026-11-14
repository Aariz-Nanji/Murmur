import XCTest
@testable import MurmurKit

final class CapturePayloadTests: XCTestCase {

    private func sample() -> CapturePayload {
        CapturePayload(
            clientId: UUID(uuidString: "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA")!,
            type: .lecture,
            title: "Organic Chemistry — Week 3",
            // 2026-08-18T09:00:00Z. Verify with `date -u -r 1787043600` before changing it.
            startedAt: Date(timeIntervalSince1970: 1_787_043_600),
            durationSeconds: 5400,
            source: .ios,
            transcript: TranscriptPayload(
                fullText: "Today we cover stereochemistry.",
                segments: [TranscriptSegment(text: "Today we cover stereochemistry.", startMs: 0, endMs: 3100)],
                engine: "parakeet-tdt-v3",
                language: "en"
            ),
            bookmarks: [CaptureBookmark(atMs: 120_000, label: "exam hint")]
        )
    }

    private func encodedObject(_ payload: CapturePayload) throws -> [String: Any] {
        let data = try CapturePayload.encoder.encode(payload)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    func testEncodesEveryFieldTheBackendRequires() throws {
        let json = try encodedObject(sample())
        // The backend rejects the payload outright if any of these is missing or misnamed,
        // and a rejected lecture is a lost lecture.
        for key in ["clientId", "type", "title", "startedAt", "durationSeconds", "source", "transcript"] {
            XCTAssertNotNil(json[key], "missing required key \(key)")
        }
        XCTAssertEqual(json["type"] as? String, "lecture")
        XCTAssertEqual(json["source"] as? String, "ios")
        XCTAssertEqual(json["durationSeconds"] as? Int, 5400)
    }

    func testClientIdIsLowercasedUuidString() throws {
        let json = try encodedObject(sample())
        // The backend column is `uuid`; Postgres accepts either case, but the unique index that
        // makes sync idempotent compares the canonical form. Lowercase everywhere avoids ever
        // finding out whether that matters.
        XCTAssertEqual(json["clientId"] as? String, "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa")
    }

    func testStartedAtIsIso8601WithMilliseconds() throws {
        let json = try encodedObject(sample())
        XCTAssertEqual(json["startedAt"] as? String, "2026-08-18T09:00:00.000Z")
    }

    func testTranscriptNestsSegmentsWithMillisecondBounds() throws {
        let json = try encodedObject(sample())
        let transcript = try XCTUnwrap(json["transcript"] as? [String: Any])
        XCTAssertEqual(transcript["fullText"] as? String, "Today we cover stereochemistry.")
        XCTAssertEqual(transcript["engine"] as? String, "parakeet-tdt-v3")
        XCTAssertEqual(transcript["language"] as? String, "en")

        let segments = try XCTUnwrap(transcript["segments"] as? [[String: Any]])
        XCTAssertEqual(segments.count, 1)
        XCTAssertEqual(segments[0]["startMs"] as? Int, 0)
        XCTAssertEqual(segments[0]["endMs"] as? Int, 3100)
    }

    func testBookmarksEncodeAndSurviveAMissingLabel() throws {
        var payload = sample()
        payload.bookmarks = [
            CaptureBookmark(atMs: 1000, label: nil),
            CaptureBookmark(atMs: 2000, label: "here"),
        ]
        let marks = try XCTUnwrap(try encodedObject(payload)["bookmarks"] as? [[String: Any]])
        XCTAssertEqual(marks.count, 2)
        XCTAssertEqual(marks[0]["atMs"] as? Int, 1000)
        XCTAssertNil(marks[0]["label"])
        XCTAssertEqual(marks[1]["label"] as? String, "here")
    }

    func testRoundTripsThroughItsOwnDecoder() throws {
        let original = sample()
        let data = try CapturePayload.encoder.encode(original)
        let decoded = try CapturePayload.decoder.decode(CapturePayload.self, from: data)
        // The queue in Task 7 persists payloads to disk and reads them back on relaunch. If this
        // round trip is lossy, a lecture recorded before a crash syncs as something else.
        XCTAssertEqual(decoded, original)
    }
}
