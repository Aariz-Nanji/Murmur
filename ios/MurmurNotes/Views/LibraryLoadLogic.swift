import Foundation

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

    mutating func begin() -> Int {
        current += 1
        return current
    }

    func isCurrent(_ generation: Int) -> Bool { generation == current }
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

    mutating func markSeen(_ note: NoteSnapshot) {
        guard note.settledState != nil, var record = records[note.id] else { return }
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
