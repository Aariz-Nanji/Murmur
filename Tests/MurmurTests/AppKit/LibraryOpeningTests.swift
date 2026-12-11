import XCTest
@testable import MurmurCore
@testable import MurmurKit

/// A recent card in the popover opens *that* lecture in the Library (finding 5).
@MainActor
final class LibraryOpeningTests: XCTestCase {

    private actor Reader: LibraryReading {
        let captures: [CaptureSummary]
        /// While true, the All lectures list does not answer: a slow request.
        private var holdsAllLectures = false
        private var held: [CheckedContinuation<Void, Never>] = []
        init(captures: [CaptureSummary]) { self.captures = captures }
        func holdAllLectures() { holdsAllLectures = true }
        func answerAllLectures() {
            holdsAllLectures = false
            held.forEach { $0.resume() }
            held = []
        }
        func listFolders() async throws -> [Folder] { [] }
        func listCaptures(in filter: FolderFilter) async throws -> [CaptureSummary] {
            if case .all = filter, holdsAllLectures {
                await withCheckedContinuation { held.append($0) }
            }
            switch filter {
            case .all: return captures
            default: return captures.filter { $0.folderId == filter.queryValue }
            }
        }
        func fetchCapture(id: String) async throws -> CaptureDetail {
            CaptureDetail(
                id: id, type: .lecture, title: "Lecture \(id)", startedAt: Date(timeIntervalSince1970: 0),
                durationSeconds: 60, status: "ready", hasNotes: false, noteFailure: nil, folderId: nil,
                transcript: nil, bookmarks: [], notes: []
            )
        }
        func regenerateNotes(captureId: String) async throws -> RegenerationRequest {
            RegenerationRequest(model: "premium", alreadyRunning: false)
        }
    }

    private static func summary(_ id: String, folder: String?) -> CaptureSummary {
        CaptureSummary(
            id: id, type: .lecture, title: "Lecture \(id)", startedAt: Date(timeIntervalSince1970: 0),
            durationSeconds: 60, status: "ready", hasNotes: true, noteSummary: nil, folderId: folder
        )
    }

    func testOpeningALectureSelectsIt() async {
        let reader = Reader(captures: [Self.summary("cap_1", folder: nil), Self.summary("cap_2", folder: nil)])
        let model = LibraryModel(reader: { reader })
        await model.load()

        await WindowPresenter.open(captureId: "cap_2", in: model)

        XCTAssertEqual(model.selectedCaptureId, "cap_2")
        XCTAssertEqual(model.selection, .all)
    }

    /// The window was left on another folder: the lecture is opened under All lectures rather than
    /// under a heading it is not in.
    func testALectureOutsideTheShownFolderIsOpenedUnderAllLectures() async {
        let reader = Reader(captures: [Self.summary("cap_m", folder: "f_math"), Self.summary("cap_p", folder: "f_phys")])
        let model = LibraryModel(reader: { reader })
        await model.load()
        await model.select(.folder("f_phys"))

        await WindowPresenter.open(captureId: "cap_m", in: model)

        XCTAssertEqual(model.selection, .all)
        XCTAssertEqual(model.selectedCaptureId, "cap_m")
    }

    func testALectureInTheShownFolderKeepsTheFolder() async {
        let reader = Reader(captures: [Self.summary("cap_m", folder: "f_math"), Self.summary("cap_p", folder: "f_phys")])
        let model = LibraryModel(reader: { reader })
        await model.load()
        await model.select(.folder("f_phys"))

        await WindowPresenter.open(captureId: "cap_p", in: model)

        XCTAssertEqual(model.selection, .folder("f_phys"))
        XCTAssertEqual(model.selectedCaptureId, "cap_p")
    }

    // MARK: - Ordering (review item 3)

    private func waitUntil(_ condition: @MainActor () -> Bool, timeout: TimeInterval = 2) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    private static func isLoaded(_ model: LibraryModel, _ id: String) -> Bool {
        if case .loaded(let detail) = model.detail { return detail.id == id }
        return false
    }

    /// The note is asked for at once; it does not queue behind the All lectures list.
    func testASlowLectureListDoesNotDelayTheNote() async {
        let reader = Reader(captures: [Self.summary("cap_m", folder: "f_math"), Self.summary("cap_p", folder: "f_phys")])
        let model = LibraryModel(reader: { reader })
        await model.load()
        await model.select(.folder("f_phys"))
        await reader.holdAllLectures()

        let opening = Task { await WindowPresenter.open(captureId: "cap_m", in: model) }
        await waitUntil { Self.isLoaded(model, "cap_m") }

        XCTAssertEqual(model.selection, .all)
        XCTAssertEqual(model.selectedCaptureId, "cap_m")
        XCTAssertTrue(Self.isLoaded(model, "cap_m"), "the note waited for the lecture list")

        await reader.answerAllLectures()
        await opening.value
        XCTAssertEqual(model.selectedCaptureId, "cap_m")
        if case .loaded(let captures) = model.captures {
            XCTAssertEqual(captures.map(\.id), ["cap_m", "cap_p"])
        } else {
            XCTFail("the All lectures list never arrived")
        }
    }

    /// A lecture clicked in the window while the list was still on its way is the newer choice.
    func testALectureChosenMeanwhileIsNotOverridden() async {
        let reader = Reader(captures: [Self.summary("cap_m", folder: "f_math"), Self.summary("cap_p", folder: "f_phys")])
        let model = LibraryModel(reader: { reader })
        await model.load()
        await model.select(.folder("f_phys"))
        await reader.holdAllLectures()

        let opening = Task { await WindowPresenter.open(captureId: "cap_m", in: model) }
        await waitUntil { model.selection == .all }
        try? await Task.sleep(for: .milliseconds(50))
        await model.select(captureId: "cap_p")

        await reader.answerAllLectures()
        await opening.value
        XCTAssertEqual(model.selectedCaptureId, "cap_p", "the earlier request overrode a newer selection")
        XCTAssertTrue(Self.isLoaded(model, "cap_p"))
    }

    /// Two recent cards clicked one after the other end on the second.
    func testTheLatestOfTwoRequestsWins() async {
        let reader = Reader(captures: [
            Self.summary("cap_m", folder: "f_math"), Self.summary("cap_c", folder: "f_chem"),
            Self.summary("cap_p", folder: "f_phys"),
        ])
        let model = LibraryModel(reader: { reader })
        await model.load()
        await model.select(.folder("f_phys"))
        await reader.holdAllLectures()

        let first = Task { await WindowPresenter.open(captureId: "cap_m", in: model) }
        let second = Task { await WindowPresenter.open(captureId: "cap_c", in: model) }
        await waitUntil { Self.isLoaded(model, "cap_c") }
        try? await Task.sleep(for: .milliseconds(50))

        await reader.answerAllLectures()
        await first.value
        await second.value
        XCTAssertEqual(model.selection, .all)
        XCTAssertEqual(model.selectedCaptureId, "cap_c", "the earlier request won")
        XCTAssertTrue(Self.isLoaded(model, "cap_c"))
    }
}
