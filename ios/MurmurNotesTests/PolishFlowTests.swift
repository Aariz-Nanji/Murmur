import Foundation
import XCTest

/// Review findings 10 and 24. `DriveMutationGate.swift` and `FolderCreateMove.swift` are compiled
/// straight into this bundle (no host app).
@MainActor
final class PolishFlowTests: XCTestCase {

    private struct Boom: Error {}

    // MARK: - Finding 24: one Drive change at a time

    /// The bug: set default, pair and unpair never held the busy flag, so a second tap while the
    /// first was suspended sent a second write.
    func testASecondChangeWhileTheFirstIsSuspendedIsRefused() async {
        let gate = DriveMutationGate()
        let writes = Counter()
        let (release, waitForRelease) = Self.latch()

        let first = Task { @MainActor in
            await gate.run { () -> Int in
                writes.value += 1
                await waitForRelease()
                return 1
            }
        }
        await Self.waitUntilHeld(gate)

        let second = await gate.run { () -> Int in
            writes.value += 1
            return 2
        }
        XCTAssertNil(second)
        release()
        let firstResult = await first.value
        XCTAssertEqual(firstResult, 1)
        XCTAssertEqual(writes.value, 1)
        XCTAssertFalse(gate.isHeld)
    }

    /// Held through the change's own reload, not only its write.
    func testTheGateIsHeldThroughEverySuspensionOfTheChange() async {
        let gate = DriveMutationGate()
        var heldDuringReload = false
        _ = await gate.run {
            await Task.yield() // the write
            await Task.yield() // the reload
            heldDuringReload = gate.isHeld
        }
        XCTAssertTrue(heldDuringReload)
        XCTAssertFalse(gate.isHeld)
    }

    /// The bug's other half: a plain reload that began before a change could land after it and
    /// put back the old pairings.
    func testAReloadThatStartedBeforeAChangeIsDropped() async {
        let gate = DriveMutationGate()
        let token = gate.readToken()
        _ = await gate.run { }
        XCTAssertFalse(gate.mayApply(token))
        XCTAssertTrue(gate.mayApply(gate.readToken()))
    }

    func testAReloadIsDroppedWhileAChangeIsInFlight() async {
        let gate = DriveMutationGate()
        let (release, waitForRelease) = Self.latch()
        let change = Task { @MainActor in await gate.run { await waitForRelease() } }
        await Self.waitUntilHeld(gate)
        XCTAssertFalse(gate.mayApply(gate.readToken()))
        release()
        _ = await change.value
    }

    /// The review's case: a connection refresh (or a folder load) that began before a change
    /// published its answer, or its error, over the state the change left. Neither may land.
    func testAStaleReadPublishesNeitherItsValueNorItsError() async {
        let gate = DriveMutationGate()
        let token = gate.readToken()
        _ = await gate.run { }
        XCTAssertNil(gate.admit(token, "old connection"))
        XCTAssertNil(gate.admit(token, DriveReadFailure("You're offline.")))
        let fresh = gate.readToken()
        XCTAssertEqual(gate.admit(fresh, "new connection"), "new connection")
    }

    func testAReadIsNotPublishedWhileAChangeIsInFlight() async {
        let gate = DriveMutationGate()
        let (release, waitForRelease) = Self.latch()
        let change = Task { @MainActor in await gate.run { await waitForRelease() } }
        await Self.waitUntilHeld(gate)
        XCTAssertNil(gate.admit(gate.readToken(), "mid-change"))
        release()
        _ = await change.value
    }

    /// The review's case: the list of active runs was requested, Disconnect ran while it was in
    /// flight (cancelling those runs), and the answer then published them and followed them again.
    func testAnActiveRunsReadThatADisconnectOvertookPublishesNothing() async {
        let gate = DriveMutationGate()
        let (release, waitForRelease) = Self.latch()
        let (started, waitForStart) = Self.latch()

        let read = Task { @MainActor in
            await gate.read { () -> [String] in
                started()
                await waitForRelease()
                return ["run-1"]
            }
        }
        await waitForStart()
        _ = await gate.run { }  // Disconnect, start to finish, while the read is in flight.
        release()
        let published = await read.value
        XCTAssertNil(published)

        // With no change in between, the same read is published; a failed one says nothing.
        let fresh = await gate.read { ["run-2"] }
        XCTAssertEqual(fresh, ["run-2"])
        let failed: [String]? = await gate.read { throw Boom() }
        XCTAssertNil(failed)
    }

    /// And while the change is still in flight.
    func testAnActiveRunsReadThatLandsDuringAChangePublishesNothing() async {
        let gate = DriveMutationGate()
        let (release, waitForRelease) = Self.latch()
        let change = Task { @MainActor in await gate.run { await waitForRelease() } }
        await Self.waitUntilHeld(gate)
        let published = await gate.read { ["run-1"] }
        XCTAssertNil(published)
        release()
        _ = await change.value
    }

    /// The review's other case: a change whose write worked but whose reload failed reported
    /// success, so the screen showed pairings it had not re-read.
    func testAChangesReloadErrorReachesTheCaller() {
        XCTAssertEqual(DriveMutationGate.outcome(write: nil, reload: "Couldn't reach Drive."), "Couldn't reach Drive.")
        XCTAssertEqual(DriveMutationGate.outcome(write: "Refused.", reload: nil), "Refused.")
        XCTAssertNil(DriveMutationGate.outcome(write: nil, reload: nil))
    }

    // MARK: - Finding 24: a failed load is not "No folders yet"

    func testAFailedLoadIsNotShownAsEmpty() {
        XCTAssertEqual(
            DrivePairingsLoadState.after(folderCount: nil, failure: "You're offline."),
            .failed("You're offline.")
        )
        XCTAssertEqual(DrivePairingsLoadState.after(folderCount: 0, failure: nil), .empty)
        XCTAssertEqual(DrivePairingsLoadState.after(folderCount: 3, failure: nil), .loaded(count: 3))
    }

    // MARK: - Finding 10: New folder, then Move

    /// The bug: a failed move left the new folder with no retry but the whole sequence, which made
    /// a second folder. Retrying moves into the folder already made, and the create is recorded
    /// before the move is sent.
    func testAFailedMoveIsRetriedWithoutCreatingAgain() async {
        let flow = FolderCreateMove()
        var creates = 0
        var recorded: [String] = []
        var moves: [String] = []
        var moveFails = true

        do {
            try await flow.run(
                create: { creates += 1; return "folder-new" },
                recordCreated: { recorded.append($0) },
                move: { id in
                    moves.append(id)
                    if moveFails { throw Boom() }
                }
            )
            XCTFail("the move should have failed")
        } catch {
            guard case .move = error else { return XCTFail("wrong failure: \(error)") }
        }
        XCTAssertEqual(recorded, ["folder-new"])
        XCTAssertEqual(flow.createdFolderId, "folder-new")

        moveFails = false
        do {
            try await flow.run(
                create: { creates += 1; return "folder-second" },
                recordCreated: { recorded.append($0) },
                move: { id in moves.append(id) }
            )
        } catch {
            XCTFail("retry failed: \(error)")
        }
        XCTAssertEqual(creates, 1)
        XCTAssertEqual(recorded, ["folder-new"])
        XCTAssertEqual(moves, ["folder-new", "folder-new"])
    }

    /// The create is recorded before the move request is sent, not after it settles.
    func testTheCreateIsRecordedBeforeTheMoveIsSent() async throws {
        let flow = FolderCreateMove()
        var events: [String] = []
        try await flow.run(
            create: { events.append("create"); return "f" },
            recordCreated: { _ in events.append("recorded") },
            move: { _ in events.append("move") }
        )
        XCTAssertEqual(events, ["create", "recorded", "move"])
    }

    func testAFailedCreateIsRetriedAsACreate() async {
        let flow = FolderCreateMove()
        do {
            try await flow.run(create: { throw Boom() }, recordCreated: { _ in }, move: { _ in })
            XCTFail("the create should have failed")
        } catch {
            guard case .create = error else { return XCTFail("wrong failure: \(error)") }
        }
        XCTAssertNil(flow.createdFolderId)
    }

    // MARK: -

    @MainActor private final class Counter { var value = 0 }

    /// Lets the change started in a `Task` reach its first suspension. Bounded, so a gate that is
    /// never held fails the test instead of hanging it.
    /// The review's case: while the new folder's reload was awaited the row stayed actionable, the
    /// student moved the lecture somewhere else, and the older create-and-move then sent its move
    /// and overwrote it. The latest move asked for a lecture is the only one that may file it.
    func testACreateAndMoveSupersededByALaterMoveDoesNotFileTheLecture() async {
        let moves = CaptureMoveFence.shared
        let flow = FolderCreateMove()
        let (release, waitForRelease) = Self.latch()
        var filed: [String] = []

        let older = moves.begin(captureA)
        let run = Task { @MainActor () -> Bool? in
            try? await flow.run(
                create: { "folder-new" },
                recordCreated: { _ in await waitForRelease() },  // the folder reload
                mayMove: { moves.isCurrent(older) },
                move: { filed.append($0) }
            )
        }
        for _ in 0..<1_000 where flow.createdFolderId == nil { await Task.yield() }
        XCTAssertEqual(flow.createdFolderId, "folder-new")

        // The later move, start to finish, while the reload is still out.
        let later = moves.begin(captureA)
        XCTAssertTrue(moves.isCurrent(later))
        XCTAssertFalse(moves.isCurrent(older))
        filed.append("folder-b")

        release()
        let moved = await run.value
        XCTAssertEqual(moved, false, "the superseded move reports that it did not file")
        XCTAssertEqual(filed, ["folder-b"], "the older create-and-move overwrote the later move")
        XCTAssertEqual(flow.createdFolderId, "folder-new", "the folder it made is kept")
    }

    /// Fifth review: the fence belonged to the Library, so a later move made from the lecture's own
    /// screen did not supersede a Library create-and-move still waiting on its reload, which then
    /// overwrote it. There is one fence, and a turn taken anywhere supersedes one taken elsewhere.
    func testALaterMoveFromAnotherScreenSupersedesAWaitingCreateAndMove() async {
        let flow = FolderCreateMove()
        let (release, waitForRelease) = Self.latch()
        let capture = captureA
        var filed: [String] = []

        // The Library's create-and-move.
        let library = CaptureMoveFence.shared.begin(capture)
        let run = Task { @MainActor () -> Bool? in
            try? await flow.run(
                create: { "folder-new" },
                recordCreated: { _ in await waitForRelease() },
                mayMove: { CaptureMoveFence.shared.isCurrent(library) },
                move: { filed.append($0) }
            )
        }
        for _ in 0..<1_000 where flow.createdFolderId == nil { await Task.yield() }

        // The detail screen's move of the same lecture: it reaches the fence its own way.
        let detail = DetailScreenStandIn().beginMove(of: capture)
        filed.append("folder-b")

        release()
        let moved = await run.value
        XCTAssertEqual(moved, false)
        XCTAssertEqual(filed, ["folder-b"], "the Library's older move overwrote the detail screen's")
        XCTAssertTrue(CaptureMoveFence.shared.isCurrent(detail))
    }

    /// The bug: the Library's create-and-move checked only the move turn after its folder reload,
    /// so a sign-out during that wait still sent the PATCH with the previous account's client.
    func testACreateAndMoveIsNotSentAfterTheAccountChanges() async {
        let log = CaptureMutations()
        let account = AccountFence(log: log)
        let flow = FolderCreateMove()
        let turn = CaptureMoveFence.shared.begin(captureA)
        var filed: [String] = []

        let moved = try? await flow.run(
            create: { "folder-new" },
            // Signed out (or enrolled again) while the folder reload was awaited.
            recordCreated: { _ in log.accountChanged() },
            mayMove: { CaptureMoveFence.shared.maySend(turn, under: account) },
            move: { filed.append($0) }
        )

        XCTAssertEqual(moved, false)
        XCTAssertEqual(filed, [], "the move went out under the previous enrolment")
    }

    /// Same account, still the latest turn: the move is sent.
    func testACreateAndMoveUnderTheSameAccountIsSent() async {
        let log = CaptureMutations()
        let account = AccountFence(log: log)
        let turn = CaptureMoveFence.shared.begin(captureB)
        XCTAssertTrue(CaptureMoveFence.shared.maySend(turn, under: account))
        _ = CaptureMoveFence.shared.begin(captureB)
        XCTAssertFalse(CaptureMoveFence.shared.maySend(turn, under: account))
    }

    /// Stands for a second screen: it holds no fence of its own, only the shared one.
    private struct DetailScreenStandIn {
        @MainActor func beginMove(of captureId: String) -> CaptureMoveFence.Turn {
            CaptureMoveFence.shared.begin(captureId)
        }
    }

    private let captureA = "capture-\(UUID().uuidString)"
    private let captureB = "capture-\(UUID().uuidString)"

    /// A move of another lecture supersedes nothing, and an unsuperseded create-and-move files.
    func testAMoveOfAnotherLectureSupersedesNothing() async throws {
        let moves = CaptureMoveFence.shared
        let flow = FolderCreateMove()
        var filed: [String] = []
        let turn = moves.begin(captureA)
        _ = moves.begin(captureB)
        let moved = try await flow.run(
            create: { "folder-new" },
            recordCreated: { _ in },
            mayMove: { moves.isCurrent(turn) },
            move: { filed.append($0) }
        )
        XCTAssertTrue(moved)
        XCTAssertEqual(filed, ["folder-new"])
    }

    private static func waitUntilHeld(_ gate: DriveMutationGate) async {
        for _ in 0..<1_000 where !gate.isHeld { await Task.yield() }
        XCTAssertTrue(gate.isHeld, "the change never held the gate")
    }

    /// A one-shot signal: the first closure releases whoever awaits the second.
    private static func latch() -> (release: @Sendable () -> Void, wait: @Sendable () async -> Void) {
        let (stream, continuation) = AsyncStream<Void>.makeStream()
        return (
            { continuation.yield(); continuation.finish() },
            { for await _ in stream { break } }
        )
    }
}
