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
        Form {
            PermissionsSettingsSection(state: state)
        }
        .formStyle(.grouped)
    }
}

struct PermissionsSettingsSection: View {
    @Bindable var state: AppState

    private var permissions: PermissionsManager { state.engine.permissions }

    var body: some View {
        Section {
            ForEach(PermissionRowModel.all(from: permissions)) { row in
                PermissionSettingsRow(row: row) { action in
                    Task { await permissions.perform(action, for: row.pane) }
                }
            }
        } header: {
            Text("Permissions")
        } footer: {
            Text("Microphone, Accessibility and Input Monitoring are what dictation needs. Screen Recording is only for recording classes. Murmur notices when you change one; Screen Recording takes effect after Murmur reopens.")
                .font(.caption)
                .foregroundStyle(.secondary)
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
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(row.title)
                Text(row.why)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Label(row.statusText, systemImage: row.condition.statusSymbol)
                .font(.caption)
                .foregroundStyle(statusColour)
                .labelStyle(.titleAndIcon)
                .fixedSize()
                .accessibilityLabel("\(row.title): \(row.statusText)")
            ForEach(row.actions, id: \.title) { action in
                Button(action.title(for: row.pane)) { perform(action) }
                    .fixedSize()
                    .help(help(for: action))
            }
        }
        .padding(.vertical, 2)
    }

    private var statusColour: Color {
        switch row.condition {
        case .allowed: return .green
        case .needsRestart: return .orange
        case .notAsked, .notAllowed, .restricted: return .secondary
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
