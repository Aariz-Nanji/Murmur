import Foundation
import Observation

/// One Drive change at a time, held from before the first suspension until its reload has landed.
///
/// The bug: the pairing screens guarded on `isBusy`, but setting the default folder, pairing and
/// unpairing never set it, so two taps could send overlapping writes, and a reload from one could
/// land after (and overwrite) the reload from the next. Taken synchronously on the main actor, so
/// a second tap in the same turn already sees it held.
///
/// Compiled straight into the test bundle (no MurmurKit), like `DriveStopLogic`.
@MainActor
@Observable
final class DriveMutationGate {

    /// A change, or a browser trip, is in flight. What the screens' spinners and guards read.
    private(set) var isHeld = false

    /// Bumped each time a change starts, so a plain reload that began before it can tell its
    /// answer is stale.
    @ObservationIgnored private(set) var generation = 0

    /// Run `body` holding the gate, or answer nil without running it when the gate is held.
    func run<T>(_ body: () async -> T) async -> T? {
        guard !isHeld else { return nil }
        isHeld = true
        generation += 1
        defer { isHeld = false }
        return await body()
    }

    /// Taken by a reload that is not part of a change, before it suspends.
    func readToken() -> Int { generation }

    /// Whether a reload that took `token` may still apply its answer: no change has started since,
    /// and none is in flight (the change's own reload will bring the newer state).
    func mayApply(_ token: Int) -> Bool { !isHeld && token == generation }

    /// What a plain read may publish: its answer, or its error, or nothing when it is stale. Both
    /// halves are fenced: a stale error is as wrong as a stale value (it can paint "offline" over a
    /// change that worked).
    func admit<T>(_ token: Int, _ value: T) -> T? { mayApply(token) ? value : nil }

    /// A plain read, start to finish: its answer if no change started while it was in flight (and
    /// none is in flight now), else nil. A read that failed answers nil too.
    ///
    /// For a read whose answer is published in more than one step, like the list of active runs,
    /// so the token is taken before the request leaves and checked before anything is published.
    func read<T>(_ fetch: () async throws -> T) async -> T? {
        let token = readToken()
        guard let value = try? await fetch() else { return nil }
        return admit(token, value)
    }

    /// What a change reports: its own failure, else its reload's. A write that worked whose reload
    /// failed is not a success: the screen has not re-read the pairings it shows.
    static func outcome(write: String?, reload: String?) -> String? { write ?? reload }
}

/// A read's failure as a value, so it can be fenced like an answer.
struct DriveReadFailure: Equatable {
    let sentence: String
    init(_ sentence: String) { self.sentence = sentence }
}

/// What the "Folders in Drive" list shows. A failed load is its own state, with Retry, so it is
/// never shown as "No folders yet" (which hid the pairings that exist).
enum DrivePairingsLoadState: Equatable {
    case loading
    case loaded(count: Int)
    case empty
    case failed(String)

    /// After a load: the folder count it returned, or the sentence for why it failed.
    static func after(folderCount: Int?, failure: String?) -> DrivePairingsLoadState {
        if let failure { return .failed(failure) }
        guard let folderCount, folderCount > 0 else { return .empty }
        return .loaded(count: folderCount)
    }
}
