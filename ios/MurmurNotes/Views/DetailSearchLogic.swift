import Foundation

/// Find-in-lecture for the screen opened from Search ("2 of 5 matches for “eigen”"), kept free of
/// SwiftUI and MurmurKit so `MurmurNotesTests` (no host app) compiles this file directly.
///
/// Each searchable text on the screen is one `Field`: the row it scrolls to (`anchor`, the view's
/// `.id`) and a `key` unique to that one text, since a row can hold several (an outline heading and
/// its points, a definition's term and its meaning). A hit is a field plus which occurrence in it,
/// so two hits in one row are two different places: the counter, the scroll and the highlight all
/// agree on which one is current. The same `ranges(of:in:)` feeds the count and the highlight, so
/// they can't disagree about what matched.
enum DetailSearch {

    enum Tab: String, Sendable { case notes, transcript }

    struct Field: Equatable, Sendable {
        var tab: Tab
        var anchor: String
        var key: String
        var text: String
    }

    struct Hit: Hashable, Sendable {
        var tab: Tab
        var anchor: String
        var key: String
        /// Which occurrence within `key`'s text, from 0.
        var occurrence: Int
        /// Where it is in that text, in UTF-16 offsets, so a refreshed text can be compared.
        var location: Int
        var length: Int
    }

    static let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]

    /// The query is searched from its second character.
    static func isSearchable(_ query: String) -> Bool { query.count >= 2 }

    static func ranges(of query: String, in text: String) -> [Range<String.Index>] {
        guard isSearchable(query) else { return [] }
        var found: [Range<String.Index>] = []
        var start = text.startIndex
        while start < text.endIndex,
              let range = text.range(of: query, options: options, range: start..<text.endIndex) {
            found.append(range)
            start = range.upperBound
        }
        return found
    }

    static func hits(for query: String, in fields: [Field]) -> [Hit] {
        var hits: [Hit] = []
        for field in fields {
            for (occurrence, range) in ranges(of: query, in: field.text).enumerated() {
                let ns = NSRange(range, in: field.text)
                hits.append(Hit(
                    tab: field.tab, anchor: field.anchor, key: field.key,
                    occurrence: occurrence, location: ns.location, length: ns.length
                ))
            }
        }
        return hits
    }

    /// Where the current hit is after the hits were recomputed (a refresh, a new note version).
    /// The same place if it is still there; else the same occurrence of the same text; else the
    /// first hit in the same row; else the same position in the list, clamped. Nil when there are
    /// no hits.
    static func reconcile(current: Hit?, previousIndex: Int, in hits: [Hit]) -> Int? {
        guard !hits.isEmpty else { return nil }
        if let current {
            if let same = hits.firstIndex(of: current) { return same }
            if let sameOccurrence = hits.firstIndex(where: { $0.key == current.key && $0.occurrence == current.occurrence }) {
                return sameOccurrence
            }
            if let sameRow = hits.firstIndex(where: { $0.anchor == current.anchor }) { return sameRow }
        }
        return min(max(previousIndex, 0), hits.count - 1)
    }

    /// What `reconcile` chose, and whether it replaced a hit that was selected and is gone (or
    /// moved), in which case the screen follows the replacement to its tab and scrolls to it.
    struct Reconciled: Equatable, Sendable {
        var index: Int
        var replaced: Bool
    }

    static func reconciled(current: Hit?, previousIndex: Int, in hits: [Hit]) -> Reconciled? {
        guard let index = reconcile(current: current, previousIndex: previousIndex, in: hits) else { return nil }
        let replaced = current.map { hits[index] != $0 } ?? false
        return Reconciled(index: index, replaced: replaced)
    }

    /// The text up to and including `hit`, for measuring where the occurrence's line is. Nil when
    /// the hit no longer fits the text (it changed under it).
    static func prefix(through hit: Hit, in text: String) -> String? {
        let ns = text as NSString
        guard hit.location >= 0, hit.location + hit.length <= ns.length else { return nil }
        return ns.substring(to: hit.location + hit.length)
    }

    /// Whether an occurrence's line is wholly inside the scroll view's visible height.
    static func isVisible(minY: Double, maxY: Double, viewportHeight: Double) -> Bool {
        minY >= 0 && maxY <= viewportHeight
    }

    static func next(after index: Int, count: Int) -> Int {
        count == 0 ? 0 : (index + 1) % count
    }

    static func previous(before index: Int, count: Int) -> Int {
        count == 0 ? 0 : (index - 1 + count) % count
    }

    /// The match bar's words.
    static func status(query: String, index: Int?, count: Int, titleMatched: Bool) -> String {
        if let index, count > 0 {
            let word = count == 1 ? "match" : "matches"
            return "\(index + 1) of \(count) \(word) for “\(query)”"
        }
        if titleMatched { return "Title matches “\(query)”" }
        return "No matches for “\(query)”"
    }

    /// What VoiceOver hears when the current match moves: the position, then which tab it is on.
    static func announcement(index: Int, count: Int, tab: Tab) -> String {
        let place = tab == .notes ? "in the notes" : "in the transcript"
        return "Match \(index + 1) of \(count), \(place)"
    }
}

/// The first jump to a match happens once, when there is a match to jump to — not merely when
/// the lecture has loaded, because the notes or transcript holding the match can arrive later.
struct InitialMatchJump: Equatable, Sendable {
    private(set) var isDone = false

    /// True exactly once: the first time it is asked with at least one hit.
    mutating func shouldJump(hitCount: Int) -> Bool {
        guard !isDone, hitCount > 0 else { return false }
        isDone = true
        return true
    }
}
