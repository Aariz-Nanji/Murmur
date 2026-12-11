import Foundation
import Observation

// The Library's reload bookkeeping and its "New" dot, as plain values.
//
// Foundation only — no SwiftUI, no MurmurKit — so `MurmurNotesTests` compiles this file straight
// into its bundle (it has no host app) and `LibraryLoadLogicTests` checks it. `LibraryView` maps
// its MurmurKit types onto these.

// MARK: - Which reload is the current one

/// Counts reloads so one that finishes after a newer one began is dropped rather than published.
///
/// A reload awaits the outbox and then the server. Tapping Physics and then Chemistry starts two;
/// if Physics answers last, publishing it shows Physics' lectures under the Chemistry chip.
struct ReloadGeneration: Equatable, Sendable {
    private(set) var current = 0
    /// How many changes to the library have been confirmed. A reload that began before the
    /// latest one asked the server too early to be believed.
    private(set) var changes = 0

    mutating func begin() -> Int {
        current += 1
        return current
    }

    func isCurrent(_ generation: Int) -> Bool { generation == current }

    /// A reload's claim to publish: its generation, the filter it asked about, and how many
    /// changes had been confirmed when it began.
    struct Ticket<Filter: Hashable>: Equatable {
        let generation: Int
        let filter: Filter
        let changes: Int
    }

    mutating func begin<Filter: Hashable>(for filter: Filter) -> Ticket<Filter> {
        Ticket(generation: begin(), filter: filter, changes: changes)
    }

    /// A change was confirmed: no reload already in flight may publish what it fetched.
    mutating func noteChange() {
        changes += 1
    }

    /// Newest, still about the filter on screen, *and* begun after the last confirmed change.
    /// The chip can change before the reload its `onChange` starts has begun, so the generation
    /// alone is not enough; and a move, delete or rename can be confirmed while an older answer
    /// is still on its way back, so the filter is not enough either.
    func mayPublish<Filter: Hashable>(_ ticket: Ticket<Filter>, filter: Filter) -> Bool {
        isCurrent(ticket.generation) && ticket.filter == filter && ticket.changes == changes
    }

    /// The reload is still the one the screen is waiting for, but a change was confirmed after
    /// it began: it must ask again rather than publish or give up. Giving up would leave nothing
    /// in flight — the screen would keep its spinner and its old rows.
    ///
    /// False when a newer reload has begun or the filter has moved on: that reload (the filter's
    /// `onChange` starts one) is the one that reads.
    func mustRestart<Filter: Hashable>(_ ticket: Ticket<Filter>, filter: Filter) -> Bool {
        isCurrent(ticket.generation) && ticket.filter == filter && ticket.changes != changes
    }
}

// MARK: - Which waiting recording is being transcribed

/// Matches the phone's transcription pass to the one recording it is working on, by client id.
/// "Any waiting row that needs transcription" lit every such card and hid the progress notice
/// behind cards the pass was not touching.
enum TranscribingMatch {

    static func isActive<ID: Equatable>(_ id: ID, active: ID?) -> Bool {
        active == id
    }

    /// The floating notice shows unless the recording being transcribed has its own card on
    /// screen, which says the same thing.
    static func showsNotice<ID: Equatable>(waiting: [ID], active: ID?) -> Bool {
        guard let active else { return true }
        return !waiting.contains(active)
    }
}

// MARK: - The server's rows, per filter

/// The last rows the server gave for each filter, for when it cannot be asked (offline, or the
/// request failed). Keeping "whatever was on screen" instead showed the previous folder's lectures
/// under a newly chosen chip.
struct FilteredRowCache<Filter: Hashable, Row> {
    private var rows: [Filter: [Row]] = [:]

    mutating func store(_ rows: [Row], for filter: Filter) {
        self.rows[filter] = rows
    }

    /// Drop a row everywhere — after a delete, so an offline fallback cannot bring it back.
    mutating func removeAll(where shouldRemove: (Row) -> Bool) {
        for key in rows.keys {
            rows[key]?.removeAll(where: shouldRemove)
        }
    }

    /// After a move, every cached filter says what the server now would, and no other row is
    /// touched: the row leaves each filter it no longer belongs to, is rewritten (its new folder)
    /// in the wider listing, and is rewritten in or added to the destination's listing.
    ///
    /// Added only when some cached filter holds the row to copy, and only to a destination that
    /// is cached: a listing the server never gave is not made up. `before` is the server's
    /// order, for where an added row goes; without it, first.
    mutating func move(
        where isRow: (Row) -> Bool, to destination: Filter, wider: Filter,
        as rewritten: (Row) -> Row, before: ((Row, Row) -> Bool)? = nil
    ) {
        var known = rows[wider]?.first(where: isRow)
        for list in rows.values where known == nil {
            known = list.first(where: isRow)
        }
        for key in Array(rows.keys) {
            guard var list = rows[key] else { continue }
            if key == wider {
                list = list.map { isRow($0) ? rewritten($0) : $0 }
            } else if key == destination {
                if list.contains(where: isRow) {
                    list = list.map { isRow($0) ? rewritten($0) : $0 }
                } else if let known {
                    Self.insert(rewritten(known), into: &list, before: before)
                }
            } else {
                list.removeAll(where: isRow)
            }
            rows[key] = list
        }
    }

    /// After a filter's folder is deleted and its rows pass to `heir` (No folder): the filter is
    /// forgotten, its rows are rewritten in the wider listing and added to `heir`'s listing if
    /// that is cached, and every other filter keeps its rows untouched.
    ///
    /// The rows known to have been in it are its own listing and the wider listing's that
    /// `holds` says were. `heir` gains those and no others, so it may lack lectures of the
    /// folder that no cached listing held.
    mutating func removeFilter(
        _ gone: Filter, into heir: Filter, wider: Filter,
        holds: (Row) -> Bool, as rewritten: (Row) -> Row,
        id: (Row) -> String, before: ((Row, Row) -> Bool)? = nil
    ) {
        var affected = rows[gone] ?? []
        for row in rows[wider] ?? [] where holds(row) && !affected.contains(where: { id($0) == id(row) }) {
            affected.append(row)
        }
        rows[gone] = nil
        rows[wider] = rows[wider]?.map { holds($0) ? rewritten($0) : $0 }
        guard gone != heir, var list = rows[heir] else { return }
        for row in affected where !list.contains(where: { id($0) == id(row) }) {
            Self.insert(rewritten(row), into: &list, before: before)
        }
        rows[heir] = list
    }

    private static func insert(_ row: Row, into list: inout [Row], before: ((Row, Row) -> Bool)?) {
        guard let before else { return list.insert(row, at: 0) }
        list.insert(row, at: list.firstIndex { before(row, $0) } ?? list.endIndex)
    }

    /// Replace a row wherever it is cached — after a rename, which changes no row's filter.
    mutating func replace(where isRow: (Row) -> Bool, with rewritten: (Row) -> Row) {
        for key in rows.keys {
            rows[key] = rows[key]?.map { isRow($0) ? rewritten($0) : $0 }
        }
    }

    /// Forget every filter — after a change that refiles rows this phone cannot name.
    mutating func removeEverything() {
        rows.removeAll()
    }

    /// The filter's own rows; failing that, the wider listing's rows that belong to it (only
    /// the loaded page of them, but never another filter's); failing that, nothing.
    func rows(
        for filter: Filter,
        wider: Filter,
        belongs: (Row, Filter) -> Bool
    ) -> [Row] {
        if let own = rows[filter] { return own }
        if filter != wider, let all = rows[wider] {
            return all.filter { belongs($0, filter) }
        }
        return []
    }
}

// MARK: - Reloads and the changes that outdate them, under one rule

/// The Library's reload gate and its row cache, behind the two doors that keep them in step.
///
/// **A confirmed change goes through `commit`, and rows enter the cache through `publish`.**
/// `commit` both corrects the cache and outdates every reload already in flight, so a reload
/// that asked the server before a move, delete or rename cannot put its answer on screen or in
/// the cache afterwards. Doing the two halves at separate call sites is how each was forgotten
/// in turn: the cache was corrected after a move while the pre-move reload stayed free to
/// publish, restoring the row and caching it again.
struct LibraryLoads<Filter: Hashable, Row> {
    typealias Ticket = ReloadGeneration.Ticket<Filter>

    /// What the server has confirmed, in as much detail as the phone knows it.
    enum Change {
        /// A row is gone for good. It is dropped from every cached filter.
        case removed(where: (Row) -> Bool)
        /// A row changed folder. See `FilteredRowCache.move`: every other cached row stays.
        case moved(
            where: (Row) -> Bool, to: Filter, wider: Filter,
            as: (Row) -> Row = { $0 }, before: ((Row, Row) -> Bool)? = nil
        )
        /// A filter's folder was deleted and its rows passed to `into` (No folder). See
        /// `FilteredRowCache.removeFilter`: every other cached row stays.
        case filterRemoved(
            Filter, into: Filter, wider: Filter, holds: (Row) -> Bool,
            as: (Row) -> Row, id: (Row) -> String, before: ((Row, Row) -> Bool)? = nil
        )
        /// Rows changed and the phone cannot say which or how: the log dropped changes this
        /// cache had not read, or the account changed. No cached row can be trusted: all are
        /// dropped.
        case refiledUnknownRows
        /// A row shows something else and the phone knows what (a rename). No row changed
        /// filter: it is rewritten in place wherever it is cached.
        case rewritten(where: (Row) -> Bool, as: (Row) -> Row)
        /// Something a row or the folder list shows changed (a rename, new notes, an upload, a
        /// folder made or edited) and no row changed filter. The cache keeps its rows — an
        /// older title offline is better than an empty library — but no reload already in
        /// flight may publish.
        case edited
    }

    private var gate = ReloadGeneration()
    private var cache = FilteredRowCache<Filter, Row>()
    /// Where this cache is in `CaptureMutations`; nil until its first `catchUp(with:)`, which
    /// starts it at the log's end (the cache is empty then).
    private var cursor: CaptureMutations.Cursor?

    /// Every mutation before this has been committed here. Rows this cache serves, or rows
    /// fetched under a ticket that may publish, reflect all of them. Nil before the first
    /// `catchUp(with:)`.
    var readTo: CaptureMutations.Cursor? { cursor }

    mutating func begin(for filter: Filter) -> Ticket {
        gate.begin(for: filter)
    }

    /// Whether no newer reload has begun — the one that owns the loading indicator.
    func isNewest(_ ticket: Ticket) -> Bool {
        gate.isCurrent(ticket.generation)
    }

    func mayPublish(_ ticket: Ticket, filter: Filter) -> Bool {
        gate.mayPublish(ticket, filter: filter)
    }

    func mustRestart(_ ticket: Ticket, filter: Filter) -> Bool {
        gate.mustRestart(ticket, filter: filter)
    }

    /// The only way rows enter the cache: with a ticket that may still publish. Returns whether
    /// they were taken.
    @discardableResult
    mutating func publish(_ rows: [Row], for ticket: Ticket, filter: Filter) -> Bool {
        guard gate.mayPublish(ticket, filter: filter) else { return false }
        cache.store(rows, for: ticket.filter)
        return true
    }

    /// The only way a confirmed change is recorded.
    mutating func commit(_ change: Change) {
        // First and for every case: whatever is in flight asked before this change.
        gate.noteChange()
        switch change {
        case .removed(let isRow):
            cache.removeAll(where: isRow)
        case .moved(let isRow, let destination, let wider, let rewritten, let before):
            cache.move(where: isRow, to: destination, wider: wider, as: rewritten, before: before)
        case .filterRemoved(let gone, let heir, let wider, let holds, let rewritten, let id, let before):
            cache.removeFilter(
                gone, into: heir, wider: wider, holds: holds, as: rewritten, id: id, before: before
            )
        case .refiledUnknownRows:
            cache.removeEverything()
        case .rewritten(let isRow, let rewritten):
            cache.replace(where: isRow, with: rewritten)
        case .edited:
            break
        }
    }

    /// A mark for a read that is not a reload (the folder list on its own): taken before
    /// asking, checked with `isUnchanged(since:)` before using the answer.
    var changeMark: Int { gate.changes }

    func isUnchanged(since mark: Int) -> Bool {
        gate.changes == mark
    }

    func rows(for filter: Filter, wider: Filter, belongs: (Row, Filter) -> Bool) -> [Row] {
        cache.rows(for: filter, wider: wider, belongs: belongs)
    }
}

// MARK: - Changes confirmed on another screen

/// A change to lectures' rows that the server confirmed for this phone, with what a cache that
/// holds those rows needs to correct itself precisely.
/// `SyncActivity`'s `.capturesChanged` only says "look again", and is lossy by design; on its own
/// a cache could record it only as `.edited`, which keeps a moved or deleted row where it was.
enum CaptureMutation: Equatable, Sendable {
    /// Filed into `toFolderId`, or unfiled when nil.
    case moved(captureId: String, toFolderId: String?)
    case removed(captureId: String)
    case renamed(captureId: String, title: String)
    /// A folder was deleted. Every lecture that was filed in it is unfiled now.
    case folderRemoved(folderId: String)
}

/// The log of every move, delete and rename of a lecture this phone had confirmed, from any
/// screen, in the order they were confirmed. The one ordered owner: the lecture screen posts
/// here, and so does the Library (`LibraryView.settle`) instead of committing to its own cache
/// directly, so a cache never applies an older change after a newer one.
///
/// What it guarantees (`LibraryLoadLogicTests`, "The log"):
///
///  * **Order.** Each mutation gets the next sequence number. A read returns them ascending.
///  * **Read with a cursor, never taken.** A reader holds the number it will read next and gets
///    everything from there; another reader's reads change nothing for it. A reader that keeps
///    its cursor sees each mutation exactly once. Nothing depends on a `SyncActivity` event.
///  * **Observable.** A SwiftUI body that reads the log is evaluated again when it changes, so
///    a screen that derives rows from it (`SearchSnapshot.pool`) needs no other notification.
///  * **Bounded.** At most `capacity` mutations are kept, the newest. A cursor older than the
///    oldest kept gets `.expired`, never a partial list: that reader cannot know what it missed
///    and must drop what it holds (`LibraryLoads` and `SearchSnapshot` do, in `catchUp`).
///  * **One account.** `accountChanged()` — called by `Enrolment` on sign-out and on enrolment,
///    and by nothing else — begins a new `Account`. From then on:
///      - a `post` for an earlier account is refused: a request that was in flight across the
///        boundary cannot write into the new account's log;
///      - every cursor from an earlier account reads `.expired`, *including one that had read
///        everything*, so every cache drops what it holds before it serves or takes anything;
///      - nothing posted before is kept.
///    A screen takes an `AccountFence` when it is created and posts through it; a screen
///    lives inside one enrolment (`RootView` replaces the Library on sign-out).
@MainActor
@Observable
final class CaptureMutations {
    static let shared = CaptureMutations()

    /// More than a person moves, renames and deletes between two reads of a live screen.
    static let capacity = 128

    /// One enrolment of this phone. Only the log makes one.
    struct Account: Equatable, Sendable {
        fileprivate let generation: Int
    }

    /// Where a reader is: the sequence number it reads next, in the account it was reading.
    struct Cursor: Equatable, Sendable {
        let account: Account
        let next: Int
    }

    enum Unread: Equatable {
        /// Everything from the cursor on, oldest first, and the cursor to read from next time.
        case mutations([CaptureMutation], next: Cursor)
        /// Mutations the cursor had not read are gone, or the account changed. Start again from
        /// `next`, holding nothing.
        case expired(next: Cursor)
    }

    private(set) var account = Account(generation: 0)
    private var kept: [CaptureMutation] = []
    /// The sequence number of `kept[0]`; of the next post when `kept` is empty.
    private var first = 0

    init() {}

    /// Where the next post goes. Where a reader holding nothing starts.
    var end: Cursor { Cursor(account: account, next: first + kept.count) }

    func isCurrent(_ account: Account) -> Bool { account == self.account }

    /// Record a change the server confirmed for `account`. Refused, and false, when that is no
    /// longer the account: the caller must then change nothing else either.
    @discardableResult
    func post(_ mutation: CaptureMutation, for account: Account) -> Bool {
        guard isCurrent(account) else { return false }
        kept.append(mutation)
        let excess = kept.count - Self.capacity
        if excess > 0 {
            kept.removeFirst(excess)
            first += excess
        }
        return true
    }

    func read(from cursor: Cursor) -> Unread {
        guard cursor.account == account, cursor.next >= first else { return .expired(next: end) }
        return .mutations(Array(kept.dropFirst(cursor.next - first)), next: end)
    }

    /// This phone signed out or enrolled. See "One account" above.
    func accountChanged() {
        first += kept.count
        kept = []
        account = Account(generation: account.generation + 1)
    }
}

// MARK: - The account boundary

/// A screen's hold on the enrolment it was made in.
///
/// Made once, when the screen is (`@State private var fence = AccountFence()`). **After every
/// `await`, before the screen writes state, posts, publishes an event or sends another request,
/// it asks `holds`** — and its `makeClient()` asks too, so a continuation that slipped past
/// cannot send under the next enrolment's key. While the request was away the phone may have
/// signed out, and enrolled again: what came back is the previous account's, and the screen it
/// came back to is no longer on screen.
@MainActor
struct AccountFence {
    let account: CaptureMutations.Account
    private let log: CaptureMutations

    init(log: CaptureMutations) {
        self.log = log
        account = log.account
    }

    init() {
        self.init(log: .shared)
    }

    /// Whether the phone is still in the enrolment this screen was made in.
    var holds: Bool { log.isCurrent(account) }

    /// Log a change the server confirmed for this screen's account. False, and nothing logged,
    /// once the fence no longer holds.
    @discardableResult
    func post(_ mutation: CaptureMutation) -> Bool {
        log.post(mutation, for: account)
    }
}

/// Whether this phone has a device key, as something a screen can change — and the one place
/// the account boundary is crossed.
///
/// It used to be a `@State` on `MurmurNotesApp`, seeded once from the Keychain, which was fine
/// while enrolling was the only thing that could change it — `EnrolmentView` is a child of the
/// same view and could flip it directly. Settings can now forget the key, and Settings is
/// presented from the library, several views down: there was no way for it to say so, and a
/// sign-out would have left the user looking at a library that could no longer load anything.
///
/// Here rather than beside `RootView`, and with the Keychain and the other resets handed in, so
/// `MurmurNotesTests` (no host app) can call the real `signOut()` and `enrolled()`. The app's
/// instance, `Enrolment.shared`, is made in `MurmurNotesApp.swift`.
@MainActor
@Observable
final class Enrolment {

    private(set) var isEnrolled: Bool

    @ObservationIgnored private let mutations: CaptureMutations
    @ObservationIgnored private let forgetKey: () -> Void
    @ObservationIgnored private let onAccountChange: () -> Void

    /// `forgetKey` deletes the device key. `onAccountChange` resets whatever else was read
    /// under the old key (Drive state); it runs on enrolment and on sign-out.
    init(
        isEnrolled: Bool, mutations: CaptureMutations,
        forgetKey: @escaping () -> Void, onAccountChange: @escaping () -> Void
    ) {
        self.isEnrolled = isEnrolled
        self.mutations = mutations
        self.forgetKey = forgetKey
        self.onAccountChange = onAccountChange
    }

    func enrolled() {
        isEnrolled = true
        crossBoundary()
    }

    func signOut() {
        forgetKey()
        isEnrolled = false
        crossBoundary()
    }

    /// Synchronous, and before any screen of the next enrolment exists: requests still in flight
    /// for the last one can no longer post, their screens' fences no longer hold, and no cache
    /// may serve what it has. See `CaptureMutations`, "One account".
    private func crossBoundary() {
        onAccountChange()
        mutations.accountChanged()
    }
}

extension CaptureMutation {
    /// `rows` as `mutations` leave them, in order. `edit` gives a row as a move or rename
    /// leaves it; a removal drops it.
    static func apply<Row>(
        _ mutations: [CaptureMutation], to rows: [Row],
        id: (Row) -> String, edit: (Row, CaptureMutation) -> Row
    ) -> [Row] {
        var rows = rows
        for mutation in mutations {
            switch mutation {
            case .removed(let captureId):
                rows.removeAll { id($0) == captureId }
            case .moved(let captureId, _), .renamed(let captureId, _):
                rows = rows.map { id($0) == captureId ? edit($0, mutation) : $0 }
            case .folderRemoved:
                // `edit` unfiles the rows that were in the folder and returns the others as is.
                rows = rows.map { edit($0, mutation) }
            }
        }
        return rows
    }
}

extension LibraryLoads {
    /// One mutation from the log, through the matching `Change`. `edit` gives a row as the
    /// mutation leaves it, `folder` the folder a row is filed in, and `before` the server's
    /// order of rows (for a row added to a cached listing).
    mutating func commit(
        _ mutation: CaptureMutation, id: @escaping (Row) -> String,
        folder: @escaping (Row) -> String?,
        filter: (String?) -> Filter, wider: Filter,
        edit: @escaping (Row, CaptureMutation) -> Row,
        before: ((Row, Row) -> Bool)? = nil
    ) {
        switch mutation {
        case .moved(let captureId, let folderId):
            commit(.moved(
                where: { id($0) == captureId }, to: filter(folderId), wider: wider,
                as: { edit($0, mutation) }, before: before
            ))
        case .folderRemoved(let folderId):
            commit(.filterRemoved(
                filter(folderId), into: filter(nil), wider: wider,
                holds: { folder($0) == folderId }, as: { edit($0, mutation) }, id: id, before: before
            ))
        case .removed(let captureId):
            commit(.removed(where: { id($0) == captureId }))
        case .renamed(let captureId, _):
            commit(.rewritten(where: { id($0) == captureId }, as: { edit($0, mutation) }))
        }
    }

    /// Commit everything in `log` this cache has not read yet, in order, each once. Returns
    /// whether anything changed.
    ///
    /// **Call before every read of the cache, before every `publish`, and before every other
    /// `commit`** — `LibraryView` does it in `mayPublish(_:)`, the one question its reloads ask,
    /// and at the top of `settle`. Each mutation outdates the reloads in flight like any other
    /// `commit`, so a reload that finds one asks again and then reads corrected rows.
    ///
    /// An expired cursor (see `CaptureMutations`: the log's bound was passed, or the account
    /// changed) drops every cached row and outdates every reload: what was missed is unknown,
    /// or the rows are another account's, so nothing held may be served.
    @MainActor
    @discardableResult
    mutating func catchUp(
        with log: CaptureMutations, id: @escaping (Row) -> String,
        folder: @escaping (Row) -> String?,
        filter: (String?) -> Filter, wider: Filter,
        edit: @escaping (Row, CaptureMutation) -> Row,
        before: ((Row, Row) -> Bool)? = nil
    ) -> Bool {
        guard let from = cursor else {
            cursor = log.end
            return false
        }
        switch log.read(from: from) {
        case .mutations(let unread, let next):
            cursor = next
            for mutation in unread {
                commit(
                    mutation, id: id, folder: folder, filter: filter, wider: wider,
                    edit: edit, before: before
                )
            }
            return !unread.isEmpty
        case .expired(let next):
            cursor = next
            commit(.refiledUnknownRows)
            return true
        }
    }
}

// MARK: - Offline errors

/// Whether a failure means "this phone has no network" — the Offline bar's job, never an alert.
enum OfflineErrors {

    static let codes: [URLError.Code] = [
        .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed,
        .internationalRoamingOff, .callIsActive,
    ]

    /// A `URLError`, or an `NSURLErrorDomain` error, or one wrapping either as its underlying
    /// error.
    static func isOffline(_ error: Error) -> Bool {
        isOffline(error, depth: 0)
    }

    /// MurmurKit's `APIError.transport` keeps only the failure's `localizedDescription`, so the
    /// code is matched by its text.
    static func isOffline(transportDetail detail: String) -> Bool {
        codes.contains { URLError($0).localizedDescription == detail }
    }

    private static func isOffline(_ error: Error, depth: Int) -> Bool {
        if let urlError = error as? URLError { return codes.contains(urlError.code) }
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain, codes.contains(URLError.Code(rawValue: ns.code)) {
            return true
        }
        if depth < 4, let underlying = ns.userInfo[NSUnderlyingErrorKey] as? Error {
            return isOffline(underlying, depth: depth + 1)
        }
        return false
    }
}

// MARK: - Recording refused for the microphone

/// What the Library says when `AudioRecorderService.start` refuses with `.microphoneDenied`.
///
/// Not the generic "Couldn’t start recording · Try again in a moment": trying again cannot help
/// while the permission is off. It names the microphone, says where to turn it on, and offers to
/// open Settings. The wording matches `RecordingRemote.RemoteError.microphoneDenied`, which the
/// Action Button and Shortcuts show for the same refusal.
enum MicrophoneDeniedAlert {
    static let title = "Microphone turned off"
    static let message = "Murmur can’t record without the microphone. You can turn it on in Settings."
    static let openSettings = "Open Settings"
}

// MARK: - The "New" dot

/// What the "New" dot needs to know about one lecture.
struct NoteSnapshot: Equatable, Sendable {
    let id: String
    let startedAt: Date
    /// A word for the settled state ("ready", "notesFailed"…), or nil while it is in progress.
    let settledState: String?
    let summary: String?
}

/// Which lectures have changed since they were last opened.
///
/// A lecture's version is its settled state, how many times it has been seen go back into
/// progress (a regeneration: ready → generating → ready says "ready" both times), and a hash of
/// its summary (for a regeneration that happened entirely between two loads). The dot shows when
/// the version differs from the one last opened.
///
/// A lecture never observed before is new only if it started after the tracker was first seeded;
/// older ones are baselined as seen. The first load sees one folder's page at most, so lectures
/// from before that turning up later must not all light up.
struct NewNotesTracker: Codable, Equatable, Sendable {

    private struct Record: Codable, Equatable, Sendable {
        var seen: String?
        var epoch: Int
        var inFlight: Bool
    }

    private var seededAt: Date?
    private var records: [String: Record] = [:]

    mutating func observe(_ notes: [NoteSnapshot], now: Date) {
        let seeding = seededAt == nil
        if seeding { seededAt = now }
        let baselineBefore = seededAt ?? now

        for note in notes {
            var record = records[note.id]
            if note.settledState == nil {
                if record == nil {
                    record = Record(seen: nil, epoch: 0, inFlight: true)
                } else if record?.inFlight == false {
                    record?.epoch += 1
                    record?.inFlight = true
                }
            } else if record == nil {
                let isOld = seeding || note.startedAt <= baselineBefore
                record = Record(seen: isOld ? Self.tag(note, epoch: 0) : nil, epoch: 0, inFlight: false)
            } else {
                record?.inFlight = false
            }
            records[note.id] = record
        }
    }

    func isChanged(_ note: NoteSnapshot) -> Bool {
        guard note.settledState != nil, let record = records[note.id] else { return false }
        return record.seen != Self.tag(note, epoch: record.epoch)
    }

    /// Records the version opened. A lecture not yet observed (opened from Search before the
    /// Library's filter listed it) gets a record of its settled version, so the Library's first
    /// sight of it does not light it up; one still in progress records nothing.
    mutating func markSeen(_ note: NoteSnapshot) {
        guard note.settledState != nil else { return }
        var record = records[note.id] ?? Record(seen: nil, epoch: 0, inFlight: false)
        record.seen = Self.tag(note, epoch: record.epoch)
        record.inFlight = false
        records[note.id] = record
    }

    private static func tag(_ note: NoteSnapshot, epoch: Int) -> String {
        "\(note.settledState ?? "")|\(epoch)|\(stableHash(note.summary ?? ""))"
    }

    /// FNV-1a. `hashValue` is seeded per launch, so it cannot be stored.
    private static func stableHash(_ text: String) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return String(hash, radix: 16)
    }
}
