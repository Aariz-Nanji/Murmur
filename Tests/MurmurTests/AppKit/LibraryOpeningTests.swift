import XCTest
@testable import MurmurCore
@testable import MurmurKit

/// A recent card in the popover opens *that* lecture in the Library (finding 5).
@MainActor
final class LibraryOpeningTests: XCTestCase {

    private actor Reader: LibraryReading {
        let captures: [CaptureSummary]
        init(captures: [CaptureSummary]) { self.captures = captures }
        func listFolders() async throws -> [Folder] { [] }
        func listCaptures(in filter: FolderFilter) async throws -> [CaptureSummary] {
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
}
