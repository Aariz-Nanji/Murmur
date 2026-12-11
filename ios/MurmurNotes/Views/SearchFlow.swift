import Foundation

/// What the Search screen shows and what a result does, kept free of SwiftUI and MurmurKit so
/// `MurmurNotesTests` (no host app) compiles this file directly.
enum SearchFlow {

    enum Mode: Equatable, Sendable {
        /// Nothing typed and no folder chosen: Recent and "Search in a folder".
        case entry
        /// A folder chosen and nothing typed: that folder's lectures.
        case folderContents
        /// Two or more characters: the matches (within the folder, if one is chosen).
        case results
    }

    static func mode(settledQuery: String, hasScope: Bool) -> Mode {
        if DetailSearch.isSearchable(settledQuery) { return .results }
        return hasScope ? .folderContents : .entry
    }

    /// A result was activated, by tap, VoiceOver or Switch Control alike.
    enum Activation: Equatable, Sendable {
        case lecture(id: String)
        case folder(id: String)
    }

    struct Outcome: Equatable, Sendable {
        var recents: [String]
        /// The folder to search in, when a folder was chosen.
        var scopeFolderId: String?
        /// The field's new text, when it changes.
        var query: String?
        /// The lecture to open, with the query it was found by.
        var openLectureId: String?
        var openQuery: String?
    }

    /// Every result saves the search that found it, then does its own thing: a lecture opens with
    /// its matches highlighted, a folder becomes the scope and its lectures are shown.
    static func activate(_ activation: Activation, settledQuery: String, recents: [String]) -> Outcome {
        let saved = remembering(settledQuery, in: recents)
        switch activation {
        case .lecture(let id):
            return Outcome(recents: saved, scopeFolderId: nil, query: nil, openLectureId: id, openQuery: settledQuery)
        case .folder(let id):
            return Outcome(recents: saved, scopeFolderId: id, query: "", openLectureId: nil, openQuery: nil)
        }
    }

    /// The last three searches, newest first, without repeats (case ignored).
    static func remembering(_ term: String, in recents: [String]) -> [String] {
        let trimmed = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard DetailSearch.isSearchable(trimmed) else { return recents }
        return Array(([trimmed] + recents.filter { $0.caseInsensitiveCompare(trimmed) != .orderedSame }).prefix(3))
    }
}

/// The whole-library snapshot Search looks through, kept current while Search is open.
///
/// Three rules, each one a way a wrong pool reached the screen:
///
///  * **Only a successful fetch of the whole library replaces the rows.** A fetch that failed
///    says so (`nil`) and the last good rows stay; the Library's rows for the folder on screen
///    are a fallback only until there is a first good answer, never a result.
///  * **An answer asked before a change is not taken.** `invalidate()` and `apply(_:edit:)` are
///    recorded while a fetch is running; that fetch's answer is `.outdated` and its caller asks
///    again. A burst of changes during one fetch is one more fetch.
///  * **What the server confirmed on this phone is applied at once**, from `CaptureMutations`:
///    a delete is never offered again (not from a late answer, not from the fallback), and a
///    move or rename rewrites the row, so they hold even if every later fetch fails.
struct SearchSnapshot<Row: Identifiable> where Row.ID == String {
    private(set) var rows: [Row]?
    private var generation = 0
    /// How many changes have been noted. A fetch begun before the latest asked too early.
    private var revision = 0
    /// The generation of the fetch in flight, if there is one.
    private var fetching: Int?
    private var removed: Set<String> = []
    /// How far into `CaptureMutations` this snapshot has read.
    private var cursor = 0

    struct Ticket: Equatable, Sendable {
        let generation: Int
        let revision: Int
    }

    enum Outcome: Equatable, Sendable {
        /// The rows are now the fetched ones.
        case taken
        /// The fetch failed. The rows are what they were.
        case failed
        /// Something changed after the fetch began. Nothing taken: begin again.
        case outdated
        /// A newer fetch has begun. Nothing taken, and nothing to do.
        case superseded
    }

    /// Call before fetching; hand the result to `publish(_:for:)`.
    mutating func beginFetch() -> Ticket {
        generation += 1
        fetching = generation
        return Ticket(generation: generation, revision: revision)
    }

    /// Something changed and nothing says what (a `SyncActivity` event, a lecture screen
    /// closing). Returns the ticket for the fetch the caller must now make, or nil when one is
    /// already running: that one will find its answer outdated and ask again.
    mutating func invalidate() -> Ticket? {
        revision += 1
        return fetching == nil ? beginFetch() : nil
    }

    /// `fetched` is the whole library, or nil when the fetch failed.
    @discardableResult
    mutating func publish(_ fetched: [Row]?, for ticket: Ticket) -> Outcome {
        guard ticket.generation == generation else { return .superseded }
        fetching = nil
        guard let fetched else { return .failed }
        guard ticket.revision == revision else { return .outdated }
        rows = fetched.filter { !removed.contains($0.id) }
        return .taken
    }

    /// A change the server confirmed. `edit` gives the row as a move or rename leaves it.
    mutating func apply(_ mutation: CaptureMutation, edit: (Row, CaptureMutation) -> Row) {
        revision += 1
        switch mutation {
        case .removed(let id):
            removed.insert(id)
            rows?.removeAll { $0.id == id }
        case .moved(let id, _), .renamed(let id, _):
            rows = rows?.map { $0.id == id ? edit($0, mutation) : $0 }
        }
    }

    /// Apply everything in `log` this snapshot has not read yet. Call before a fetch begins and
    /// before its answer is published.
    @MainActor
    mutating func catchUp(with log: CaptureMutations, edit: (Row, CaptureMutation) -> Row) {
        let unread = log.read(from: cursor)
        cursor = unread.next
        for mutation in unread.mutations { apply(mutation, edit: edit) }
    }

    /// What to search: the snapshot when there is one, else `fallback`, minus confirmed deletions.
    func pool(fallback: [Row]) -> [Row] {
        (rows ?? fallback).filter { !removed.contains($0.id) }
    }
}
