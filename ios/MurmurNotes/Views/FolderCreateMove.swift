import Foundation

/// "Move to folder › New folder": create the folder, then move the lecture into it.
///
/// The bug: the two requests were one unit, so the creation was not recorded until the move had
/// settled, and a failed move left a folder that existed with no way to retry only the move (doing
/// it again would create a second folder). This keeps the created folder's id; a retry runs the
/// move alone.
///
/// Compiled straight into the test bundle (no MurmurKit), like `DriveStopLogic`.
@MainActor
final class FolderCreateMove {

    enum Failure: Error {
        /// Nothing was created. The next `run` creates again.
        case create(any Error)
        /// The folder exists (`createdFolderId`); the next `run` only moves.
        case move(any Error)
    }

    /// Set as soon as the create succeeds, and kept through a failed move.
    private(set) var createdFolderId: String?

    init() {}

    /// - Parameters:
    ///   - create: makes the folder and answers its id. Skipped once a folder has been made.
    ///   - recordCreated: called as soon as the create succeeds, before the move is sent, so the
    ///     library learns of the new folder whatever the move does.
    ///   - move: files the lecture into the folder.
    ///   - mayMove: asked immediately before the move is sent, after every suspension that comes
    ///     before it. False when a later move of the same lecture has been asked for meanwhile:
    ///     the folder is kept, the lecture is left where that later move puts it.
    /// - Returns: whether the lecture was filed by this run.
    @discardableResult
    func run(
        create: () async throws -> String,
        recordCreated: (String) async -> Void,
        mayMove: () -> Bool = { true },
        move: (String) async throws -> Void
    ) async throws(Failure) -> Bool {
        let folderId: String
        if let createdFolderId {
            folderId = createdFolderId
        } else {
            do {
                folderId = try await create()
            } catch {
                throw .create(error)
            }
            createdFolderId = folderId
            await recordCreated(folderId)
        }
        guard mayMove() else { return false }
        do {
            try await move(folderId)
        } catch {
            throw .move(error)
        }
        return true
    }
}

/// Which move of each lecture is the latest one asked for.
///
/// The bug: "New folder" creates the folder, waits for the library to reload its folders, and only
/// then moves the lecture. The row stays usable during that wait, so the student could move the
/// same lecture somewhere else, see that finish, and then have the older create-and-move send its
/// move and put the lecture in the new folder after all. Every move takes a turn here when it is
/// asked for, and a move is sent only while its turn is still the latest for that lecture.
///
/// **One fence for the app, not one per screen.** A lecture can be moved from the Library and
/// from its own screen (which Search also pushes), and a move from one must supersede a move
/// still waiting in the other. A fence owned by a screen cannot see the other screen's moves, so
/// there is no way to make a second one.
@MainActor
final class CaptureMoveFence {

    static let shared = CaptureMoveFence()

    struct Turn: Equatable {
        let captureId: String
        fileprivate let number: Int
    }

    private var latest: [String: Int] = [:]

    private init() {}

    /// Called when the student asks for a move, before anything suspends. Supersedes every
    /// earlier turn for the same lecture.
    func begin(_ captureId: String) -> Turn {
        let number = (latest[captureId] ?? 0) + 1
        latest[captureId] = number
        return Turn(captureId: captureId, number: number)
    }

    func isCurrent(_ turn: Turn) -> Bool { latest[turn.captureId] == turn.number }

    /// Whether a move may be sent now: still the latest turn for its lecture, *and* still the
    /// enrolment the screen asked in. Asked immediately before the request, after every
    /// suspension: a create-and-move waits on its folder reload, and a sign-out (or a new
    /// enrolment) in that wait must not let the move go out with the previous account's client.
    func maySend(_ turn: Turn, under account: AccountFence) -> Bool {
        account.holds && isCurrent(turn)
    }
}
