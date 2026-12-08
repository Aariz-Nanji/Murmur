import AppKit
import SwiftUI

/// Settings › Permissions: every macOS permission Murmur uses, where it stands, and the one button
/// that moves it on. Kept in its own file so the Settings window gains it with a single line.
///
/// Rows come from `PermissionRowModel`, so what each state shows is unit-tested; this view only
/// draws them. It rechecks on return from System Settings the same way onboarding does.
struct PermissionsSettingsTab: View {
    @Bindable var state: AppState

    var body: some View {
        PermissionsSettingsSection(state: state)
    }
}

struct PermissionsSettingsSection: View {
    @Bindable var state: AppState

    private var permissions: PermissionsManager { state.engine.permissions }

    var body: some View {
        SettingsGroup(
            "Permissions",
            footnote: "Microphone, Accessibility and Input Monitoring are what dictation needs. Screen Recording is only for recording classes. Murmur notices when you change one; Screen Recording takes effect after Murmur reopens."
        ) {
            ForEach(PermissionRowModel.all(from: permissions)) { row in
                PermissionSettingsRow(row: row) { action in
                    Task { await permissions.perform(action, for: row.pane) }
                }
            }
        }
        .rechecksPermissionsOnReturn(permissions, source: "settings")
        // Accessibility or Input Monitoring just turned on: rebuild the event tap in place.
        .onChange(of: permissions.accessibility) { _, now in
            if now.isGranted { Task { @MainActor in _ = state.engine.startHotkeys() } }
        }
        .onChange(of: permissions.inputMonitoring) { _, now in
            if now.isGranted { Task { @MainActor in _ = state.engine.startHotkeys() } }
        }
    }
}

private struct PermissionSettingsRow: View {
    let row: PermissionRowModel
    let perform: (PermissionAction) -> Void

    var body: some View {
        SettingsRow(row.title, detail: row.why) {
            HStack(spacing: 12) {
                // Words and a glyph, never a colour: D has no green or amber. A permission that
                // is in force reads in white; one that still needs something reads quieter and
                // has its button beside it.
                SettingsStatus(
                    text: row.statusText, systemImage: row.condition.statusSymbol,
                    isQuiet: !row.condition.isEffective
                )
                .accessibilityLabel("\(row.title): \(row.statusText)")
                ForEach(row.actions, id: \.title) { action in
                    PastelButton(action.title(for: row.pane)) { perform(action) }
                        .pastelButton(action == row.actions.first ? .primary : .secondary)
                        .fixedSize()
                        .help(help(for: action))
                }
            }
        }
    }

    private func help(for action: PermissionAction) -> String {
        switch action {
        case .takeMeThere:
            return "Opens Privacy & Security › \(row.pane.systemSettingsName()) in System Settings."
        case .askSystem:
            return "macOS asks whether Murmur may use \(row.title)."
        case .quitAndReopen:
            return "Quits Murmur and opens it again, so macOS applies \(row.title)."
        }
    }
}
