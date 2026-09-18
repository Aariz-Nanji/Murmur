import AVFoundation
import Foundation
import MurmurKit
import Observation
// For UIApplication.didBecomeActiveNotification — see observeInterruptions().
import UIKit

/// Records a lecture to disk as AAC, and survives everything a phone does during one.
///
/// Deliberately unclever, because a lecture happens once (§4):
/// - `AVAudioRecorder` writes continuously to a file, so a crash costs seconds, not the lecture.
/// - The audio background mode keeps it running through screen lock.
/// - Interruptions pause and resume; the gap becomes a segment boundary rather than silence
///   nobody knows about.
///
/// Every decision about *what the interruption means* lives in `RecordingSession`, which is pure
/// and tested. This class is the plumbing that feeds it.
@MainActor
@Observable
public final class AudioRecorderService {

    public enum RecordingError: LocalizedError {
        case microphoneDenied
        case notEnoughSpace(minutesAvailable: Int)
        case engineFailed(String)

        public var errorDescription: String? {
            switch self {
            case .microphoneDenied:
                return "Murmur needs microphone access to record. Enable it in Settings."
            case .notEnoughSpace(let minutes):
                return "Not enough free space — only about \(minutes) minutes could be recorded. Free up space and try again."
            case .engineFailed(let detail):
                return "Recording could not start: \(detail)"
            }
        }
    }

    public private(set) var session: RecordingSession?
    public private(set) var level: Float = 0
    public private(set) var elapsed: TimeInterval = 0
    public private(set) var diskWarning: DiskSpaceGuard.Warning = .none

    /// The last few seconds of input level, for the waveform on the recording screen.
    ///
    /// Fed from the same tick as `level` rather than from a second timer. Two clocks sampling one
    /// meter is two things to stop on pause, and the one that gets forgotten is the one that keeps
    /// a 20 Hz timer alive for ninety minutes of paused lecture.
    public private(set) var waveform = WaveformTrace()

    /// How long this phone could still record, in seconds, as of the last tick.
    ///
    /// Shown under the timer, so the user finds out about a full disk while there is still
    /// something they can do about it rather than at minute seventy. Read from the same guard that
    /// produces `diskWarning`, one tick at a time, because `maximumRecordableSeconds` hits the
    /// filesystem and doing it per tick would be twenty stats a second.
    public private(set) var recordableSeconds: Int = 0

    /// Whether a lecture is in progress — recording, paused, or interrupted.
    ///
    /// The question the library asks before starting a new one. `session?.state == .recording`
    /// would be the wrong check in exactly the case this build introduces: the recording screen can
    /// now be minimised while paused, and a Record button that came back to life then would open a
    /// second microphone over the top of the first. See `RecordingSession.isLive`.
    public var isCapturing: Bool { session?.isLive ?? false }

    /// Whether the user paused this. Distinct from an interruption, which the app resumes itself.
    public var isPaused: Bool { session?.state == .paused }

    private var recorder: AVAudioRecorder?
    private var fileURL: URL?
    private var ticker: Timer?

    /// The dBFS-to-bar-height mapping and its smoothing filter.
    ///
    /// Stateful — it holds the last smoothed value — so it is reset wherever `waveform` is, and for
    /// the same reason: a filter carried across recordings would open the next lecture part-way up
    /// from the end of the last one, which on a screen whose entire job is "is the microphone
    /// live?" is a lie in the one direction that matters.
    private var envelope = InputLevel()
    /// Counts ticks between filesystem reads — see `tick()`.
    private var ticksSinceDiskRead = 0
    private let guardian: DiskSpaceGuard

    /// Tokens for the block-based observers, so they can actually be removed.
    ///
    /// `stop()` used to call `removeObserver(self)`, which silently does nothing here: that form
    /// only removes observers registered with `addObserver(_:selector:name:object:)`, and these
    /// are registered with the block-based API, which makes the returned token the observer —
    /// not `self`. The observers therefore accumulated one set per recording, so by the third
    /// lecture a single phone call would run the interruption handler three times.
    private var observerTokens: [any NSObjectProtocol] = []

    public init() {
        guardian = DiskSpaceGuard(directory: Self.recordingsDirectory)
    }

    public static var recordingsDirectory: URL {
        let base = URL.documentsDirectory.appendingPathComponent("Recordings", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }

    /// Where a capture's audio lives on this phone.
    ///
    /// The one place that knows the naming rule. It used to be written out inline in `start()`
    /// alone, which was fine while nothing else ever had to *find* a recording again — and stopped
    /// being fine the moment something had to delete one. Two copies of "clientId, lowercased,
    /// dot m4a" is precisely the kind of duplication that leaves a file behind for ever when one
    /// of them changes.
    public static func recordingURL(for clientId: UUID) -> URL {
        recordingsDirectory.appendingPathComponent("\(clientId.uuidString.lowercased()).m4a")
    }

    // MARK: - Lifecycle

    /// Takes no title, and used to.
    ///
    /// The parameter was accepted and never read — nothing in this file ever touched it — and the
    /// name a recording ended up with was computed a second time, from a second `Date()`, at
    /// Stop. A ninety-minute lecture was therefore named for the moment it *finished*: "Lecture —
    /// 17 Sep 2025 at 16:00" over a two-thirty lecture. Removing the parameter rather than wiring
    /// it up is the right repair, because this class has no business holding a title: it records
    /// audio. What the recording is called is decided once, before the microphone opens, and
    /// carried in a `CapturePlan`.
    public func start(type: CaptureType) throws {
        // Refuse before recording rather than dying at minute 70.
        guard guardian.canRecord(forSeconds: 3600) else {
            throw RecordingError.notEnoughSpace(minutesAvailable: guardian.maximumRecordableSeconds / 60)
        }

        let audio = AVAudioSession.sharedInstance()
        do {
            try audio.setCategory(.playAndRecord, mode: .spokenAudio, options: [.allowBluetooth])
            try audio.setActive(true)
        } catch {
            throw RecordingError.engineFailed(error.localizedDescription)
        }

        var newSession = RecordingSession(type: type)
        let url = Self.recordingURL(for: newSession.clientId)

        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 16_000,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 32_000,
        ]

        do {
            let recorder = try AVAudioRecorder(url: url, settings: settings)
            recorder.isMeteringEnabled = true
            guard recorder.record() else {
                throw RecordingError.engineFailed("the recorder refused to start")
            }
            self.recorder = recorder
            self.fileURL = url
        } catch let error as RecordingError {
            throw error
        } catch {
            throw RecordingError.engineFailed(error.localizedDescription)
        }

        newSession.start(at: ProcessInfo.processInfo.systemUptime)
        session = newSession
        level = 0
        elapsed = 0
        envelope.reset()
        waveform.reset()
        recordableSeconds = guardian.maximumRecordableSeconds
        observeInterruptions()
        startTicking()
    }

    public func stop() -> URL? {
        ticker?.invalidate(); ticker = nil
        recorder?.stop(); recorder = nil
        session?.finish(at: ProcessInfo.processInfo.systemUptime)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        stopObserving()
        level = 0
        envelope.reset()
        waveform.reset()
        return fileURL
    }

    public func addBookmark(label: String? = nil) {
        session?.addBookmark(at: ProcessInfo.processInfo.systemUptime, label: label)
    }

    // MARK: - A pause the user asked for

    /// Stop capturing, at the user's request, without ending the recording.
    ///
    /// Three things happen and each one is load-bearing:
    ///
    /// - `AVAudioRecorder.pause()` rather than `stop()`. `stop()` finalises the `.m4a` and closes
    ///   it; a later `record()` on the same URL starts a *new* file and the first half of the
    ///   lecture is overwritten. `pause()` leaves the file open and `record()` appends to it, which
    ///   is what "resume must append to the same recording" means at the AVFoundation level.
    /// - The session banks its time and records a segment boundary — the same mechanism a phone
    ///   call goes through. See `RecordingSession.pause(at:)`.
    /// - The 20 Hz ticker is invalidated. Nothing it computes can change while paused: `elapsed`
    ///   is frozen by the banking, the meter reads a paused recorder, and a timer that fires
    ///   seventy-two thousand times an hour to write the same three values is exactly the cost this
    ///   screen cannot afford.
    ///
    /// `elapsed` is written once here rather than left where the last tick put it, so the number
    /// the user is looking at when they press Pause is the number it freezes on — up to 100 ms out
    /// otherwise, which is visible because the digits stop.
    public func pause() {
        guard session?.state == .recording else { return }
        let now = ProcessInfo.processInfo.systemUptime

        recorder?.pause()
        session?.pause(at: now)
        ticker?.invalidate(); ticker = nil

        if let session { elapsed = session.elapsed(at: now) }
        level = 0
        // The trace itself is deliberately *not* reset — the frozen bars are the signal that
        // nothing is being captured. The filter behind them is, so that resuming rises out of
        // silence rather than picking up wherever the last syllable before the pause left it.
        envelope.reset()
    }

    /// Carry on with the same recording.
    ///
    /// Appends: same file, same `clientId`, same bookmarks, same banked seconds. The only new thing
    /// on the far side of it is a segment boundary saying where the gap was.
    ///
    /// If the audio session cannot be taken back — something else owns the microphone, which in
    /// practice means a call — the recording is handed to the interruption machinery rather than
    /// left stuck under a Resume button that does nothing. `resumeIfInterrupted` retries on
    /// `.ended` and on every foregrounding, so the lecture comes back by itself. See
    /// `RecordingSession.interruptWhilePaused()`.
    @discardableResult
    public func resumeFromPause() -> Bool {
        guard session?.state == .paused else { return false }

        do {
            try AVAudioSession.sharedInstance().setActive(true)
        } catch {
            session?.interruptWhilePaused()
            return false
        }

        guard recorder?.record() == true else {
            session?.interruptWhilePaused()
            return false
        }

        session?.resumeFromPause(at: ProcessInfo.processInfo.systemUptime)
        startTicking()
        return true
    }

    // MARK: - Interruptions

    private func observeInterruptions() {
        stopObserving()

        // The `.ended` notification is not a reliable wake-up on its own.
        //
        // `UIBackgroundModes: audio` keeps the app alive only while it is *actively* recording.
        // A recorder paused by a phone call does not qualify, so iOS may suspend the app for the
        // duration of the call — and a suspended app is not delivered the `.ended` notification
        // when the call finishes. Returning to the foreground is the other, more dependable
        // signal that the interruption is over, so both are wired to the same idempotent resume.
        observerTokens.append(NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.resumeIfInterrupted() }
        })

        // **A user pause does not survive the app leaving the foreground, on purpose.**
        //
        // This is the same hazard the comment above describes, pointed at a pause the *user* asked
        // for, and it is worse rather than better. `UIBackgroundModes: audio` keeps the app alive
        // only while it is actively recording; a paused `AVAudioRecorder` does not qualify. A phone
        // call is at least bounded and ends with a `.ended` notification that the app may still
        // get. A user pause is unbounded — somebody presses Pause, locks the phone and puts it in a
        // pocket for the rest of the lecture — and iOS will suspend the app and, under memory
        // pressure, terminate it outright. There is no notification for that.
        //
        // What terminating costs here is not "the pause is forgotten". `AVAudioRecorder` writes an
        // `.m4a`, and an `.m4a` is only playable once `stop()` has written its index — a file whose
        // recorder was killed mid-recording has no `moov` atom, so `AVAudioFile` cannot open it and
        // the lecture cannot be transcribed. That is the whole lecture, not the paused part of it,
        // and §4 says a lecture happens once.
        //
        // So: **leaving the foreground while paused resumes the recording.** Capture restarts, the
        // audio background mode applies again, and the app stays alive through lock and through the
        // home screen exactly as it does during ordinary recording. The cost is some audio the user
        // meant to skip; the alternative is an unreadable file. It is also not silent — the pause
        // recorded a segment boundary on the way in, the timer is visibly running again on the way
        // back, and the recording screen says this will happen *before* it does, next to the Pause
        // button, rather than apologising afterwards.
        //
        // `didEnterBackground` and not `willResignActive`. `willResignActive` also fires for a
        // pulled-down notification centre, a control centre swipe and an incoming call banner —
        // none of which suspends anything — and resuming on those would mean the Pause button
        // stopped working whenever a notification arrived. `didEnterBackground` is delivered for
        // the two cases that actually lead to suspension, screen lock and backgrounding, and it is
        // delivered *before* the app is suspended, with execution time left to act on it.
        observerTokens.append(NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.resumeIfPausedOnLeavingForeground() }
        })

        observerTokens.append(NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] note in
            // `Notification` itself isn't `Sendable` (its `userInfo` is an untyped dictionary),
            // so it cannot be sent into the `@MainActor` task below under Swift 6 strict
            // concurrency. Pull out the two plain, Sendable values we actually need first.
            let rawType = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let rawOptions = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt
            Task { @MainActor in self?.handle(rawType: rawType, rawOptions: rawOptions) }
        })
    }

    /// Registering twice for the same recording would run every handler twice, so clear first.
    private func stopObserving() {
        for token in observerTokens { NotificationCenter.default.removeObserver(token) }
        observerTokens.removeAll()
    }

    private func handle(rawType: UInt?, rawOptions: UInt?) {
        guard let rawType, let type = AVAudioSession.InterruptionType(rawValue: rawType) else { return }

        let now = ProcessInfo.processInfo.systemUptime
        switch type {
        case .began:
            recorder?.pause()
            session?.interrupt(at: now)
        case .ended:
            // Deliberately NOT gated on `.shouldResume`.
            //
            // That flag is playback-oriented and is routinely absent after a declined call, so
            // requiring it meant a lecture silently stopped recording and never restarted — the
            // user only discovered it afterwards. For a recorder the intent is unambiguous: the
            // user pressed record and has not pressed stop. Attempt to resume and let the
            // attempt fail if the session genuinely is not available.
            _ = rawOptions
            resumeIfInterrupted()
        @unknown default:
            break
        }
    }

    /// The app is going into the background with the recording paused — get capturing again.
    ///
    /// See the note in `observeInterruptions()` for why this is not optional. In short: a paused
    /// recorder does not hold the audio background mode, a suspended app can be terminated without
    /// warning, and an `.m4a` whose recorder was terminated has no index and cannot be read back at
    /// all. Resuming trades audio the user wanted to skip for a lecture that survives.
    ///
    /// A failure here is not a dead end. `resumeFromPause` hands the session to the interruption
    /// machinery when the microphone is genuinely unavailable, and that path retries on `.ended`
    /// and on every foregrounding.
    private func resumeIfPausedOnLeavingForeground() {
        guard session?.state == .paused else { return }
        resumeFromPause()
    }

    /// Try to get back to recording after an interruption. Safe to call repeatedly.
    ///
    /// Returns silently if there is nothing to resume, so both callers — the `.ended`
    /// notification and the app returning to the foreground — can just call it.
    func resumeIfInterrupted() {
        guard session?.state == .interrupted else { return }

        do {
            try AVAudioSession.sharedInstance().setActive(true)
        } catch {
            // Something else still owns the session — another call, Siri. Leave the session
            // interrupted; the next foreground or `.ended` will try again.
            return
        }

        if recorder?.record() == true {
            session?.resume(at: ProcessInfo.processInfo.systemUptime)
            startTicking()
        }
    }

    // MARK: - Metering

    /// Ticks per second, and therefore how often the meter is read and a bar is appended.
    ///
    /// Taken from `WaveformTrace` rather than written here, because the recording screen scrolls
    /// the waveform by exactly one bar-width per interval. Two copies of this number would mean a
    /// waveform that travelled at a different speed from the data filling it, drifting further out
    /// of step for as long as the lecture ran.
    private static var ticksPerSecond: Int {
        Int((1 / WaveformTrace.sampleInterval).rounded())
    }

    private func startTicking() {
        ticker?.invalidate()
        ticker = Timer.scheduledTimer(
            withTimeInterval: WaveformTrace.sampleInterval, repeats: true
        ) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    private func tick() {
        guard let recorder, let session else { return }
        recorder.updateMeters()

        // dBFS in, bar height out. All of the judgement — where silence is, where the top of the
        // frame is, and the loudness curve between them — lives in `InputLevel`, where it can be
        // tested against numbers instead of squinted at on a phone. `follow` also smooths, which
        // is what stops each bar snapping to its new height every 50 ms.
        //
        // This used to be `max(0, min(1, (db + 50) / 50))` with a square root on top, which is a
        // compressing curve applied to an already-compressed one: an empty lecture theatre drew at
        // 0.40 and normal speech at 0.78, so the waveform lived permanently in the middle of its
        // own frame and most of its visible movement was metering noise. See `InputLevel`.
        level = envelope.follow(dBFS: recorder.averagePower(forChannel: 0))
        waveform.append(level)

        // **Written only when the second it displays changes, which is once a second.**
        //
        // `elapsed` is an `@Observable` property read by `RecordingView.body`, and the only things
        // that read it — the "00:42:13" timer, its spoken equivalent, and the disk guard — all
        // truncate it to whole seconds. Writing it every tick therefore invalidated and rebuilt the
        // entire recording screen twenty times a second to produce the same nine characters. This
        // is the change that pays for the faster meter: body evaluations drop from ten a second to
        // one, while the waveform gets twice the data it had.
        let seconds = session.elapsed(at: ProcessInfo.processInfo.systemUptime)
        if Int(seconds) != Int(elapsed) { elapsed = seconds }

        // Free space once a second, not on every tick.
        //
        // `maximumRecordableSeconds` stats the filesystem, and `warning(afterSeconds:)` calls it
        // again — so this would otherwise be two volume reads every 50 ms for the length of a
        // lecture. Counted in ticks rather than hard-coded, so raising the meter rate again does
        // not quietly turn one filesystem read per second into two. Costs nothing a person can
        // see: free space moves in megabytes over minutes, and the sentence it produces is
        // "about 3 h 20 min of space".
        ticksSinceDiskRead += 1
        guard ticksSinceDiskRead >= Self.ticksPerSecond else { return }
        ticksSinceDiskRead = 0
        recordableSeconds = guardian.maximumRecordableSeconds
        diskWarning = guardian.warning(afterSeconds: Int(elapsed))
    }
}
