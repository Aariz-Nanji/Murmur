import AppKit
import CoreText
import SwiftUI
import XCTest
@testable import MurmurCore
@testable import MurmurKit

/// Draws the real `LibraryWindow` over fixtures, one PNG per screen or state, so each can be
/// looked at beside its board without a server, a keychain item or a recording behind it.
///
/// Skipped unless `MURMUR_LIBRARY_SNAPSHOT_DIR` names a directory: this is a way to *look*, not
/// an assertion, and it writes files. What it does assert is that every state lays out and draws
/// at the design size without trapping.
@MainActor
final class LibrarySnapshotTests: XCTestCase {

    // MARK: - Reader

    private final class FixtureReader: LibraryReading, @unchecked Sendable {
        var folders: [Folder] = []
        var captures: [CaptureSummary] = []
        var details: [String: CaptureDetail] = [:]
        var captureError: Error?
        var detailError: Error?
        /// Never answers, which is what "loading" looks like.
        var hangs = false
        var hangsOnDetail = false

        func listFolders() async throws -> [Folder] {
            if hangs { try await Task.sleep(for: .seconds(3600)) }
            return folders
        }

        func listCaptures(in filter: FolderFilter) async throws -> [CaptureSummary] {
            if hangs { try await Task.sleep(for: .seconds(3600)) }
            if let captureError { throw captureError }
            switch filter {
            case .all: return captures
            case .unfiled: return captures.filter { $0.folderId == nil }
            case .folder(let id): return captures.filter { $0.folderId == id }
            }
        }

        func fetchCapture(id: String) async throws -> CaptureDetail {
            if hangsOnDetail { try await Task.sleep(for: .seconds(3600)) }
            if let detailError { throw detailError }
            guard let detail = details[id] else { throw APIError.rejected("no such capture") }
            return detail
        }

        func regenerateNotes(captureId: String) async throws -> RegenerationRequest {
            RegenerationRequest(model: nil, alreadyRunning: false)
        }
    }

    // MARK: - Fixtures

    private static let now = Date()
    private static func ago(_ hours: Double) -> Date { now.addingTimeInterval(-hours * 3600) }

    private static func folder(_ id: String, _ name: String, _ tint: FolderTint, _ count: Int) -> Folder {
        Folder(id: id, name: name, tint: tint, captureCount: count, createdAt: ago(900), updatedAt: ago(2))
    }

    private static let folders = [
        folder("f_math", "MATH 2010", .clay, 4),
        folder("f_phys", "PHYS 1401", .slate, 3),
        folder("f_econ", "ECON 1100", .tan, 2),
        folder("f_bio", "BIOL 1020", .sage, 2),
        folder("f_hist", "HIST 2300", .moss, 1),
        folder("f_psyc", "PSYC 1000", .rose, 1),
        folder("f_empty", "CHEM 1210", .sage, 0),
    ]

    private static func capture(
        _ id: String, _ title: String, _ folderId: String?, hoursAgo: Double, minutes: Int,
        status: String = "ready", hasNotes: Bool = true, noteFailure: String? = nil,
        summary: String? = nil
    ) -> CaptureSummary {
        CaptureSummary(
            id: id, type: .lecture, title: title, startedAt: ago(hoursAgo),
            durationSeconds: minutes * 60, status: status, hasNotes: hasNotes,
            noteFailure: noteFailure, noteSummary: summary, folderId: folderId
        )
    }

    private static let captures: [CaptureSummary] = [
        capture("c_gen", "Sequences and series", "f_math", hoursAgo: 1, minutes: 52,
                status: "generating", hasNotes: false),
        capture("c_sync", "Kinematics in two dimensions", "f_phys", hoursAgo: 2, minutes: 48,
                status: "syncing", hasNotes: false),
        capture("c_1", "Radians and the unit circle", "f_math", hoursAgo: 4, minutes: 92,
                summary: "A radian measures an angle by the arc it cuts off. One full turn is 2π, and every identity that follows comes from reading sine and cosine off the unit circle."),
        capture("c_2", "Elasticity of demand", "f_econ", hoursAgo: 26, minutes: 75,
                summary: "How strongly quantity responds to price, and why a steep curve is not the same as an inelastic one."),
        capture("c_3", "Newton's laws, revisited", "f_phys", hoursAgo: 28, minutes: 80,
                summary: "Free-body diagrams first. Every force gets a name before any equation is written."),
        capture("c_fail", "Cell membranes and transport", "f_bio", hoursAgo: 30, minutes: 64,
                status: "failed", hasNotes: false,
                noteFailure: "Note generation did not succeed after several attempts."),
        capture("c_4", "The causes of the First World War", "f_hist", hoursAgo: 50, minutes: 70,
                summary: "Alliances, mobilisation timetables and the July crisis, in the order the decisions were taken."),
        capture("c_to", "Office hours", nil, hoursAgo: 52, minutes: 18,
                status: "transcript_only", hasNotes: false),
        capture("c_5", "Classical conditioning", "f_psyc", hoursAgo: 74, minutes: 55,
                summary: "Pavlov's pairing of a neutral stimulus with one that already produces a response."),
        capture("c_6", "Integration by parts", "f_math", hoursAgo: 98, minutes: 88,
                summary: "Choose u to get simpler when differentiated. Worked through three integrals."),
        capture("c_7", "Supply, demand and equilibrium", "f_econ", hoursAgo: 122, minutes: 72,
                summary: "Where the curves cross, and what moves each of them."),
        capture("c_8", "Enzymes", "f_bio", hoursAgo: 146, minutes: 58,
                noteFailure: "Note generation did not succeed after several attempts.",
                summary: "Lock and key, induced fit, and what temperature does to a rate."),
        capture("c_9", "Work and energy", "f_phys", hoursAgo: 170, minutes: 79,
                summary: "The work-energy theorem as a shortcut around Newton's second law."),
        capture("c_10", "Limits at infinity", "f_math", hoursAgo: 194, minutes: 85,
                summary: "Horizontal asymptotes, and comparing rates of growth."),
        capture("c_11", "Study group", nil, hoursAgo: 220, minutes: 41,
                summary: "Past-paper questions on trigonometric identities."),
    ]

    private static let sectionsJSON = #"""
    {
      "summary": "A radian measures an angle by the arc it cuts off on a circle of radius one. One full turn is 2π radians, and every identity in this lecture comes from reading sine and cosine as coordinates on the unit circle.",
      "keyPoints": [
        "An angle of one radian subtends an arc equal in length to the radius.",
        "On the unit circle, cos θ is the x-coordinate and sin θ is the y-coordinate.",
        "sin²θ + cos²θ = 1 is Pythagoras applied to that point."
      ],
      "outline": [
        {"heading": "Why degrees are arbitrary", "startMs": 95000, "points": ["360 is a convention; 2π falls out of the circle itself."]},
        {"heading": "The unit circle", "startMs": 1240000, "points": ["Coordinates as cosine and sine.", "Signs in each quadrant."]},
        {"heading": "Arc length and sector area", "startMs": 3105000, "points": ["s = rθ and A = ½r²θ, only in radians."]}
      ],
      "definitions": [
        {"term": "Radian", "definition": "The angle subtended at the centre of a circle by an arc equal in length to the radius."},
        {"term": "Unit circle", "definition": "The circle of radius one centred at the origin."}
      ],
      "results": [
        {"name": "Pythagorean identity", "statement": "sin²θ + cos²θ = 1", "conditions": "For every real θ."}
      ],
      "workedExamples": [
        {"problem": "Find the arc length cut off by an angle of 2π/3 on a circle of radius 6.", "steps": "s = rθ = 6 × 2π/3", "answer": "4π"}
      ],
      "examQuestions": [
        {"question": "Convert 150° to radians.", "answer": "150 × π/180 = 5π/6."}
      ],
      "actionItems": [
        {"text": "Problem set 4, questions 1 to 12", "dueDate": "Friday"},
        {"text": "Read section 6.2 before the next lecture"}
      ]
    }
    """#

    private static let transcript = CaptureDetail.TranscriptBody(
        fullText: "Right, let's get started. Last time we finished with degrees, and I said I'd tell you why nobody past this course uses them. Take a circle of radius one. Walk along the edge a distance of one. The angle you've turned through, measured from the centre, is one radian. That's it, that's the whole definition. Now, how far is it all the way round? Two pi. So a full turn is two pi radians, half a turn is pi, a quarter turn is pi over two. Write those down, because you'll use them every day from now on.",
        segments: [], engine: "parakeet-tdt-v3"
    )

    private static func detail(
        _ summary: CaptureSummary, notes: Bool, transcript: CaptureDetail.TranscriptBody? = transcript
    ) throws -> CaptureDetail {
        let versions = notes ? [NoteVersion(
            id: "note_1",
            sections: try JSONDecoder().decode(NoteSections.self, from: Data(sectionsJSON.utf8)),
            model: "premium", generatedAt: ago(3)
        )] : []
        return CaptureDetail(
            id: summary.id, type: .lecture, title: summary.title, startedAt: summary.startedAt,
            durationSeconds: summary.durationSeconds, status: summary.status,
            hasNotes: notes, noteFailure: summary.noteFailure, folderId: summary.folderId,
            transcript: transcript,
            bookmarks: notes ? [CaptureBookmark(atMs: 1_260_000, label: "On the exam"), CaptureBookmark(atMs: 3_150_000)] : [],
            notes: versions
        )
    }

    private static func waiting() -> [QueuedCapture] {
        let payload = CapturePayload(
            clientId: UUID(), type: .lecture, title: "Seminar call",
            startedAt: ago(0.4), durationSeconds: 1500, source: .macos,
            transcript: TranscriptPayload(fullText: "", segments: [], engine: "parakeet")
        )
        return [QueuedCapture(payload: payload, isParked: false, needsTranscription: true, transcriptionFailure: nil)]
    }

    private func seededReader() throws -> FixtureReader {
        let reader = FixtureReader()
        reader.folders = Self.folders
        reader.captures = Self.captures
        for capture in Self.captures {
            reader.details[capture.id] = try Self.detail(capture, notes: capture.hasNotes)
        }
        return reader
    }

    // MARK: - Drawing

    private static let registered: Bool = {
        var root = URL(fileURLWithPath: #filePath).standardizedFileURL.deletingLastPathComponent()
        while !FileManager.default.fileExists(atPath: root.appendingPathComponent("Package.swift").path) {
            let parent = root.deletingLastPathComponent()
            guard parent.path != root.path else { return false }
            root = parent
        }
        let directory = root.appendingPathComponent("Resources/Fonts")
        let files = ((try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.lastPathComponent.hasPrefix("GoogleSansFlex") && $0.pathExtension == "ttf" }
        for file in files { CTFontManagerRegisterFontsForURL(file as CFURL, .process, nil) }
        return !files.isEmpty
    }()

    private func directory() throws -> URL {
        guard let path = ProcessInfo.processInfo.environment["MURMUR_LIBRARY_SNAPSHOT_DIR"] else {
            throw XCTSkip("Set MURMUR_LIBRARY_SNAPSHOT_DIR to draw the Library's states")
        }
        XCTAssertTrue(Self.registered, "Google Sans Flex is not in Resources/Fonts")
        let url = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func draw(
        _ name: String, model: LibraryModel, waiting: [QueuedCapture] = [],
        size: CGSize = CGSize(width: 1280, height: 800)
    ) async throws {
        let directory = try directory()
        let drive = DriveSettingsModel(api: { nil }, library: { nil }, authenticate: { _, _ in nil })
        let window = UnconstrainedWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.contentViewController = NSHostingController(
            rootView: LibraryWindow(model: model, drive: drive, waiting: { waiting }, refreshWaiting: {})
        )
        window.setContentSize(size)
        // Off every screen: drawn, never shown to the person at the keyboard.
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        window.orderFrontRegardless()
        try await Task.sleep(for: .milliseconds(900))

        let view = try XCTUnwrap(window.contentView?.superview ?? window.contentView)
        let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        let data = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        try data.write(to: directory.appendingPathComponent("\(name).png"))
        XCTAssertEqual(view.bounds.width, size.width, accuracy: 1)
        window.orderOut(nil)
        window.close()
    }

    // MARK: - Home

    func testHome() async throws {
        _ = try directory()
        let model = LibraryModel(reader: { [reader = try! seededReader()] in reader })
        await model.load()
        try await draw("01-home", model: model, waiting: Self.waiting())
    }

    func testHomeWide() async throws {
        _ = try directory()
        let model = LibraryModel(reader: { [reader = try! seededReader()] in reader })
        await model.load()
        try await draw("02-home-1600", model: model, waiting: Self.waiting(), size: CGSize(width: 1600, height: 960))
    }

    func testFolder() async throws {
        _ = try directory()
        let model = LibraryModel(reader: { [reader = try! seededReader()] in reader })
        await model.load()
        await model.select(.folder("f_math"))
        try await draw("03-folder", model: model)
    }

    func testUnfiled() async throws {
        _ = try directory()
        let model = LibraryModel(reader: { [reader = try! seededReader()] in reader })
        await model.load()
        await model.select(.unfiled)
        try await draw("04-unfiled", model: model, waiting: Self.waiting())
    }

    func testEmptyFolder() async throws {
        _ = try directory()
        let model = LibraryModel(reader: { [reader = try! seededReader()] in reader })
        await model.load()
        await model.select(.folder("f_empty"))
        try await draw("05-empty-folder", model: model)
    }

    func testFirstRun() async throws {
        _ = try directory()
        let reader = FixtureReader()
        let model = LibraryModel(reader: { reader })
        await model.load()
        try await draw("06-first-run", model: model)
    }

    func testLoading() async throws {
        _ = try directory()
        let reader = FixtureReader()
        reader.hangs = true
        let model = LibraryModel(reader: { reader })
        let task = Task { await model.load() }
        try await draw("07-loading", model: model)
        task.cancel()
    }

    func testOffline() async throws {
        _ = try directory()
        let reader = try seededReader()
        reader.captureError = APIError.transport("The Internet connection appears to be offline.")
        let model = LibraryModel(reader: { reader })
        await model.load()
        try await draw("08-offline", model: model)
    }

    func testCannotReachMurmur() async throws {
        _ = try directory()
        let reader = try seededReader()
        reader.captureError = APIError.server(503)
        let model = LibraryModel(reader: { reader })
        await model.load()
        try await draw("09-unreachable", model: model)
    }

    func testMacNotConnected() async throws {
        _ = try directory()
        let model = LibraryModel(reader: { nil })
        await model.load()
        try await draw("10-not-connected", model: model)
    }

    // MARK: - A lecture open

    private func open(_ id: String, configure: (FixtureReader) -> Void = { _ in }) async throws -> LibraryModel {
        let reader = try seededReader()
        configure(reader)
        let model = LibraryModel(reader: { reader })
        await model.load()
        await model.select(captureId: id)
        return model
    }

    func testNote() async throws {
        _ = try directory()
        try await draw("11-note", model: try await open("c_1"))
    }

    func testTranscript() async throws {
        _ = try directory()
        let model = try await open("c_1")
        model.isShowingTranscript = true
        try await draw("13-transcript", model: model)
    }

    func testNotesBeingWritten() async throws {
        _ = try directory()
        try await draw("14-writing-up", model: try await open("c_gen"))
    }

    func testNotesFailed() async throws {
        _ = try directory()
        try await draw("15-notes-failed", model: try await open("c_fail"))
    }

    func testNewVersionFailedKeepsTheNote() async throws {
        _ = try directory()
        try await draw("16-new-version-failed", model: try await open("c_8"))
    }

    func testTranscriptOnly() async throws {
        _ = try directory()
        try await draw("17-transcript-only", model: try await open("c_to"))
    }

    func testLectureCouldNotOpen() async throws {
        _ = try directory()
        let model = try await open("c_1") { $0.detailError = APIError.server(500) }
        try await draw("18-could-not-open", model: model)
    }

    func testLectureLoading() async throws {
        _ = try directory()
        let reader = try seededReader()
        reader.hangsOnDetail = true
        let model = LibraryModel(reader: { reader })
        await model.load()
        let task = Task { await model.select(captureId: "c_1") }
        try await draw("19-lecture-loading", model: model)
        task.cancel()
    }

    func testMinimumSizeWhileWritingNotes() async throws {
        _ = try directory()
        try await draw("20-minimum-size", model: try await open("c_gen"), size: CGSize(width: 1160, height: 600))
    }

    // MARK: - Titlebar

    /// The Library draws under a transparent titlebar, and `TitlebarAboveContent` re-sorts the
    /// frame so the traffic lights are in front of the panes. This asks AppKit's own hit-testing,
    /// which is what routes a click, two things about that arrangement: a click on a traffic
    /// light reaches it, and a click on the reading pane's toolbar, whose upper part lies inside
    /// the titlebar's strip, still reaches the content rather than the titlebar.
    ///
    /// It pins what the re-sort must not break. It does not reproduce the bug the re-sort fixes:
    /// a window built here already has its titlebar last, and this passes with the re-sort
    /// removed. The covered traffic lights were only ever seen in the running app.
    ///
    /// Not gated on the snapshot directory: it writes nothing and shows nothing on screen.
    func testTheTrafficLightsAreInFrontAndTheToolbarUnderTheTitlebarStillTakesClicks() async throws {
        let size = CGSize(width: 1280, height: 800)
        let model = try await open("c_1")
        let drive = DriveSettingsModel(api: { nil }, library: { nil }, authenticate: { _, _ in nil })
        let window = UnconstrainedWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.contentViewController = NSHostingController(
            rootView: LibraryWindow(model: model, drive: drive, waiting: { [] }, refreshWaiting: {})
        )
        window.setContentSize(size)
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        window.orderFrontRegardless()
        defer {
            window.orderOut(nil)
            window.close()
        }
        try await Task.sleep(for: .milliseconds(900))

        let frame = try XCTUnwrap(window.contentView?.superview)
        let content = try XCTUnwrap(window.contentView)

        // Order: the titlebar container is after the content among the frame's subviews.
        let contentIndex = try XCTUnwrap(frame.subviews.firstIndex(of: content))
        let titlebarIndex = try XCTUnwrap(frame.subviews.lastIndex { $0.className.contains("Titlebar") })
        XCTAssertGreaterThan(titlebarIndex, contentIndex, "the content is drawn over the titlebar")

        // Each traffic light takes its own click.
        for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            let button = try XCTUnwrap(window.standardWindowButton(kind))
            let centre = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: frame)
            let hit = try XCTUnwrap(frame.hitTest(centre))
            XCTAssertTrue(hit === button || hit.isDescendant(of: button), "\(kind.rawValue) is covered by \(hit.className)")
        }

        // The reading pane's toolbar is a 64pt row at the top of the window, so the upper part of
        // each control is inside the titlebar's strip. 16pt down is inside both.
        let titlebarHeight = frame.bounds.height - window.contentLayoutRect.height
        XCTAssertGreaterThan(titlebarHeight, 16, "the probe below is no longer inside the titlebar strip")
        // The controls sit together at the trailing end: Close is the last 40pt, 20 from the edge,
        // and Regenerate is the 10pt gap and a few points further in.
        let probes: [(String, CGFloat)] = [
            ("Close this lecture", size.width - 20 - 20),
            ("Regenerate", size.width - 20 - 40 - 10 - 30),
        ]
        for (name, x) in probes {
            let point = NSPoint(x: x, y: frame.bounds.height - 16)
            let hit = try XCTUnwrap(frame.hitTest(point), name)
            XCTAssertTrue(
                hit === content || hit.isDescendant(of: content),
                "a click on \(name), 16pt from the top, lands on \(hit.className) instead of the Library's content"
            )
        }
    }
}

/// A window that keeps the size it is given. AppKit fits a titled window to the nearest screen,
/// so with a small second display attached every state was drawn at the minimum width instead of
/// the board's 1280.
private final class UnconstrainedWindow: NSWindow {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}
