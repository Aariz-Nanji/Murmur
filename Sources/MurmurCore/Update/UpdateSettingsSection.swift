import SwiftUI

/// The words the updater shows, in one place.
enum UpdateText {
    static let checkForUpdates = "Check for Updates…"
    static let sectionTitle = "Updates"
    static let automaticToggle = "Automatically check for updates"
    static let notConfigured = "This build does not update itself. Release builds check for new versions once a day."

    static func version(_ bundle: Bundle = .main) -> String {
        "Murmur \(bundle.shortVersion) (\(bundle.buildNumber))"
    }
}

/// "Check for Updates…", for the app menu and the menu-bar menu. Disabled while a check is
/// already running, and in a build with no updater.
struct CheckForUpdatesButton: View {
    var updater: AppUpdater = .shared

    var body: some View {
        Button(UpdateText.checkForUpdates) { updater.checkForUpdates() }
            .disabled(!updater.canCheckForUpdates)
    }
}

/// Settings › General › Updates. Self-contained so SettingsView carries one line for it.
struct UpdateSettingsSection: View {
    var updater: AppUpdater = .shared

    var body: some View {
        if updater.isConfigured {
            SettingsGroup(UpdateText.sectionTitle) {
                SettingsToggleRow(UpdateText.automaticToggle, isOn: Binding(
                    get: { updater.automaticallyChecksForUpdates },
                    set: { updater.setAutomaticallyChecksForUpdates($0) }
                ))
                SettingsRow(UpdateText.version()) {
                    PastelButton(UpdateText.checkForUpdates) { updater.checkForUpdates() }
                        .pastelButton(.secondary)
                        .disabled(!updater.canCheckForUpdates)
                }
            }
        } else {
            SettingsGroup(UpdateText.sectionTitle) {
                SettingsRow("Version", detail: UpdateText.notConfigured) {
                    Text(verbatim: UpdateText.version())
                        .font(PastelType.settingsValue.font.monospacedDigit())
                        .foregroundStyle(PastelCards.textTertiary)
                }
            }
        }
    }
}
