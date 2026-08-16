import AppKit
import SwiftUI

/// Opens Murmur's windows.
///
/// Murmur is an accessory app (`LSUIElement`), and accessory apps cannot reliably open SwiftUI
/// scenes: `SettingsLink` and `openWindow` both depend on the app being activatable in ways an
/// agent process isn't. The symptom is a menu item that appears to do nothing at all.
///
/// Owning the `NSWindow` directly sidesteps that entirely — one code path that works from a
/// menu item, from first launch, and from a Dock or Finder re-open.
@MainActor
public final class WindowPresenter {

    public static let onboarding = WindowPresenter(
        title: "Welcome to Murmur",
        size: CGSize(width: 620, height: 560)
    ) { OnboardingView(state: AppState.shared) }

    public static let settings = WindowPresenter(
        title: "Murmur Settings",
        size: CGSize(width: 560, height: 560)
    ) { SettingsView(state: AppState.shared) }

    private let title: String
    private let size: CGSize
    private let content: @MainActor () -> AnyView
    private var window: NSWindow?

    private init<Content: View>(
        title: String,
        size: CGSize,
        @ViewBuilder content: @escaping @MainActor () -> Content
    ) {
        self.title = title
        self.size = size
        self.content = { AnyView(content()) }
    }

    public func show() {
        if let window {
            activateAndShow(window)
            return
        }

        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = title
        window.isReleasedWhenClosed = false
        window.center()
        window.contentView = NSHostingView(
            rootView: content().frame(width: size.width, height: size.height)
        )
        self.window = window
        activateAndShow(window)
    }

    private func activateAndShow(_ window: NSWindow) {
        // An accessory app has to activate itself first, or its window opens behind whatever
        // the user was already looking at — which reads as "the menu item did nothing".
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
    }

    public func close() {
        window?.close()
    }

    public var isVisible: Bool {
        window?.isVisible ?? false
    }
}
