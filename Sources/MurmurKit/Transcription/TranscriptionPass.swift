import Foundation

/// Everything one checkpointed pass over one recording needs besides the samples.
///
/// A struct rather than five parameters on `TranscriptionPipeline.transcribe`, so adding the next
/// one does not mean touching every conformance — the Mac's meeting pipeline, the test doubles and
/// the iPhone's speech pipeline all take this one value.
public struct TranscriptionPassContext: Sendable {

    /// Which recording. Part of a checkpoint's identity.
    public let clientId: UUID

    /// Where a previous pass stopped, if one did. The pass checks it is compatible before trusting
    /// it; an incompatible one is ignored and the pass starts from zero.
    public let resumingFrom: TranscriptCheckpoint?

    /// Called after every chunk with the updated checkpoint. Expected to write it durably before
    /// returning; the pass does not continue until it has.
    public let checkpoint: @Sendable (TranscriptCheckpoint) async -> Void

    /// Called before every chunk. Waits while the phone is too hot, or while a recording is in
    /// progress, and throws `CancellationError` if the pass is cancelled while it waits.
    public let betweenChunks: @Sendable () async throws -> Void

    /// 0...1 as chunks complete. Starts at the checkpoint's fraction on a resume, so a bar never
    /// jumps back to zero for work already done.
    public let progress: @Sendable (Double) -> Void

    public init(
        clientId: UUID,
        resumingFrom: TranscriptCheckpoint? = nil,
        checkpoint: @escaping @Sendable (TranscriptCheckpoint) async -> Void = { _ in },
        betweenChunks: @escaping @Sendable () async throws -> Void = {},
        progress: @escaping @Sendable (Double) -> Void = { _ in }
    ) {
        self.clientId = clientId
        self.resumingFrom = resumingFrom
        self.checkpoint = checkpoint
        self.betweenChunks = betweenChunks
        self.progress = progress
    }
}

// MARK: - Pacing

/// What the device is like right now, as far as a long pass cares.
public struct DeviceConditions: Equatable, Sendable {

    /// `ProcessInfo.ThermalState`, restated so this type has no platform dependency to explain.
    public enum Thermal: Int, Comparable, Sendable {
        case nominal, fair, serious, critical
        public static func < (a: Thermal, b: Thermal) -> Bool { a.rawValue < b.rawValue }
    }

    public var thermal: Thermal
    public var isLowPowerMode: Bool
    /// A recording is in progress in this process. Transcription gives way to it entirely.
    public var isRecording: Bool

    public init(thermal: Thermal = .nominal, isLowPowerMode: Bool = false, isRecording: Bool = false) {
        self.thermal = thermal
        self.isLowPowerMode = isLowPowerMode
        self.isRecording = isRecording
    }
}

/// Whether to start the next chunk now.
public enum PacingDecision: Equatable, Sendable {
    case proceed
    /// Rest this long, then start the chunk regardless.
    case rest(seconds: Double)
    /// Do not start the chunk. Look again after this long.
    case hold(seconds: Double)
}

/// The rule for backing off, as a pure function a test can read.
///
/// **Recording beats transcribing, always.** A lecture happens once; a transcript can be made any
/// time. Two ~600 MB models and the Neural Engine competing with a live microphone is how a
/// recording gets a glitch, or how the process gets jetsammed holding both. The app also stops the
/// pass outright when a recording starts (see `BackgroundTranscription.preemptForRecording`); this
/// hold is the second line, for a pass that starts while a recording is already running — a
/// background task the system happened to launch mid-lecture.
///
/// **Critical heat holds; serious heat rests.** At `.critical` iOS is about to throttle hard and the
/// user's phone is uncomfortable in a pocket, so nothing runs until it cools. At `.serious` a pause
/// between chunks lets it shed heat without stalling the lecture for ever.
///
/// **Low Power Mode rests briefly.** The user pressed Stop and asked for this work, so it is not
/// refused — but a short gap per chunk roughly halves the duty cycle, which is what Low Power Mode
/// is asking every app for.
public enum TranscriptionPacing {

    public static let recordingRecheckSeconds: Double = 5
    public static let criticalRecheckSeconds: Double = 30
    public static let seriousRestSeconds: Double = 10
    public static let lowPowerRestSeconds: Double = 2

    public static func decide(_ conditions: DeviceConditions) -> PacingDecision {
        if conditions.isRecording { return .hold(seconds: recordingRecheckSeconds) }
        switch conditions.thermal {
        case .critical: return .hold(seconds: criticalRecheckSeconds)
        case .serious: return .rest(seconds: seriousRestSeconds)
        case .nominal, .fair: break
        }
        if conditions.isLowPowerMode { return .rest(seconds: lowPowerRestSeconds) }
        return .proceed
    }

    /// Wait until the next chunk may start. Throws `CancellationError` if cancelled while waiting —
    /// a hold must never outlive the pass that asked for it.
    public static func awaitClearance(
        conditions: @Sendable () async -> DeviceConditions,
        sleep: @Sendable (Double) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }
    ) async throws {
        while true {
            try Task.checkCancellation()
            switch decide(await conditions()) {
            case .proceed:
                return
            case .rest(let seconds):
                try await sleep(seconds)
                return
            case .hold(let seconds):
                try await sleep(seconds)
            }
        }
    }
}

// MARK: - Why a pass stopped

/// Why the pass being cancelled is being cancelled, said by whoever cancels it.
///
/// Cancellation itself carries no reason, and the reason decides what the row says afterwards:
/// a pass the user stopped from the system UI reads "Transcribing did not finish" and waits for a
/// tap, while one iOS took away, or that a new recording pre-empted, reads as paused and resumes on
/// its own. The canceller writes the reason here *before* cancelling — synchronously, because an
/// expiration handler has no time to hop to an actor — and `CaptureFinisher` reads it when the
/// cancellation arrives.
public final class TranscriptionStopSignal: @unchecked Sendable {

    private let lock = NSLock()
    private var reason: TranscriptionFailureReason?

    public init() {}

    /// Say why, then cancel. The first reason given wins until it is consumed: an expiration that
    /// arrives after a pre-emption does not relabel it.
    public func request(_ reason: TranscriptionFailureReason) {
        lock.lock(); defer { lock.unlock() }
        if self.reason == nil { self.reason = reason }
    }

    /// The reason, cleared. Nil when nobody said — which is read as a failure.
    public func consume() -> TranscriptionFailureReason? {
        lock.lock(); defer { lock.unlock() }
        let reason = self.reason
        self.reason = nil
        return reason
    }

    public func clear() { _ = consume() }
}
