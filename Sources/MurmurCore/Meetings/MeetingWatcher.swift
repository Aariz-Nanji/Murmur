import AppKit
import CoreAudio
import Foundation

/// The facts `MeetingWatcher` needs from the system, behind a protocol so the decision can be
/// tested without joining a call.
public protocol MeetingEnvironment: Sendable {
    func isMicrophoneInUse() -> Bool
    func runningBundleIDs() -> Set<String>

    /// Which apps are actually holding the input device right now.
    ///
    /// Only used to decide *which* app the offer names. The decision to offer at all still rests
    /// on `isMicrophoneInUse`, which is app-agnostic and catches the cases this cannot — a class
    /// in a browser tab whose audio process is not the browser, a helper process with no bundle
    /// identifier of its own.
    func bundleIDsUsingMicrophone() -> Set<String>
}

extension MeetingEnvironment {
    /// Defaulted, so an environment that cannot answer — or a test that does not care — falls
    /// back to ranking the running apps instead.
    public func bundleIDsUsingMicrophone() -> Set<String> { [] }
}

/// Where "Never for Zoom" is remembered.
///
/// Behind a protocol because the alternative — reading `UserDefaults.standard` directly — makes
/// every test that suppresses an app leave a mark that the next run of the suite reads back.
public protocol MeetingSuppressionStore: Sendable {
    func load() -> Set<String>
    func save(_ bundleIDs: Set<String>)
}

/// The real one.
///
/// **"Never" has to outlive the process.** Browsers are in `MeetingSignal.knownMeetingApps`, so
/// any website that takes the microphone raises an offer; an in-memory set meant the user turned
/// that off and had it come back at the next launch, every launch, forever. A button that says
/// "never" and means "until you quit" is how a feature becomes an irritation.
///
/// `@unchecked Sendable` because `UserDefaults` is not annotated `Sendable` even though it is
/// documented as thread-safe; both calls below are a single read or write on one key.
public struct UserDefaultsSuppressionStore: MeetingSuppressionStore, @unchecked Sendable {
    private let defaults: UserDefaults
    private let key: String

    public init(defaults: UserDefaults = .standard, key: String = "meeting.suppressedApps") {
        self.defaults = defaults
        self.key = key
    }

    public func load() -> Set<String> { Set(defaults.stringArray(forKey: key) ?? []) }

    public func save(_ bundleIDs: Set<String>) {
        defaults.set(bundleIDs.sorted(), forKey: key)
    }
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

    /// Asks CoreAudio which *processes* have the input running, and maps them back to apps.
    ///
    /// `kAudioHardwarePropertyProcessObjectList` (macOS 14) is the only way to answer "who is
    /// holding the microphone" without a capture session of our own. Every step is allowed to
    /// fail into an empty set: this only improves which app the offer names, and a wrong name is
    /// better than a crash in a polling loop.
    public func bundleIDsUsingMicrophone() -> Set<String> {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size
        ) == noErr, size > 0 else { return [] }

        var processes = [AudioObjectID](
            repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size
        )
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &processes
        ) == noErr else { return [] }

        var holders: Set<String> = []
        for process in processes {
            var isRunningInput: UInt32 = 0
            var flagSize = UInt32(MemoryLayout<UInt32>.size)
            var flagAddress = AudioObjectPropertyAddress(
                mSelector: kAudioProcessPropertyIsRunningInput,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            guard AudioObjectGetPropertyData(
                process, &flagAddress, 0, nil, &flagSize, &isRunningInput
            ) == noErr, isRunningInput != 0 else { continue }

            var pid: pid_t = 0
            var pidSize = UInt32(MemoryLayout<pid_t>.size)
            var pidAddress = AudioObjectPropertyAddress(
                mSelector: kAudioProcessPropertyPID,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            guard AudioObjectGetPropertyData(
                process, &pidAddress, 0, nil, &pidSize, &pid
            ) == noErr else { continue }

            if let bundleID = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier {
                holders.insert(bundleID)
            }
        }
        return holders
    }
}

/// Polls for a call starting and offers once per call.
///
/// `@Observable` because Settings draws `suppressedAppNames` and offers an undo for it. Without
/// it the store is written correctly but the row never redraws, so clearing a "Never" looks like
/// it did nothing — the worst possible outcome for an undo.
@Observable
@MainActor
public final class MeetingWatcher {

    private let environment: MeetingEnvironment
    private let suppressionStore: MeetingSuppressionStore
    private var timer: Timer?
    private var suppressed: Set<String>

    /// True while a call is in progress, so the offer is made on the *edge* rather than every
    /// tick. Without it a 90-minute class prompts every few seconds.
    private var offering = false

    /// Set by the dictation path while it holds the microphone.
    public var dictationIsActive = false

    /// Carries the bundle ID that triggered the offer, so "Never for this app" has something to
    /// name.
    ///
    /// **Returns whether the offer actually went on screen.** A handler that refuses — because
    /// something the user has not read yet is in the way — leaves this call un-offered, so the
    /// next poll tries again rather than spending the one offer a call gets on a panel nobody
    /// ever saw. See `poll`.
    public var onOffer: ((String) -> Bool)?

    public init(
        environment: MeetingEnvironment = SystemMeetingEnvironment(),
        suppressionStore: MeetingSuppressionStore = UserDefaultsSuppressionStore()
    ) {
        self.environment = environment
        self.suppressionStore = suppressionStore
        self.suppressed = suppressionStore.load()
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
        suppressionStore.save(suppressed)
    }

    /// The apps the user has clicked "Never" for, named for a screen that lists them.
    ///
    /// Sorted, because it is drawn.
    public var suppressedAppNames: [String] {
        suppressed
            .map { MeetingPromptText.knownNames[$0] ?? $0 }
            .sorted()
    }

    /// Forget every suppression — the undo for a "Never" clicked by mistake.
    ///
    /// This was documented for "a Settings switch" that did not exist, which made it dead code;
    /// the switch exists now, in Settings → General. Building it rather than deleting this was the
    /// choice, because "Never for Zoom" is one click, is easy to hit by accident on a panel that
    /// appears mid-sentence, and without an undo it silently turns meeting capture off for that
    /// app for the life of the install — the user's next Zoom lecture simply is never offered, and
    /// nothing anywhere tells them why.
    public func clearSuppressions() {
        suppressed = []
        suppressionStore.save(suppressed)
    }

    /// Allow the current call to be offered again.
    ///
    /// The offer is made on the edge of a call starting, so a start that *failed* — no screen
    /// recording permission, a device that would not open — would otherwise be unrepeatable for
    /// the rest of the class: the latch says an offer was already made, and the user's only
    /// remaining option is to leave and rejoin.
    public func allowAnotherOffer() {
        offering = false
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

        guard let trigger = Self.trigger(
            running: running,
            usingMicrophone: environment.bundleIDsUsingMicrophone(),
            suppressed: suppressed
        ) else {
            // Nothing worth naming — a qualifying call whose app cannot be identified. Latch
            // anyway, so this does not re-derive the same answer every five seconds.
            offering = true
            return
        }

        // **Latched only when the offer actually reached the screen.**
        //
        // This used to be set before the call, so an offer the handler *refused* still consumed
        // the one offer a call gets. The handler does refuse: the prompt will not paint over an
        // unread message, such as the explanation of why the last attempt did not start. Together
        // those two produced the worst combination — the user reads why it failed, fixes it, and
        // is then never offered again for the rest of the lecture, with no manual Start anywhere
        // in the app by design.
        //
        // `?? true` for an unset handler: with nobody listening there is nothing to wait for, and
        // re-deriving this every tick would be pointless work.
        offering = onOffer?(trigger) ?? true
    }

    /// Which app the offer should name.
    ///
    /// This used to be `.sorted().first` over the running meeting apps, which is alphabetical:
    /// `com.apple.Safari` sorts before everything else, and Safari is always running. A Zoom
    /// class was therefore offered as "Safari meeting started", and "Never for Safari" suppressed
    /// an app that was not in the call while Zoom went on prompting.
    ///
    /// So: the app actually holding the microphone wins, and a dedicated meeting app is preferred
    /// to a browser. A browser only gets named when it is the one holding the input device or
    /// when nothing better is running — which is exactly the Google Meet case it is in the list
    /// for. Alphabetical order survives as the last tie-break, so the result stays deterministic.
    ///
    /// Internal rather than private so it can be tested without a microphone or a running Zoom.
    static func trigger(
        running: Set<String>,
        usingMicrophone: Set<String>,
        suppressed: Set<String>
    ) -> String? {
        let candidates = running
            .intersection(MeetingSignal.knownMeetingApps)
            .subtracting(suppressed)
        guard !candidates.isEmpty else { return nil }
        return best(of: candidates.intersection(usingMicrophone)) ?? best(of: candidates)
    }

    private static func best(of bundleIDs: Set<String>) -> String? {
        let dedicated = bundleIDs.subtracting(MeetingSignal.browserApps)
        return dedicated.sorted().first ?? bundleIDs.sorted().first
    }
}
