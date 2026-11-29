import AppKit
import AVFoundation
import MurmurKit
import Observation
#if canImport(Sparkle)
import Sparkle
#endif

/// Automatic updates for the direct-download build, through Sparkle 2.
///
/// **What is checked, and against what.** The feed is `SUFeedURL` and the trust root is
/// `SUPublicEDKey`, both written into Info.plist by `Scripts/bundle.sh` at build time
/// (`MURMUR_APPCAST_URL`, `MURMUR_SPARKLE_PUBLIC_KEY`). Sparkle accepts an update when its EdDSA
/// signature verifies against that key *or* its Apple code signature satisfies this app's
/// designated requirement — so one key can be rotated at a time. A build with no key or no feed
/// (a plain `make run`) has no updater at all: the menu item is disabled and Settings says so,
/// rather than Sparkle raising a configuration alert on every launch.
///
/// **Why an update keeps the user's permissions.** macOS ties Microphone, Accessibility and Input
/// Monitoring to the bundle identifier plus the designated requirement. Sparkle replaces the
/// bundle in place, and a release build's requirement is `identifier "com.aariznanji.murmur" and
/// … certificate leaf[subject.OU] = "8G3H3PA9XJ"`, which every Developer ID build satisfies. The
/// UserDefaults domain and Application Support are keyed by the bundle identifier and the user,
/// and Sparkle touches neither.
///
/// **Not unit-tested.** There is no logic here worth isolating: it is a thin shell around
/// `SPUStandardUpdaterController`. The update path is verified end to end against a local appcast
/// (WORKLOG, 2026-11-28).
@MainActor
@Observable
public final class AppUpdater: NSObject {
    public static let shared = AppUpdater()

    /// Whether this build was given a feed and a public key. False for development builds.
    public let isConfigured: Bool

    /// Mirrors `SPUUpdater.canCheckForUpdates`, which is false while a check is already running.
    public private(set) var canCheckForUpdates = false

    /// Mirrored, because the updater keeps it in UserDefaults where Observation cannot see it.
    public private(set) var automaticallyChecksForUpdates = false

    #if canImport(Sparkle)
    @ObservationIgnored private var controller: SPUStandardUpdaterController?
    @ObservationIgnored private var canCheckObservation: NSKeyValueObservation?
    #endif

    /// `MURMUR_DEBUG_UPDATE`: `check` checks now and, if an update is found, downloads, verifies
    /// and installs it straight away and relaunches — the automated form of clicking "Install and
    /// Relaunch". `report` only logs. Either way the microphone status is logged at start, which
    /// is how an update test shows the permission survived. Never set by the app itself.
    @ObservationIgnored private let debugMode = ProcessInfo.processInfo.environment["MURMUR_DEBUG_UPDATE"]

    private override init() {
        let info = Bundle.main.infoDictionary ?? [:]
        let feed = (info["SUFeedURL"] as? String) ?? ""
        let key = (info["SUPublicEDKey"] as? String) ?? ""
        isConfigured = !feed.isEmpty && !key.isEmpty
        super.init()
        start(feed: feed)
    }

    private func start(feed: String) {
        guard isConfigured else {
            murmurLog(.info, Log.app, "update", "updater off: this build has no SUFeedURL or SUPublicEDKey")
            return
        }
        #if canImport(Sparkle)
        let controller = SPUStandardUpdaterController(
            startingUpdater: true, updaterDelegate: self, userDriverDelegate: nil
        )
        self.controller = controller
        let updater = controller.updater
        canCheckObservation = updater.observe(\.canCheckForUpdates, options: [.initial, .new]) { [weak self] _, change in
            let value = change.newValue ?? false
            Task { @MainActor in self?.canCheckForUpdates = value }
        }
        automaticallyChecksForUpdates = updater.automaticallyChecksForUpdates
        murmurLog(.info, Log.app, "update",
                  "updater started: \(Bundle.main.shortVersion) (\(Bundle.main.buildNumber)), feed \(feed), automatic checks \(updater.automaticallyChecksForUpdates)")

        if let debugMode {
            murmurLog(.info, Log.app, "update",
                      "debug \(debugMode): microphone \(MicrophoneAuthorization.current().rawValue), capture status \(AVCaptureDevice.authorizationStatus(for: .audio).rawValue)")
            if debugMode == "check" {
                updater.automaticallyDownloadsUpdates = true
                updater.checkForUpdatesInBackground()
            }
        }
        #else
        murmurLog(.info, Log.app, "update", "updater off: built without Sparkle")
        #endif
    }

    /// "Check for Updates…": Sparkle's own window, progress and release notes.
    public func checkForUpdates() {
        #if canImport(Sparkle)
        controller?.checkForUpdates(nil)
        #endif
    }

    public func setAutomaticallyChecksForUpdates(_ enabled: Bool) {
        #if canImport(Sparkle)
        guard let updater = controller?.updater else { return }
        updater.automaticallyChecksForUpdates = enabled
        automaticallyChecksForUpdates = updater.automaticallyChecksForUpdates
        #endif
    }
}

#if canImport(Sparkle)
extension AppUpdater: SPUUpdaterDelegate {
    // Sparkle calls these on the main thread.

    nonisolated public func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        let version = "\(item.displayVersionString) (\(item.versionString))"
        Task { @MainActor in murmurLog(.info, Log.app, "update", "found update \(version)") }
    }

    nonisolated public func updaterDidNotFindUpdate(_ updater: SPUUpdater, error: any Error) {
        let message = (error as NSError).localizedDescription
        Task { @MainActor in murmurLog(.info, Log.app, "update", "no update: \(message)") }
    }

    nonisolated public func updater(_ updater: SPUUpdater, didAbortWithError error: any Error) {
        let message = Self.describe(error)
        Task { @MainActor in murmurLog(.error, Log.app, "update", "update aborted: \(message)") }
    }

    nonisolated public func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: (any Error)?) {
        guard let error else { return }
        let message = Self.describe(error)
        Task { @MainActor in murmurLog(.info, Log.app, "update", "update cycle ended: \(message)") }
    }

    nonisolated public func updater(_ updater: SPUUpdater, willInstallUpdate item: SUAppcastItem) {
        let version = item.versionString
        Task { @MainActor in murmurLog(.info, Log.app, "update", "installing build \(version)") }
    }

    /// An automatic download finished and the update is waiting for the app to quit. Normally it
    /// is left there; the debug check installs it now so the test does not have to quit by hand.
    nonisolated public func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem,
                                    immediateInstallationBlock immediateInstallHandler: @escaping () -> Void) -> Bool {
        guard ProcessInfo.processInfo.environment["MURMUR_DEBUG_UPDATE"] == "check" else { return false }
        let version = item.versionString
        Task { @MainActor in murmurLog(.info, Log.app, "update", "debug check: installing build \(version) now") }
        immediateInstallHandler()
        return true
    }

    nonisolated private static func describe(_ error: any Error) -> String {
        let error = error as NSError
        var parts = ["\(error.domain) \(error.code): \(error.localizedDescription)"]
        if let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError {
            parts.append("underlying \(underlying.domain) \(underlying.code): \(underlying.localizedDescription)")
        }
        return parts.joined(separator: "; ")
    }
}
#endif

extension Bundle {
    var buildNumber: String {
        (object(forInfoDictionaryKey: "CFBundleVersion") as? String) ?? "0"
    }
}
