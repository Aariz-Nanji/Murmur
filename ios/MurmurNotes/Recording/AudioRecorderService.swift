import AVFoundation
import Foundation
import MurmurKit
import Observation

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

    private var recorder: AVAudioRecorder?
    private var fileURL: URL?
    private var ticker: Timer?
    private let guardian: DiskSpaceGuard

    public init() {
        guardian = DiskSpaceGuard(directory: Self.recordingsDirectory)
    }

    public static var recordingsDirectory: URL {
        let base = URL.documentsDirectory.appendingPathComponent("Recordings", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }

    // MARK: - Lifecycle

    public func start(type: CaptureType, title: String) throws {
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
        let url = Self.recordingsDirectory
            .appendingPathComponent("\(newSession.clientId.uuidString.lowercased()).m4a")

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
        observeInterruptions()
        startTicking()
    }

    public func stop() -> URL? {
        ticker?.invalidate(); ticker = nil
        recorder?.stop(); recorder = nil
        session?.finish(at: ProcessInfo.processInfo.systemUptime)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        NotificationCenter.default.removeObserver(self)
        return fileURL
    }

    public func addBookmark(label: String? = nil) {
        session?.addBookmark(at: ProcessInfo.processInfo.systemUptime, label: label)
    }

    // MARK: - Interruptions

    private func observeInterruptions() {
        NotificationCenter.default.addObserver(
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
        }
    }

    private func handle(rawType: UInt?, rawOptions: UInt?) {
        guard let rawType, let type = AVAudioSession.InterruptionType(rawValue: rawType) else { return }

        let now = ProcessInfo.processInfo.systemUptime
        switch type {
        case .began:
            recorder?.pause()
            session?.interrupt(at: now)
        case .ended:
            // Only resume if the system says we may. Forcing it fights whatever took the session.
            let options = rawOptions.map { AVAudioSession.InterruptionOptions(rawValue: $0) }
            guard options?.contains(.shouldResume) == true else { return }
            try? AVAudioSession.sharedInstance().setActive(true)
            if recorder?.record() == true { session?.resume(at: now) }
        @unknown default:
            break
        }
    }

    // MARK: - Metering

    private func startTicking() {
        ticker?.invalidate()
        ticker = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    private func tick() {
        guard let recorder, let session else { return }
        recorder.updateMeters()
        // dBFS is logarithmic and mostly negative; map the useful -50...0 band onto 0...1.
        let db = recorder.averagePower(forChannel: 0)
        level = max(0, min(1, (db + 50) / 50))

        elapsed = session.elapsed(at: ProcessInfo.processInfo.systemUptime)
        diskWarning = guardian.warning(afterSeconds: Int(elapsed))
    }
}
