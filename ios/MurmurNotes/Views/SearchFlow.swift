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
/// What it guarantees (`SearchFlowTests`, "The library snapshot"):
///
///  * **Only a successful fetch of the whole library, begun after the last known change, sets
///    the rows.** `publish` takes nothing else.
///  * **A failed fetch changes no row.** It ends that fetch and nothing more: the last good rows
///    stay, and before there are any, the pool is the Library's rows (below).
///  * **A change during a fetch is never dropped.** `invalidate()` and `catchUp` advance the
///    revision at once. The fetch in flight then answers `.outdated` *whether it succeeded or
///    failed*, and its caller fetches again; that attempt was begun after the change, so if it
///    fails it is `.failed` and the loop ends. One extra fetch per burst of changes.
///  * **One fetch loop at a time.** `invalidate()` hands out a ticket only when none is in
///    flight; a ticket overtaken by a newer `beginFetch()` is `.superseded` and does nothing.
///  * **What this phone confirmed is in the pool the moment it is logged, each change once, in
///    order — with no call needed here.** `pool` is the only way out, and it applies every
///    logged mutation its source does not reflect yet: to the rows, what `catchUp` has not
///    folded in; to the fallback (the Library's on-screen rows), what the Library's rows do not
///    reflect. The log is observable, so a body that reads `pool` is evaluated again on every
///    post. `catchUp` only folds the same mutations into the rows and outdates the fetch in
///    flight.
///  * **Nothing of unknown age, and nothing of another account, is served.** If the log has
///    dropped mutations a source had not had applied, or the account changed
///    (`CaptureMutations`, "One account"), that source is not used by `pool`, and `catchUp`
///    forgets the rows and outdates the fetch in flight.
///  * **Bounded.** It holds the rows, a cursor and three integers; no history of its own.
struct SearchSnapshot<Row: Identifiable> where Row.ID == String {
    private(set) var rows: [Row]?
    private var generation = 0
    /// How many changes have been noted. A fetch begun before the latest asked too early.
    private var revision = 0
    /// The generation of the fetch in flight, if there is one.
    private var fetching: Int?
    /// Where `rows` are in `CaptureMutations`: every mutation before it is folded in. Nil until
    /// the first `catchUp`, which starts it at the log's end (there are no rows then).
    private var cursor: CaptureMutations.Cursor?

    struct Ticket: Equatable, Sendable {
        let generation: Int
        let revision: Int
    }

    enum Outcome: Equatable, Sendable {
        /// The rows are now the fetched ones.
        case taken
        /// The fetch failed, and nothing changed while it ran. The rows are what they were.
        case failed
        /// Something changed after the fetch began. Nothing taken, whatever it answered: begin
        /// again.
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
    /// already running: that one will answer `.outdated` and its caller asks again.
    mutating func invalidate() -> Ticket? {
        revision += 1
        return fetching == nil ? beginFetch() : nil
    }

    /// `fetched` is the whole library, or nil when the fetch failed.
    @discardableResult
    mutating func publish(_ fetched: [Row]?, for ticket: Ticket) -> Outcome {
        guard ticket.generation == generation else { return .superseded }
        fetching = nil
        // Before looking at the answer: a change that arrived while this fetch ran was told
        // "the one in flight will ask again", and that holds when the fetch failed too.
        guard ticket.revision == revision else { return .outdated }
        guard let fetched else { return .failed }
        rows = fetched
        return .taken
    }

    /// Fold everything in `log` not yet folded into the rows, in order, each once, and outdate
    /// the fetch in flight if there was anything. Call before a fetch begins and before its
    /// answer is published. `edit` gives a row as a move or rename leaves it.
    @MainActor
    mutating func catchUp(with log: CaptureMutations, edit: (Row, CaptureMutation) -> Row) {
        guard let from = cursor else {
            cursor = log.end
            return
        }
        switch log.read(from: from) {
        case .mutations(let unread, let next):
            cursor = next
            guard !unread.isEmpty else { return }
            revision += 1
            rows = rows.map { CaptureMutation.apply(unread, to: $0, id: \.id, edit: edit) }
        case .expired(let next):
            cursor = next
            revision += 1
            rows = nil
        }
    }

    /// What to search, and the only way rows leave: the snapshot when there is one, else
    /// `fallback`, each with the logged mutations it does not reflect applied (see the type).
    ///
    /// `fallback` is the Library's on-screen rows and `reflecting` how much of the log they
    /// reflect (`LibraryView.contentsReadTo`); nil when they are not the Library's (the debug
    /// gallery) or it has shown none, and they are used as they are.
    @MainActor
    func pool(
        fallback: [Row], reflecting: CaptureMutations.Cursor?, log: CaptureMutations,
        edit: (Row, CaptureMutation) -> Row
    ) -> [Row] {
        if let rows {
            // Fetched without ever reading the log: nothing to apply (tests only).
            guard let cursor else { return rows }
            if case .mutations(let unread, _) = log.read(from: cursor) {
                return CaptureMutation.apply(unread, to: rows, id: \.id, edit: edit)
            }
            // Expired: the rows are of unknown age or another account's. Not used.
        }
        guard let reflecting else { return fallback }
        switch log.read(from: reflecting) {
        case .mutations(let unread, _):
            return CaptureMutation.apply(unread, to: fallback, id: \.id, edit: edit)
        case .expired:
            return []
        }
    }
}
