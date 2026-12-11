import AppKit
import MurmurKit
import Observation
import SwiftUI

/// The floating recording indicator (FR-5).
///
/// ### The one thing this must get right
/// Showing the HUD **must not steal focus**. If it does, the user's caret leaves their text
/// field, the synthetic ⌘V lands in Murmur's own window, and dictation appears to do nothing.
/// That is the classic failure of this kind of app (§7.4), and it is prevented by three
/// specific choices below: a `.nonactivatingPanel` style, `canBecomeKey` returning `false`,
/// and `orderFrontRegardless()` instead of `makeKeyAndOrderFront(_:)`.
@MainActor
public final class RecordingHUDController {

    private var panel: HUDPanel?
    private let model = HUDModel()
    private var isVisible = false

    /// Where to put the HUD, read fresh each time it appears so a Settings change applies
    /// without a relaunch.
    public var position: HUDPosition = .bottomCenter

    /// Pill proportions: wide enough for a waveform to read as motion, short enough to sit
    /// under whatever you're typing without covering it.
    /// The window, not the panel drawn in it: the panel is 56pt tall and as wide as its words,
    /// centred here with room for its shadow.
    static let windowWidth: CGFloat = 340
    private static let baseHeight = HUDContentView.panelHeight + 2 * HUDContentView.shadowMargin
    /// As tall as the panel needs: a long error wraps onto more lines and the window grows with it
    /// rather than cutting the words off.
    private var size: CGSize {
        // Recording is one fixed-height row, and it is redrawn with every level: no need to measure.
        if case .recording = model.presentation { return CGSize(width: Self.windowWidth, height: Self.baseHeight) }
        let fitting = hosting?.fittingSize.height ?? 0
        return CGSize(width: Self.windowWidth, height: max(Self.baseHeight, ceil(fitting)))
    }
    private var hosting: NSHostingView<HUDContentView>?

    /// The dictation key's name, read fresh each time hands-free starts, for "tap Right ⌥ to stop".
    public var hotkeyName: @MainActor () -> String = { AppSettings.shared.hotkey.displayName }
    /// Distance from the screen edge. Far enough above the Dock to clear it.
    private let edgeInset: CGFloat = 120
    private let fadeDuration: TimeInterval = 0.12

    public init() {}

    // MARK: - Public API

    public func update(for state: DictationEngine.State, level: Float, elapsed: TimeInterval) {
        switch state {
        case .idle:
            dismiss()
        case .recording(let isToggle):
            if isToggle { model.hotkeyName = hotkeyName() }
            model.apply(.recording(isToggle: isToggle), level: level, elapsed: elapsed)
            present()
        case .transcribing:
            model.apply(.transcribing, level: 0, elapsed: elapsed)
            present()
        case .inserting:
            model.apply(.inserting, level: 0, elapsed: elapsed)
            present()
        case .empty:
            model.apply(.empty, level: 0, elapsed: 0)
            present()
        case .error(let message):
            model.apply(.error(message), level: 0, elapsed: 0)
            present()
        }
    }

    public func dismiss() {
        guard isVisible, let panel else { return }
        isVisible = false
        NSAnimationContext.runAnimationGroup { context in
            context.duration = fadeDuration
            panel.animator().alphaValue = 0
        } completionHandler: {
            // The completion handler is typed as a plain `@Sendable` closure even though
            // AppKit always runs it on the main thread, so hop explicitly rather than
            // asserting isolation we can't prove.
            Task { @MainActor [weak self] in
                // Only actually hide if nothing asked us to come back during the fade.
                guard let self, !self.isVisible else { return }
                panel.orderOut(nil)
            }
        }
    }

    // MARK: - Panel

    private func present() {
        let panel = panel ?? makePanel()
        self.panel = panel

        reposition(panel)

        if !isVisible {
            panel.alphaValue = 0
            // `orderFrontRegardless` shows the window without activating Murmur — the whole
            // point. `makeKeyAndOrderFront` would move focus and break text insertion.
            panel.orderFrontRegardless()
        }
        isVisible = true

        NSAnimationContext.runAnimationGroup { context in
            context.duration = fadeDuration
            panel.animator().alphaValue = 1
        }
    }

    private func makePanel() -> HUDPanel {
        let panel = HUDPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        // The HUD is decoration: clicks must fall through to whatever is underneath.
        panel.ignoresMouseEvents = true
        // Show over full-screen apps and on every Space, and don't appear in Mission Control.
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.isMovable = false

        let hosting = NSHostingView(rootView: HUDContentView(model: model))
        self.hosting = hosting
        hosting.frame = NSRect(origin: .zero, size: size)
        panel.contentView = hosting
        return panel
    }

    private func reposition(_ panel: HUDPanel) {
        // Use the screen the mouse is on: on a multi-display setup that is where the user is
        // looking, which is not necessarily the main screen (FR-5).
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        guard let frame = screen?.visibleFrame else { return }
        let size = self.size

        let origin = Self.origin(for: position, in: frame, size: size, edgeInset: edgeInset)
        panel.setFrame(NSRect(origin: origin, size: size), display: false)
        hosting?.frame = NSRect(origin: .zero, size: size)
    }

    /// Corner inset for Top right, matching the floating meeting offer (`MeetingPromptPanelController`).
    static let topRightInset: CGFloat = 16

    static func origin(
        for position: HUDPosition, in frame: CGRect, size: CGSize, edgeInset: CGFloat = 120
    ) -> CGPoint {
        switch position {
        case .bottomCenter:
            return CGPoint(
                x: frame.midX - size.width / 2,
                y: frame.minY + edgeInset
            )
        case .topCenter:
            return CGPoint(
                x: frame.midX - size.width / 2,
                y: frame.maxY - edgeInset - size.height
            )
        case .topRight:
            return CGPoint(
                x: frame.maxX - size.width - topRightInset,
                y: frame.maxY - size.height - topRightInset
            )
        case .bottomRight:
            return CGPoint(
                x: frame.maxX - size.width - 32,
                y: frame.minY + edgeInset
            )
        }
    }
}

/// A panel that refuses to become key or main.
///
/// Borderless windows can still take focus in AppKit; overriding these two properties is what
/// actually guarantees the user's caret stays where it was.
final class HUDPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Drives the HUD's SwiftUI content.
@MainActor
@Observable
final class HUDModel {
    enum Presentation: Equatable {
        case recording(isToggle: Bool)
        case transcribing
        case inserting
        case empty
        case error(String)
    }

    var presentation: Presentation = .recording(isToggle: false)
    /// The dictation key, for hands-free mode's "tap Right ⌥ to stop".
    var hotkeyName = "the dictation key"
    var level: Float = 0
    var elapsed: TimeInterval = 0

    /// A short history of levels so the meter can draw a moving waveform rather than one bar.
    private(set) var levels: [Float] = Array(repeating: 0, count: 24)

    func apply(_ presentation: Presentation, level: Float, elapsed: TimeInterval) {
        self.presentation = presentation
        self.level = level
        self.elapsed = elapsed
        if case .recording = presentation {
            levels.removeFirst()
            levels.append(level)
        } else {
            levels = Array(repeating: 0, count: levels.count)
        }
    }
}
