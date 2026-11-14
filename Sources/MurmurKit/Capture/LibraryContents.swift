import Foundation

/// Everything the library lists, as one value.
///
/// This type exists because of a crash, and the crash is worth writing down: swipe a recording,
/// tap Delete, and the app died with `SIGABRT` inside
/// `-[UICollectionView _Bug_Detected_In_Client_Of_UICollectionView_Invalid_Number_Of_Items_In_Section:]`.
///
/// SwiftUI's `List` is a `UICollectionView` underneath, driven by an update-coalescing wrapper.
/// When the rows change, the collection view animates the difference; updates that arrive while
/// that animation is still running are queued and flushed from the animation's completion. The
/// flush recomputes the item count, and if the data source moved *again* in the meantime the two
/// numbers disagree and UIKit aborts the process. There is no recovering from it and no way to
/// catch it: by the time the assertion fires the collection view is already inconsistent.
///
/// So the rule the library lives by is: **one user action changes the rows at most once.** That
/// is a rule about a sequence of assignments, which no type can enforce on its own — but two
/// things here make it much harder to break.
///
/// The first is that both halves of the list live in one value. They used to be two separate
/// `@State` arrays written on either side of an `await`, which meant an ordinary reload after a
/// recording finished uploading changed the rows twice — once to drop it from "waiting", once to
/// add it to the list — in two different main-actor turns. Held together they can only be
/// replaced together, in one turn.
///
/// The second is that the properties are `private(set)`. A screen cannot reach in and drop a row
/// from `captures`; it has to build the value it wants and assign the whole thing, which makes
/// every change to the rows a single, greppable assignment rather than an incidental mutation.
public struct LibraryContents: Equatable, Sendable {

    /// Recordings that are transcribed and on this phone but have not reached the server. They
    /// are not in `captures` — the library lists what the server has — and they render as their
    /// own section above it.
    public private(set) var waiting: [QueuedCapture]

    /// What the server has, newest first, in whatever order the server returned. Never re-sorted
    /// here: the server paginates by its own ordering and a second opinion about it eventually
    /// disagrees with the paging.
    public private(set) var captures: [CaptureSummary]

    public init(waiting: [QueuedCapture] = [], captures: [CaptureSummary] = []) {
        self.waiting = waiting
        self.captures = captures
    }

    /// Nothing to list at all. Not the same as "nothing on the server": a phone holding one
    /// unsynced lecture and no server-side captures has something to show.
    public var isEmpty: Bool { waiting.isEmpty && captures.isEmpty }

    /// How many rows this puts on screen. The number UIKit is counting, and the reason this type
    /// is shaped the way it is.
    public var rowCount: Int { waiting.count + captures.count }

    /// The recording that gets the full-width card, or nil when the server has none.
    ///
    /// **Computed, never stored.** The library draws its captures as one large card above a
    /// two-column grid, and the obvious way to build that — a `@State` array for the hero and
    /// another for the grid — is the exact shape this whole type exists to forbid. Two arrays is
    /// how the rows came to be written twice for one user action in the first place. A derived
    /// property cannot drift from `captures` because there is nothing to drift: it *is*
    /// `captures`, read a second way.
    ///
    /// `first` and not "the newest by `startedAt`", for the same reason the list is never
    /// re-sorted: the server pages by its own ordering, and a second opinion about which is
    /// newest eventually disagrees with the page boundary and promotes a row that is not the top
    /// of the list.
    public var featured: CaptureSummary? { captures.first }

    /// Everything the featured card does not cover, in the order the server gave.
    ///
    /// A slice rather than an `Array`, so reading it in a view body costs nothing — this is read
    /// on every redraw. Together with `featured` it partitions `captures` exactly; see
    /// `LibraryContentsTests`, which checks the partition rather than trusting the two
    /// definitions to stay in step.
    public var gridded: ArraySlice<CaptureSummary> { captures.dropFirst() }

    /// The same list with one recording gone.
    ///
    /// Returns a value rather than mutating in place, because the caller has to be able to ask
    /// "did this change anything?" before assigning — see `LibraryAction`. Removing a recording
    /// the list does not hold gives back an equal value, so the assignment can be skipped and the
    /// rows left alone.
    public func removingCapture(id: String) -> LibraryContents {
        LibraryContents(waiting: waiting, captures: captures.filter { $0.id != id })
    }

    /// The same list with one queued recording gone.
    ///
    /// Not used by the library today — a discard goes through `CaptureCoordinator`, which
    /// publishes, and the reload that follows replaces the whole value. Here because the
    /// symmetry is the point: if a screen ever does want to drop a waiting row on the spot, this
    /// is the shape that does it once rather than the shape that crashes.
    public func removingWaiting(clientId: UUID) -> LibraryContents {
        LibraryContents(
            waiting: waiting.filter { $0.payload.clientId != clientId }, captures: captures
        )
    }
}

/// A change the library makes to a recording itself, and what it owes the screen afterwards.
///
/// The crash this enum guards against was not a mistake in any one line. `delete` removed the row
/// locally *and* asked for a full reload, so one tap changed the rows twice. Both halves were
/// individually reasonable — the local removal so the row goes the instant the server confirms,
/// the reload because the server is the source of truth — and the combination was fatal.
///
/// Writing the two halves down as one table makes the combination visible, and makes it something
/// a test can check across every case rather than something a reader has to notice. The invariant
/// is in `LibraryContentsTests`: no action may both put the rows right itself and ask for them to
/// be re-read.
public enum LibraryAction: CaseIterable, Equatable, Sendable {

    /// The one irreversible thing the app can do. The row must go immediately — a recording the
    /// user just confirmed deleting must not sit there looking alive for a network round trip —
    /// so this is the action that puts the rows right itself.
    case deleteCapture

    /// A new title. Nothing is added or removed, and the new title has to come from the server
    /// rather than from what was typed, because the server trims it.
    case renameCapture

    /// Moved into a folder, or out of one. Whether this adds, removes or keeps a row depends on
    /// which slice is on screen, which is exactly the sort of thing not to work out locally.
    case fileCapture

    /// A folder was made. No recording moved, so no row is added or removed — but the folder list
    /// changed, and rows and folders come back from the server together in one fetch. See
    /// `LibraryRefresh.rows`.
    case createFolder

    /// A folder was renamed, recoloured, given a subject, or any combination — one edit sheet
    /// sends all three, so there is one case for all three.
    ///
    /// This looks like it should not touch the rows at all, and it does. A card's footer names the
    /// folder it is filed in, and — since folders can carry a colour the user chose — a card's
    /// *fill* is that folder's tint. Recolouring a folder repaints every recording in it. Nothing
    /// is added or removed, so the row count is untouched, which is why this is a re-read rather
    /// than a local edit.
    case editFolder

    /// A folder was deleted. **Every recording in it survives, unfiled** — so if the library is
    /// showing that folder, every row on screen moves; if it is showing All, every row that was in
    /// it changes colour and loses its footer. Neither is something to work out locally.
    case deleteFolder

    /// Whether the screen puts the rows right itself, on the spot, the moment the server confirms.
    ///
    /// True for exactly one case, and it should stay that way unless there is a reason as good as
    /// delete's. Every local edit is a second opinion about what the server holds, and a second
    /// opinion is a thing that can be wrong.
    ///
    /// **Note what this means for the folder screens.** Renaming or recolouring a folder from the
    /// edit sheet is `false` here, so the sheet must not also poke the rows itself: the only thing
    /// it does is publish, the library reloads once, and `show(_:)` is called once. The delete
    /// crash came from a screen doing both halves, and a sheet is exactly where the second half
    /// gets added by somebody who cannot see the first.
    public var rewritesRowsOnTheSpot: Bool {
        switch self {
        case .deleteCapture: return true
        case .renameCapture, .fileCapture, .createFolder, .editFolder, .deleteFolder: return false
        }
    }

    /// What has to be re-read from the server once the action has been made.
    public var refresh: LibraryRefresh {
        switch self {
        // Folders only, and that is not a shortcut — it is the whole fix. Deleting a recording
        // changes a folder's `captureCount`, which the phone cannot work out for itself because
        // the list is paged and the count is not. Re-reading folders changes no rows, so it
        // cannot collide with the removal animation the local edit just started.
        case .deleteCapture: return LibraryRefresh(rows: false, folders: true)
        case .renameCapture: return LibraryRefresh(rows: true, folders: true)
        case .fileCapture: return LibraryRefresh(rows: true, folders: true)
        // All three folder actions re-read both, and `rows: true` is not padding on the first of
        // them: the library fetches rows and folders in one request, so "re-read the folders" after
        // a create is *spelled* `rows: true`. See `LibraryRefresh.rows`. The alternative —
        // `rows: false, folders: true` — routes through `reloadFolders()`, which is the path that
        // exists to be safe during a row-removal animation, and using it where no row was removed
        // buys nothing and hides which actions genuinely need it.
        case .createFolder: return LibraryRefresh(rows: true, folders: true)
        case .editFolder: return LibraryRefresh(rows: true, folders: true)
        case .deleteFolder: return LibraryRefresh(rows: true, folders: true)
        }
    }
}

/// What a screen must re-read after making a change.
///
/// Two independent flags rather than an enum of combinations, because they answer two different
/// questions and the dangerous case is a particular *pair* of answers — `rows` true alongside
/// `LibraryAction.rewritesRowsOnTheSpot` — which is easier to see, and to test for, when the two
/// are separate.
public struct LibraryRefresh: Equatable, Sendable {

    /// Whether the rows must come back from the server. Implies the folder list comes with them:
    /// the library fetches both together, because a row cannot name the folder it is in without
    /// the folder list, and the folder menu cannot offer anywhere to go without it.
    public let rows: Bool

    /// Whether the folder list and its counts must be re-read.
    ///
    /// Never false for any action today, and deliberately so. A delete that skipped this would
    /// trade a crash for a folder menu reading "Week 3 (7)" over six recordings, which is a
    /// quieter bug and a worse one — nothing on screen would ever look wrong enough to report.
    public let folders: Bool

    public init(rows: Bool, folders: Bool) {
        self.rows = rows
        self.folders = folders
    }
}
