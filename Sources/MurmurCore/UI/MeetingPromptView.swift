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

        // The panel never takes the keyboard (that is the point of it), so VoiceOver would not
        // otherwise hear that it is there, or where else it can be answered from.
        NSAccessibility.post(
            element: NSApp as Any,
            notification: .announcementRequested,
            userInfo: [
                .announcement: Self.announcement(for: presentation),
                .priority: NSAccessibilityPriorityLevel.high.rawValue,
            ]
        )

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

    /// What VoiceOver says when the panel appears. An offer also says where to answer it from the
    /// keyboard: the menu-bar popover carries the same offer and buttons.
    static func announcement(for presentation: MeetingPromptController.Presentation) -> String {
        let said = "\(presentation.title). \(presentation.body)"
        guard presentation.kind == .offer else { return said }
        return said + " To answer from the keyboard, open Murmur in the menu bar."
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

/// The card itself, in Design D · Pastel Cards: charcoal, radius 16, 320pt. Every string it draws
/// comes from `MeetingPromptText` by way of the controller — there is no wording in this file to
/// get wrong.
///
/// An offer (Record, Not now, Never for …) carries a 3pt rule that shrinks over its 30 seconds;
/// under Reduce Motion it says "Closes in 30 s" instead, counting down once a second. A message that has to be read (no
/// permission, no room, a failing recording) has a 2pt neutral rim and no rule: it does not
/// expire. Nothing on the card is red: red means something is recording, and an offer is read
/// before anything is.
struct MeetingPromptView: View {
    let presentation: MeetingPromptController.Presentation
    let perform: @MainActor (MeetingPromptController.Action) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var remaining: CGFloat = 1
    /// When this card went on screen. The hosting view is rebuilt for every presentation, so this
    /// is the moment its countdown started.
    @State private var shownAt = Date()

    private var isProblem: Bool { presentation.kind == .problem }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: isProblem ? 6 : 4) {
                Text(verbatim: presentation.title)
                    .font(PastelType.offerTitle.font)
                    .foregroundStyle(PastelCards.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(verbatim: presentation.body)
                    .font(PastelType.offerBody.font)
                    .foregroundStyle(PastelCards.textSecondary)
                    .lineSpacing(PastelType.offerBody.lineSpacing)
                    .fixedSize(horizontal: false, vertical: true)
            }

            buttons

            if let seconds = presentation.expiresAfter {
                timeout(seconds)
            }
        }
        .padding(16)
        .frame(width: PastelChrome.offerWidth, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: PastelChrome.radiusPanel, style: .continuous)
                .fill(PastelCards.charcoal)
        )
        .overlay(
            RoundedRectangle(cornerRadius: PastelChrome.radiusPanel, style: .continuous)
                .strokeBorder(PastelCards.neutralRim, lineWidth: isProblem ? 2 : 0)
        )
        .environment(\.colorScheme, .dark)
    }

    /// The first action is the primary one, "Never for …" is tertiary, and everything else is
    /// secondary. One row when it fits, as the board draws it; otherwise "Never for …" drops to
    /// its own line (its label is as long as the app's name).
    @ViewBuilder
    private var buttons: some View {
        // `Action` is not `Hashable` — and should not be given an identity it does not have — so
        // the position in the row is the identity.
        let indexed = Array(presentation.actions.enumerated())
        let row = indexed.filter { !isNever($0.element) }
        let never = indexed.filter { isNever($0.element) }
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                rowButtons(row)
                neverButtons(never, inset: -10)
            }
            VStack(alignment: .leading, spacing: 6) {
                // Side by side when the labels fit on one line each; stacked when one is as long
                // as "Stop and keep what was saved", which otherwise wraps inside its own button.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { rowButtons(row) }
                    VStack(alignment: .leading, spacing: 8) { rowButtons(row) }
                }
                neverButtons(never, inset: -14)
            }
        }
    }

    /// Tertiary has no fill, so its 14pt side padding is pulled in: to 4pt in the row, as the
    /// board has it, and to the card's edge on its own line.
    private func neverButtons(
        _ never: [(offset: Int, element: MeetingPromptController.Action)], inset: CGFloat
    ) -> some View {
        ForEach(never, id: \.offset) { _, action in
            PastelButton(action.label) { perform(action) }
                .pastelButton(.tertiary)
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, inset)
        }
    }

    private func rowButtons(_ row: [(offset: Int, element: MeetingPromptController.Action)]) -> some View {
        ForEach(row, id: \.offset) { index, action in
            PastelButton(action.label) { perform(action) }
                .pastelButton(index == 0 && action != .dismiss && action != .notNow ? .primary : .secondary)
                .fixedSize(horizontal: true, vertical: false)
        }
    }

    private func isNever(_ action: MeetingPromptController.Action) -> Bool {
        if case .never = action { return true }
        return false
    }

    /// The offer's time running out. A rule that shrinks, or the same thing in words; both tell
    /// VoiceOver the seconds actually left, once a second.
    @ViewBuilder
    private func timeout(_ seconds: TimeInterval) -> some View {
        TimelineView(.periodic(from: shownAt, by: 1)) { context in
            let left = Self.secondsLeft(of: seconds, shownAt: shownAt, now: context.date)
            Group {
                if reduceMotion {
                    Text(verbatim: Self.countdownText(left))
                        .font(PastelType.cardMetaNarrow.font.monospacedDigit())
                        .foregroundStyle(PastelCards.textTertiary)
                } else {
                    GeometryReader { geometry in
                        ZStack(alignment: .leading) {
                            Capsule().fill(PastelCards.control)
                            Capsule().fill(PastelChrome.timeoutRule)
                                .frame(width: geometry.size.width * remaining)
                        }
                    }
                    .frame(height: 3)
                    .onAppear {
                        withAnimation(.linear(duration: seconds)) { remaining = 0 }
                    }
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Self.countdownLabel(left))
        }
    }

    /// Whole seconds left, rounded up, so it reads 30 on appearing and 1 in its last second.
    static func secondsLeft(of seconds: TimeInterval, shownAt: Date, now: Date) -> Int {
        max(0, Int((seconds - now.timeIntervalSince(shownAt)).rounded(.up)))
    }

    static func countdownText(_ seconds: Int) -> String { "Closes in \(seconds) s" }
    static func countdownLabel(_ seconds: Int) -> String { "Closes in \(seconds) seconds if you do nothing" }
}
