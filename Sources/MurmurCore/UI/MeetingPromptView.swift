import AppKit
import SwiftUI

/// The floating offer to record a meeting.
///
/// ### The one thing this must get right
/// **It must not take focus.** The user is in a class — typing notes, or muted with a hand on
/// the space bar. A panel that steals the keyboard is worse than no feature at all, so this is a
/// `.nonactivatingPanel` with `becomesKeyOnlyIfNeeded`, ordered in with `orderFrontRegardless()`
/// exactly as `RecordingHUDController` does.
///
/// It differs from the HUD in one way only: the HUD is decoration and lets clicks fall through,
/// while this panel exists to be clicked. `ignoresMouseEvents` stays false, and the hosting view
/// accepts the first click so the user does not have to click twice in a window that never
/// becomes key.
///
/// All of the *deciding* lives in `MeetingPromptController`. Nothing here starts a recording, and
/// nothing here writes any of the words on screen.
@MainActor
public final class MeetingPromptPanelController {

    private var panel: NSPanel?
    private let width: CGFloat = 320
    /// Clear of the menu bar, and on the side of the screen a video call is least likely to put
    /// anything the user needs to see.
    private let edgeInset: CGFloat = 16
    private let fadeDuration: TimeInterval = 0.12

    public init() {}

    /// Show `presentation`, or take the panel away when it is `nil`.
    public func show(
        _ presentation: MeetingPromptController.Presentation?,
        perform: @escaping @MainActor (MeetingPromptController.Action) -> Void
    ) {
        guard let presentation else { return hide() }

        let panel = self.panel ?? makePanel()
        self.panel = panel

        let hosting = ClickableHostingView(
            rootView: MeetingPromptView(presentation: presentation, perform: perform)
        )
        // Let SwiftUI decide the height: a three-button offer and a one-button warning are not
        // the same size, and a fixed height either clips the first or pads the second.
        let height = hosting.fittingSize.height
        hosting.frame = NSRect(x: 0, y: 0, width: width, height: height)
        panel.contentView = hosting
        panel.setFrame(frame(height: height), display: false)

        // Bumped on every show, so a fade-out completion from a moment ago can recognise that
        // what is on screen is no longer the thing it was fading. See `hide`.
        generation += 1
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = fadeDuration
            panel.animator().alphaValue = 1
        }
    }

    public func hide() {
        guard let panel, panel.isVisible else { return }
        let duration = fadeDuration
        let fading = generation
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            panel.animator().alphaValue = 0
        } completionHandler: { [weak self] in
            // AppKit runs this on the main thread but types it as a plain `@Sendable` closure,
            // so hop explicitly rather than asserting isolation we cannot prove.
            Task { @MainActor in
                // Only actually hide if nothing brought the panel back during the fade.
                //
                // Asking the *generation* rather than the alpha, because alpha cannot answer this
                // question: a `show` that started inside the 0.12 s fade is itself still near
                // zero, having just set `alphaValue = 0` before its own fade in. That read as
                // "nothing brought it back", and the panel was ordered out with a live message on
                // it — a write-failure warning, the one that says a lecture is not reaching the
                // disk — and nothing would bring it back.
                guard let self, self.generation == fading else { return }
                panel.orderOut(nil)
            }
        }
    }

    /// Incremented by every `show`. See `hide`.
    private var generation = 0

    public var isVisible: Bool { panel?.isVisible ?? false }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: width, height: 1),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        // Murmur is an accessory app that is never "active"; without this the offer would vanish
        // the moment the user clicked back into their class.
        panel.hidesOnDeactivate = false
        // Focus stays where the user put it. A panel only takes the keyboard if a control on it
        // genuinely needs one, which none of these buttons do.
        panel.becomesKeyOnlyIfNeeded = true
        panel.isMovable = false
        // A lecture is usually full screen, and an offer the user cannot see is an offer that
        // expires unanswered.
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        return panel
    }

    private func frame(height: CGFloat) -> NSRect {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        guard let visible = screen?.visibleFrame else {
            return NSRect(x: 0, y: 0, width: width, height: height)
        }
        return NSRect(
            x: visible.maxX - width - edgeInset,
            y: visible.maxY - height - edgeInset,
            width: width,
            height: height
        )
    }
}

/// A hosting view that answers the first click.
///
/// The panel never becomes key, and AppKit's default is to spend the first click in a non-key
/// window on focusing it. That would make every button need two clicks — and on an offer that
/// expires in 30 seconds, the first of those clicks looks like the feature is broken.
private final class ClickableHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// The card itself. Every string it draws comes from `MeetingPromptText` by way of the
/// controller — there is no wording in this file to get wrong.
struct MeetingPromptView: View {
    let presentation: MeetingPromptController.Presentation
    let perform: @MainActor (MeetingPromptController.Action) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(presentation.title)
                .font(.headline)
            Text(presentation.body)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                // `Action` is not `Hashable` — and should not be given an identity it does not
                // have — so the position in the row is the identity.
                ForEach(Array(presentation.actions.enumerated()), id: \.offset) { _, action in
                    Button(action.label) { perform(action) }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
            }
            .padding(.top, 2)
        }
        .padding(16)
        .frame(width: 320, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
    }
}
