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
    func run(
        create: () async throws -> String,
        recordCreated: (String) async -> Void,
        move: (String) async throws -> Void
    ) async throws(Failure) {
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
        do {
            try await move(folderId)
        } catch {
            throw .move(error)
        }
    }
}
