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

    private static let intro = "Microphone, Accessibility and Input Monitoring are what dictation needs. Screen Recording is only for recording classes. Murmur notices when you change one; Screen Recording takes effect after Murmur reopens."

    var body: some View {
        // The board opens with the sentence and has no group title: the tab already says it.
        Text(verbatim: Self.intro)
            .font(PastelType.popoverBody.font)
            .foregroundStyle(PastelCards.textSecondary)
            .lineSpacing(3)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 4)
        SettingsGroup {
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
            HStack(spacing: 14) {
                // Words and a glyph, never a colour: D has no green or amber. A permission that
                // is in force reads in white; one that still needs something reads quieter and
                // has its button beside it.
                SettingsStatus(
                    text: row.statusText, systemImage: row.condition.statusSymbol,
                    isQuiet: !row.condition.isEffective
                )
                .accessibilityLabel("\(row.title): \(row.statusText)")
                .frame(width: 130, alignment: .leading)
                HStack(spacing: 8) {
                    ForEach(row.actions, id: \.title) { action in
                        PastelButton(action.title(for: row.pane)) { perform(action) }
                            .pastelButton(action == row.actions.first ? .primary : .secondary)
                            .fixedSize()
                            .help(help(for: action))
                    }
                    if row.actions.isEmpty {
                        // In force already: the pane is still one click away, quietly.
                        PastelButton(PermissionAction.takeMeThere.title) { perform(.takeMeThere) }
                            .pastelButton(.tertiary)
                            .fixedSize()
                            .help(help(for: .takeMeThere))
                    }
                }
                .frame(minWidth: 176, alignment: .trailing)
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
