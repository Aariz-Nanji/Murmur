import Foundation
import MurmurKit
import Observation

/// What one pane knows, and whether it knows it yet.
///
/// Four cases and not an optional with a flag beside it: `.idle` and `.loading` are different
/// screens, and `.loaded([])` and `.failed` are *very* different screens — "this folder is empty"
/// against "something is broken" — which is the distinction a `[Folder]?` cannot carry.
public enum Load<Value: Equatable & Sendable>: Equatable, Sendable {
    case idle
    case loading
    case loaded(Value)
    case failed(String)

    public var value: Value? {
        if case .loaded(let value) = self { return value }
        return nil
    }

    public var isLoaded: Bool {
        if case .loaded = self { return true }
        return false
    }

    /// The reason, in a sentence meant to be shown, or nil when nothing is wrong.
    public var failure: String? {
        if case .failed(let message) = self { return message }
        return nil
    }
}

/// Which slice of the library the window is showing.
///
/// Two cases, not three: `FolderFilter` offers `.unfiled` and the artboard does not draw a row for
/// it. Unfiled lectures are still reachable through `All lectures`, and a sidebar row that most
/// users would never have anything in is a row that only has to be explained.
public enum LibrarySelection: Equatable, Hashable, Sendable {
    case all
    /// Lectures in no folder. Design D lists it under `All lectures`.
    case unfiled
    case folder(String)

    /// The wire filter. `.all` maps to `.all`, whose `queryValue` is **nil** — the parameter is
    /// omitted entirely. An empty `?folderId=` is `400 invalid_folder_id`, which is why this goes
    /// through `FolderFilter` rather than through a `String?`.
    public var filter: FolderFilter {
        switch self {
        case .all: return .all
        case .unfiled: return .unfiled
        case .folder(let id): return .folder(id)
        }
    }
}

/// Whether the Transcript control can be pressed, and what to say when it cannot.
///
/// The reason travels with the unavailability because the control is **disabled rather than
/// hidden**: a control that disappears says nothing about why, and "still syncing" and "there
/// isn't one" are different answers to the same click.
public enum TranscriptAvailability: Equatable, Sendable {
    case available
    case unavailable(String)

    public var isAvailable: Bool { self == .available }

    public var reason: String? {
        if case .unavailable(let reason) = self { return reason }
        return nil
    }
}

/// What has happened to the Regenerate button.
///
/// `alreadyRunning` is its own case rather than a flag on `.queued`, because it is the one answer
/// that must **latch**: with a job already in flight the button has to stop offering, or the next
/// press costs another round trip to be told the same thing.
public enum Regeneration: Equatable, Sendable {
    case idle
    case requesting
    case queued(String)
    case alreadyRunning(String)
    case failed(String)

    /// The sentence to show beside the button, or nil when there is nothing to say.
    public var note: String? {
        switch self {
        case .idle: return nil
        case .requesting: return "Asking for a new version…"
        case .queued(let note), .alreadyRunning(let note), .failed(let note): return note
        }
    }
}

/// One row of the folder sidebar.
///
/// A flat value rather than a `Folder?`, so the pinned `All lectures` row and a real folder are
/// the same shape to the view — which is what stops the sidebar from being an `if` around two
/// nearly identical row bodies. `tint` nil and `count` nil are both specific to that first row and
/// both deliberate; see `LibraryModel.sidebarRows`.
public struct SidebarRow: Equatable, Sendable, Identifiable {
    public let id: String
    public let title: String
    /// The colour of the 9×9 square. Nil for `All lectures`, which the artboard draws as a muted
    /// neutral square rather than in any folder's colour — it is a view of the library, not a
    /// seventh folder.
    public let tint: FolderTint?
    /// The server-computed `captureCount`. Nil for `All lectures`, for which no call returns one.
    public let count: Int?
    public let selection: LibrarySelection
}

/// The lecture list's heading: a name, and a count when there honestly is one.
public struct ListHeading: Equatable, Sendable {
    public let title: String
    public let count: Int?

    public init(title: String, count: Int?) {
        self.title = title
        self.count = count
    }
}

/// Everything the Library window knows, and the only place in it that can be tested.
///
/// **This file must not import SwiftUI**, and the reason is testability rather than taste.
/// `Scripts/run-tests.sh` compiles its `SOURCES` list into one flat module; a model whose state is
/// expressed in `Color` or in SwiftUI property wrappers is a model nothing checks, which is the
/// same argument that put `CaptureCardText` and `NoteSectionOrder` in MurmurKit. `@Observable`
/// comes from `Observation` and is fine — `MeetingWatcher` is already in `SOURCES` and already
/// uses it.
///
/// ### Three load states, not one
///
/// A folder list that arrives while the capture list fails must leave the sidebar usable. One
/// spinner for the whole window turns a partial outage into a blank screen, and the Mac in a
/// lecture hall is frequently offline — so this is the common path rather than an edge case.
///
/// ### No cache
///
/// The window fetches on open. That is one well-understood round trip rather than a cache that can
/// disagree with the server; a cache is worth designing once there is something to reconcile it
/// against, and today it would only add a way for the Mac to show a note that no longer exists.
@Observable
@MainActor
public final class LibraryModel {

    /// What to say when this Mac has never been registered.
    ///
    /// A `static` so the test and the model cannot disagree about the wording, and so the sentence
    /// names the one thing the user can do about it.
    public static let notConnected = "This Mac is not connected to Murmur. Register it in Settings."

    public private(set) var folders: Load<[Folder]> = .idle
    public private(set) var captures: Load<[CaptureSummary]> = .idle
    public private(set) var detail: Load<CaptureDetail> = .idle

    public private(set) var selection: LibrarySelection = .all
    public private(set) var selectedCaptureId: String?
    public private(set) var regeneration: Regeneration = .idle

    /// Whether the detail pane is showing the transcript instead of the note.
    ///
    /// **A toggle, not a sheet.** It swaps the body in the same column with the header and toolbar
    /// unchanged: a note and its transcript are two readings of one thing, and a modal over the top
    /// makes comparing them a sequence of dismissals. Reset by every selection change, because
    /// "show me the transcript" is a question about the lecture the user was reading.
    public var isShowingTranscript = false

    /// Asked per call rather than stored, so enrolling and signing out both take effect at once.
    ///
    /// A client built once at init would memoise whichever answer the Keychain gave the first time
    /// the window opened — `nil` for ever if that was before enrolment. `AppState.meetingSync`
    /// carries the long version of this argument; the symptom there was lectures with nowhere
    /// durable to go, and here it is a window that is permanently not connected.
    private let reader: @MainActor () -> (any LibraryReading)?

    /// The in-flight detail fetch, so the next selection can cancel it.
    ///
    /// `@ObservationIgnored` because nothing on screen depends on *which* task this is, and a
    /// stored property `@Observable` is watching must not be written while a view is being drawn.
    @ObservationIgnored private var detailTask: Task<Void, Never>?

    /// Where the open lecture already is in Google Drive: the export popover's "In Drive" line.
    ///
    /// `.idle` until asked for. Fetched when the popover opens, not on every selection, so reading
    /// lectures costs no extra call for someone who never exports.
    public private(set) var exportLocations: Load<[CaptureExportLocation]> = .idle

    /// Moves with `driveAccountChanged()`. A locations reply is published only if it is still the
    /// same lecture *and* the same account it was asked for under.
    @ObservationIgnored private var driveAccountGeneration = 0

    /// The Drive client, asked per call for the reason `reader` is.
    private let drive: @MainActor () -> (any DriveExporting)?

    /// `drive` defaults to the reader itself when it is also a Drive client, which
    /// `MurmurAPIClient` is, so production needs no second closure and the library tests' fake
    /// reader (which is not one) leaves Drive out entirely.
    public init(
        reader: @escaping @MainActor () -> (any LibraryReading)?,
        drive: (@MainActor () -> (any DriveExporting)?)? = nil
    ) {
        self.reader = reader
        self.drive = drive ?? { reader() as? any DriveExporting }
    }

    // MARK: - Fetching

    /// Both lists, at once and independently.
    ///
    /// Concurrent rather than two sequential awaits, because a slow folder list must not delay the
    /// lectures — that independence is the whole point of the three load states, so it is built in
    /// here rather than relied upon. Neither call throws: each one lands its own outcome in its own
    /// `Load`, which is what actually keeps one pane's outage out of the other.
    ///
    /// `async let` and not two unstructured `Task`s: as child tasks the two fetches have finished
    /// when this returns, so a caller can await the whole refresh — `onShow` awaits it before
    /// re-reading the open lecture — and they inherit the caller's cancellation. Production's
    /// caller is an unstructured `Task` in `WindowPresenter`'s `onShow` that nothing cancels, which
    /// is fine because this model lives for the process; the cancellation half is pinned by a test
    /// so that a caller that does cancel never leaves a fetch writing into the model.
    public func load() async {
        async let folders: Void = reloadFolders()
        async let captures: Void = reloadCaptures()
        _ = await (folders, captures)
    }

    /// The sidebar. What Retry calls when the sidebar is the pane that failed.
    public func reloadFolders() async {
        guard let reader = reader() else {
            folders = .failed(Self.notConnected)
            return
        }
        folders = .loading
        do {
            folders = .loaded(try await reader.listFolders())
        } catch {
            folders = .failed(Self.message(for: error))
        }
    }

    /// The lecture list for whatever is selected. What Retry calls when the list is the pane that
    /// failed.
    ///
    /// Guarded against a stale write for the same reason the detail fetch is: a slow response for
    /// MATH must not land in a window that has moved to PHYS.
    public func reloadCaptures() async {
        guard let reader = reader() else {
            captures = .failed(Self.notConnected)
            return
        }
        let requested = selection
        captures = .loading
        do {
            let items = try await reader.listCaptures(in: requested.filter)
            guard requested == selection else { return }
            captures = .loaded(items)
        } catch {
            guard requested == selection else { return }
            captures = .failed(Self.message(for: error))
        }
    }

    // MARK: - Selection

    /// Show a different folder, or everything.
    ///
    /// Clears the open lecture first. Keeping it would draw a MATH note under a PHYS heading —
    /// a window lying about what is on screen — and the lecture is not in the new list anyway.
    public func select(_ selection: LibrarySelection) async {
        guard selection != self.selection else { return }
        self.selection = selection
        await select(captureId: nil)
        await reloadCaptures()
    }

    /// Open a lecture, or close the one that is open.
    ///
    /// **The check on arrival is what decides which lecture wins.** `selectedCaptureId ==
    /// captureId` on the way back drops a response that was already on the wire: clicking three
    /// lectures quickly must end on the third, and without that check the slowest response wins,
    /// which looks like the window picking a lecture at random.
    ///
    /// `detailTask?.cancel()` does **not** decide that outcome, and the comment this replaces
    /// claimed it did. A fetch that has already reached the network answers anyway — the arrival
    /// check is what ignores it. The cancel earns its line by abandoning the work rather than by
    /// picking the winner: `URLSession` stops a transfer nobody is waiting for any more.
    /// `LibraryModelTests` asserts the abandoned fetch really does observe cancellation, so
    /// deleting the line is a test failure rather than a silent extra download per click.
    public func select(captureId: String?) async {
        detailTask?.cancel()
        detailTask = nil
        selectedCaptureId = captureId
        isShowingTranscript = false
        regeneration = .idle
        exportLocations = .idle

        guard let captureId else {
            detail = .idle
            return
        }
        guard let reader = reader() else {
            detail = .failed(Self.notConnected)
            return
        }

        detail = .loading
        let task = Task { @MainActor [weak self] in
            do {
                let fetched = try await reader.fetchCapture(id: captureId)
                guard let self, self.selectedCaptureId == captureId else { return }
                self.detail = .loaded(fetched)
            } catch {
                guard let self, self.selectedCaptureId == captureId else { return }
                self.detail = .failed(Self.message(for: error))
            }
        }
        detailTask = task
        await task.value
    }

    // MARK: - Regenerate

    /// Whether the button can be pressed.
    ///
    /// False for every state in which a job is or may be in flight, which is what makes
    /// `.alreadyRunning` latch.
    public var canRegenerate: Bool {
        guard detail.isLoaded else { return false }
        switch regeneration {
        case .idle, .failed: return true
        case .requesting, .queued, .alreadyRunning: return false
        }
    }

    /// Ask for a new set of notes, once.
    ///
    /// **One refetch, and no polling.** Generation takes minutes; the result is visible on the next
    /// fetch or the next open. Polling is a parameter later, not a redesign, and a spinner that
    /// runs for four minutes is not a better answer than a sentence.
    public func regenerate() async {
        guard canRegenerate, let captureId = selectedCaptureId else { return }
        guard let reader = reader() else {
            regeneration = .failed(Self.notConnected)
            return
        }

        regeneration = .requesting
        // Both branches check the lecture on arrival, as every other fetch here does.
        // `select(captureId:)` resets `regeneration`, and an answer for A written after the user
        // moved to B would tell B a version is coming that it never asked for — and, since
        // `.queued` latches, leave B's button disabled.
        do {
            let request = try await reader.regenerateNotes(captureId: captureId)
            guard selectedCaptureId == captureId else { return }
            if request.alreadyRunning {
                regeneration = .alreadyRunning("A new version is already on the way.")
            } else if let model = request.model {
                regeneration = .queued("A new version is coming, on \(model).")
            } else {
                // A deployment older than the field answers 202 with neither. Queued, model
                // unknown — which is what the phone assumed before the field existed.
                regeneration = .queued("A new version is coming.")
            }
            await refreshDetail()
        } catch {
            guard selectedCaptureId == captureId else { return }
            regeneration = .failed(Self.message(for: error))
        }
    }

    /// Re-read the open lecture when the window is shown again.
    ///
    /// The model lives for the process and `load()` refreshes only the two lists, so a reopened
    /// window would otherwise draw the note it was closed on — and a Regenerate that finished in
    /// between, which the spec promises is "visible on the next open", would not be.
    ///
    /// A `.loaded` note goes through `refreshDetail()`, which keeps the transcript toggle and the
    /// regeneration note: reopening the window is not choosing a lecture, and resetting either
    /// would undo what the user had on. A `.failed` one goes through `select(captureId:)`, because
    /// there is nothing to keep and the pane must not greet the user with an old failure. A
    /// `.loading` one is left to the fetch already running.
    public func refreshOpenLecture() async {
        guard let captureId = selectedCaptureId else { return }
        switch detail {
        case .loaded: await refreshDetail()
        case .failed: await select(captureId: captureId)
        case .idle, .loading: return
        }
    }

    /// Re-read the open lecture without disturbing the selection or the regeneration note.
    ///
    /// Not `select(captureId:)`, which resets both — calling it here would wipe the sentence the
    /// user is being shown by the button they just pressed.
    ///
    /// The empty `catch` is deliberate and is the only one in this file: the regenerate itself
    /// succeeded, so reporting a failed refetch as a failure would tell the user their press did
    /// not work when it did. The pane keeps the note they are reading, and the next open re-reads
    /// it through `refreshOpenLecture()`. The same reasoning holds there: a reopen that cannot
    /// reach the server keeps the note on screen rather than replacing it with an error.
    private func refreshDetail() async {
        guard let captureId = selectedCaptureId, let reader = reader() else { return }
        do {
            let fetched = try await reader.fetchCapture(id: captureId)
            guard selectedCaptureId == captureId else { return }
            detail = .loaded(fetched)
        } catch {
            // Intentionally ignored. See above.
        }
    }

    // MARK: - Google Drive

    /// The Mac's account or its Google Drive changed (`DriveSettingsModel.accountGeneration`
    /// moved). The open lecture's locations were the account before's, so they go, and a reply
    /// asked for under that account is dropped when it arrives.
    public func driveAccountChanged() {
        driveAccountGeneration += 1
        exportLocations = .idle
    }

    /// The open lecture's Drive locations. What the export popover calls when it opens, and again
    /// after an export finishes. Checked on arrival like every other fetch here.
    public func refreshExportLocations() async {
        guard let captureId = selectedCaptureId else {
            exportLocations = .idle
            return
        }
        guard let drive = drive() else {
            exportLocations = .failed(Self.notConnected)
            return
        }
        if !exportLocations.isLoaded { exportLocations = .loading }
        let generation = driveAccountGeneration
        do {
            let locations = try await drive.captureExports(captureId: captureId)
            guard selectedCaptureId == captureId, driveAccountGeneration == generation else { return }
            exportLocations = .loaded(locations)
        } catch {
            guard selectedCaptureId == captureId, driveAccountGeneration == generation else { return }
            exportLocations = .failed(Self.message(for: error))
        }
    }

    /// The open lecture's folder, when there is one and the sidebar has it: what the single
    /// export's default destination is worked out from.
    public var selectedFolderId: String? {
        detail.value?.folderId
    }

    // MARK: - What the panes draw

    /// `All lectures`, then every folder.
    ///
    /// **`All lectures` carries no count.** No call returns one: summing `captureCount` across
    /// folders omits unfiled captures, and counting the loaded page is the mistake `Folder`'s doc
    /// comment warns about — a 500-lecture library reported as however many made this page. The
    /// artboard's `32` under the wordmark and `32` on the row are both dropped for that reason.
    ///
    /// Tint comes from `displayTint`, **never** from the optional `tint`. A view that reaches for
    /// the optional has to remember the fallback, and the one that forgets paints a coloured folder
    /// as unfiled.
    public var sidebarRows: [SidebarRow] {
        var rows = [SidebarRow(
            id: "all", title: "All lectures", tint: nil, count: nil, selection: .all
        )]
        rows += (folders.value ?? []).map { folder in
            SidebarRow(
                id: folder.id, title: folder.name, tint: folder.displayTint,
                count: folder.captureCount, selection: .folder(folder.id)
            )
        }
        return rows
    }

    /// The `Unfiled` row Design D draws between `All lectures` and the folders.
    ///
    /// Its own property rather than a member of `sidebarRows`, which stays `All lectures` plus
    /// what the server sent. `.none` is the unfiled tint (lilac in D), and there is no count
    /// because no call returns one.
    public var unfiledRow: SidebarRow {
        SidebarRow(
            id: "unfiled", title: LibraryStateText.unfiled, tint: FolderTint.none, count: nil,
            selection: .unfiled
        )
    }

    /// The lecture list's heading.
    ///
    /// A folder's count is the server's `captureCount` and is honest; `All lectures` has none, for
    /// the reason above. The `"Lectures"` fallback covers a selected folder the sidebar cannot
    /// name because the folder list failed — unreachable through the UI today, since a failed
    /// sidebar has no folder rows to click.
    public var listHeading: ListHeading {
        switch selection {
        case .all:
            return ListHeading(title: "All lectures", count: nil)
        case .unfiled:
            // No count: no call returns the number of unfiled lectures.
            return ListHeading(title: LibraryStateText.unfiled, count: nil)
        case .folder(let id):
            let folder = folders.value?.first { $0.id == id }
            return ListHeading(title: folder?.name ?? "Lectures", count: folder?.captureCount)
        }
    }

    /// Whether the Transcript control can be pressed, and what to say when it cannot.
    ///
    /// One switch over all four load states, because every one of them is a different sentence and
    /// a control that is disabled without saying why is the thing this type exists to prevent.
    ///
    /// With a lecture open, `CaptureDetail.transcript` is null while a capture is still syncing
    /// *and* for a capture whose transcript never arrived, so the status is what separates "on its
    /// way" from "there isn't one".
    ///
    /// With no lecture open there are still two cases, and conflating them was a bug: a detail
    /// pane that is `.loading` must not say "Open a lecture", because the user has just opened one
    /// and is waiting. `.failed` hands back the load failure itself — the reason the transcript is
    /// out of reach is that the lecture did not open, and that sentence already names why.
    public var transcript: TranscriptAvailability {
        switch detail {
        case .idle:
            return .unavailable("Open a lecture to read its transcript.")
        case .loading:
            return .unavailable("Still opening this lecture.")
        case .failed(let message):
            return .unavailable(message)
        case .loaded(let detail):
            if detail.transcript != nil { return .available }
            switch detail.status {
            case "syncing", "transcribing":
                return .unavailable("The transcript has not arrived from this lecture yet.")
            default:
                return .unavailable("This lecture has no transcript.")
            }
        }
    }

    /// The name of the folder a capture is filed in, or nil for unfiled — and nil, too, while the
    /// folder list has not arrived, which is why every caller treats a missing name as "unfiled"
    /// and draws one component fewer rather than a placeholder.
    public func folderName(for folderId: String?) -> String? {
        guard let folderId else { return nil }
        return folders.value?.first { $0.id == folderId }?.name
    }

    /// The tint a lecture's card is drawn in: its folder's, and nothing else decides it.
    ///
    /// The folder's `displayTint` when the folder list has it. When the list has not arrived or
    /// failed, the tint derived from the id, which is what an unchosen folder shows anyway; never
    /// the unfiled tint for a lecture that is filed. `.none` only for a lecture with no folder.
    public func folderTint(for folderId: String?) -> FolderTint {
        guard let folderId, !folderId.isEmpty else { return .none }
        return folders.value?.first { $0.id == folderId }?.displayTint
            ?? FolderTint.forFolder(id: folderId)
    }

    /// Whether a failure is this Mac never having been registered, as opposed to the network.
    ///
    /// The load states carry a sentence, not a cause, and this model writes that sentence itself,
    /// so comparing against it is exact.
    public static func isNotConnected(_ failure: String?) -> Bool {
        failure == notConnected
    }

    /// Whether a set of notes is being written for the open lecture right now: one this window
    /// asked for, or one the server reports. What the Regenerate button's title reads.
    public var isWritingNotes: Bool {
        switch regeneration {
        case .requesting, .queued, .alreadyRunning: return true
        case .idle, .failed: break
        }
        return detail.value?.status == "generating"
    }

    /// A sentence to show, from an error.
    ///
    /// `APIError.errorDescription` where there is one, because those sentences name the reason and
    /// say whether it will retry — which is the whole content of a Retry pane.
    private static func message(for error: any Error) -> String {
        (error as? APIError)?.errorDescription ?? error.localizedDescription
    }
}
