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
/// Refetched when a lecture changes and when its detail screen closes, so a lecture renamed,
/// moved or deleted there is not still offered. A fetch begun before a newer one cannot publish
/// over it, and a deletion the server confirmed is applied here at once: a refetch that fails (and
/// falls back to the Library's rows) or that was asked before the delete cannot bring it back.
struct SearchSnapshot<Row: Identifiable> where Row.ID == String {
    private(set) var rows: [Row]?
    private var generation = 0
    private var removed: Set<String> = []

    /// Call before fetching; hand the result to `publish(_:for:)`.
    mutating func beginFetch() -> Int {
        generation += 1
        return generation
    }

    /// Takes `fetched` only if no newer fetch has begun since `ticket`. Returns whether it did.
    @discardableResult
    mutating func publish(_ fetched: [Row], for ticket: Int) -> Bool {
        guard ticket == generation else { return false }
        rows = fetched
        return true
    }

    /// Deletions the server confirmed. Kept for the life of Search.
    mutating func noteRemoved(_ ids: Set<String>) {
        removed.formUnion(ids)
    }

    /// What to search: the snapshot when there is one, else `fallback`, minus confirmed deletions.
    func pool(fallback: [Row]) -> [Row] {
        (rows ?? fallback).filter { !removed.contains($0.id) }
    }
}
