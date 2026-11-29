import AppKit
import MurmurKit
import SwiftUI

/// Keeps a permissions view current while someone goes to System Settings and back.
///
/// Three routes, because no one of them catches every return:
///
/// - **App active.** Coming back from System Settings by ⌘-Tab, the Dock or a click.
/// - **Window key.** Clicking back into the window, which for an accessory (menu bar) app is not
///   always an activation.
/// - **The 1 Hz poll.** Accessibility and Input Monitoring change the instant the switch flips,
///   with no notification, while Murmur is still behind System Settings. The poll is what lets
///   onboarding's Continue appear before the user has even come back.
///
/// Reading never prompts, so all three are safe to fire as often as they like.
struct RechecksPermissionsOnReturn: ViewModifier {
    let permissions: PermissionsManager
    /// For the log: which view noticed.
    let source: String
    var onRecheck: @MainActor () -> Void = {}

    func body(content: Content) -> some View {
        content
            .onAppear {
                permissions.startPolling()
                permissions.refresh()
            }
            .onDisappear { permissions.stopPolling() }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                recheck("app active")
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
                recheck("window key")
            }
    }

    @MainActor
    private func recheck(_ reason: String) {
        permissions.refresh()
        onRecheck()
        murmurLog(.debug, Log.permissions, source,
                  "recheck (\(reason)): " + PrivacyPane.allCases
                    .map { "\($0.rawValue) \(permissions.condition(of: $0).statusText)" }
                    .joined(separator: ", "))
    }
}

extension View {
    func rechecksPermissionsOnReturn(
        _ permissions: PermissionsManager,
        source: String,
        onRecheck: @escaping @MainActor () -> Void = {}
    ) -> some View {
        modifier(RechecksPermissionsOnReturn(permissions: permissions, source: source, onRecheck: onRecheck))
    }
}
