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
