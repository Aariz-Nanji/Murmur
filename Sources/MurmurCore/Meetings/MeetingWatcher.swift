import AVFoundation
import AppKit
import CoreAudio
import Foundation

/// The facts `MeetingWatcher` needs from the system, behind a protocol so the decision can be
/// tested without joining a call.
public protocol MeetingEnvironment: Sendable {
    func isMicrophoneInUse() -> Bool
    func runningBundleIDs() -> Set<String>
}

/// Reads the real system. Untested by construction — everything testable lives above it.
public struct SystemMeetingEnvironment: MeetingEnvironment {

    public init() {}

    /// `kAudioDevicePropertyDeviceIsRunningSomewhere` is true when *any* process on the machine
    /// has the device running — which is exactly the question, and is why this works for a call
    /// in a browser tab that owns no app of its own.
    public func isMicrophoneInUse() -> Bool {
        var deviceID = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &deviceID
        ) == noErr, deviceID != 0 else { return false }

        var running: UInt32 = 0
        size = UInt32(MemoryLayout<UInt32>.size)
        address.mSelector = kAudioDevicePropertyDeviceIsRunningSomewhere
        guard AudioObjectGetPropertyData(
            deviceID, &address, 0, nil, &size, &running
        ) == noErr else { return false }

        return running != 0
    }

    public func runningBundleIDs() -> Set<String> {
        Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
    }
}

/// Polls for a call starting and offers once per call.
@MainActor
public final class MeetingWatcher {

    private let environment: MeetingEnvironment
    private var timer: Timer?
    private var suppressed: Set<String> = []

    /// True while a call is in progress, so the offer is made on the *edge* rather than every
    /// tick. Without it a 90-minute class prompts every few seconds.
    private var offering = false

    /// Set by the dictation path while it holds the microphone.
    public var dictationIsActive = false

    /// Carries the bundle ID that triggered the offer, so "Never for this app" has something to
    /// name.
    public var onOffer: ((String) -> Void)?

    public init(environment: MeetingEnvironment = SystemMeetingEnvironment()) {
        self.environment = environment
    }

    /// Five seconds: fast enough that the prompt arrives while the user is still settling into a
    /// class, slow enough that two CoreAudio reads and a process list are free.
    public func start(interval: TimeInterval = 5) {
        stop()
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.poll() }
        }
    }

    public func stop() {
        timer?.invalidate()
        timer = nil
    }

    public func suppress(_ bundleID: String) {
        suppressed.insert(bundleID)
    }

    /// Internal so tests can drive it without waiting on a timer.
    func poll() {
        let micInUse = environment.isMicrophoneInUse()
        let running = environment.runningBundleIDs()

        guard MeetingSignal.shouldOffer(
            microphoneInUse: micInUse,
            runningBundleIDs: running,
            ourOwnDictationActive: dictationIsActive,
            suppressed: suppressed
        ) else {
            // The call ended, or never qualified — including the case where the mic is still
            // held but the meeting app went away (Zoom quit mid-call while a browser tab kept
            // the input device). Reset unconditionally: keying this on `micInUse` alone leaves
            // `offering` stuck true and the next real meeting is never offered.
            offering = false
            return
        }

        guard !offering else { return }
        offering = true

        let trigger = running.intersection(MeetingSignal.knownMeetingApps)
            .subtracting(suppressed)
            .sorted()
            .first
        if let trigger { onOffer?(trigger) }
    }
}
