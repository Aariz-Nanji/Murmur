import MurmurKit
import SwiftUI

/// What the floating dictation indicator draws (FR-5), in Design D · Pastel Cards.
///
/// The board's recording indicator: a charcoal panel, radius 16, 56pt tall, as wide as what it
/// says. While the microphone is open it shows the red dot, the live level and the elapsed time;
/// VoiceOver reads "Recording". Nothing else is coloured: a problem is a white glyph, words and
/// a neutral rim, never amber. It takes no clicks, so the board's 40pt Stop is not drawn, and
/// hands-free mode names the key that stops it rather than inviting a click.
///
/// No looping animation except the live level (DESIGN.md › Motion); under Reduce Motion the bars
/// hold still.
struct HUDContentView: View {
    @Bindable var model: HUDModel

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Room around the panel for its shadow, inside the floating window.
    static let shadowMargin: CGFloat = 14
    static let panelHeight: CGFloat = 56

    /// The words a message may take, so the window can be sized to fit them.
    static let messageWidth: CGFloat = 240

    /// Hands-free mode's hint. It names the key, because the pill lets clicks fall through: a bare
    /// "tap to stop" reads as "click here", and the click lands in the app behind.
    static func toggleHint(hotkey: String) -> String { "tap \(hotkey) to stop" }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: PastelChrome.radiusPanel, style: .continuous)
        content
            .padding(.horizontal, 18)
            .frame(minHeight: Self.panelHeight)
            .background(
                // It floats over other apps, which is the one case D allows a shadow.
                shape.fill(PastelCards.charcoal).shadow(color: .black.opacity(0.35), radius: 12, y: 6)
            )
            .overlay(shape.strokeBorder(PastelCards.neutralRim, lineWidth: isProblem ? 2 : 0))
            .fixedSize()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(Self.shadowMargin)
            .environment(\.colorScheme, .dark)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: model.presentation)
    }

    private var isProblem: Bool {
        if case .error = model.presentation { return true }
        return false
    }

    @ViewBuilder
    private var content: some View {
        switch model.presentation {
        case .recording(let isToggle):
            recording(isToggle: isToggle)
        case .transcribing:
            message(label: "Transcribing…") { ProgressArc() }
        case .inserting:
            message(label: "Inserting…") { glyph("text.cursor") }
        case .empty:
            message(label: "Didn't catch that", colour: PastelCards.textSecondary) {
                glyph("questionmark", colour: PastelCards.textSecondary)
            }
        case .error(let text):
            message(label: text) { glyph("exclamationmark.circle") }
        }
    }

    // MARK: - States

    private func recording(isToggle: Bool) -> some View {
        HStack(spacing: 12) {
            RecordingDot(size: 10)
            LevelBars(levels: Array(model.levels.suffix(isToggle ? 5 : 8)), barWidth: 3, spacing: 3)
                .frame(width: isToggle ? 27 : 45, height: 22)
            Text(verbatim: PopoverText.timer(model.elapsed))
                .font(PastelType.indicator.font)
                .foregroundStyle(PastelCards.textPrimary)
                .fixedSize()
            if isToggle {
                Text(verbatim: Self.toggleHint(hotkey: model.hotkeyName))
                    .font(PastelType.statusLine.font)
                    .foregroundStyle(PastelCards.textTertiary)
                    .fixedSize()
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            "Recording, \(PopoverText.timer(model.elapsed))"
                + (isToggle ? ", \(Self.toggleHint(hotkey: model.hotkeyName))" : "")
        )
    }

    private func message<Glyph: View>(
        label: String, colour: Color = PastelCards.textPrimary, @ViewBuilder glyph: () -> Glyph
    ) -> some View {
        // Wraps at 240pt and grows down. This used to be `.frame(maxWidth: 240).fixedSize()`, and
        // under the panel's own `.fixedSize()` the text was only ever asked for its one-line ideal:
        // a long error stayed on one line and ran off the edge of the window.
        HStack(spacing: 10) {
            glyph().accessibilityHidden(true)
            WrapAt(width: Self.messageWidth) {
                Text(verbatim: label)
                    .font(PastelType.indicator.font)
                    .foregroundStyle(colour)
                    .lineLimit(4)
                    .multilineTextAlignment(.leading)
            }
        }
        .padding(.vertical, 8)
    }

    private func glyph(_ symbol: String, colour: Color = PastelCards.textPrimary) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 15, weight: .medium))
            .foregroundStyle(colour)
            .frame(width: 18, height: 18)
    }
}

/// Lays its one subview out at its natural width, or at `width` if that is narrower, wrapping it
/// there. A `.frame(maxWidth:)` cannot do both: under an unspecified proposal (the panel is
/// `.fixedSize()`, as wide as what it says) it passes the text no width to wrap in, and under a
/// real one it fills to the maximum even for "Mic unavailable".
private struct WrapAt: Layout {
    let width: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let subview = subviews.first else { return .zero }
        let natural = subview.sizeThatFits(.unspecified).width
        return subview.sizeThatFits(ProposedViewSize(width: min(natural, width), height: nil))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(
            at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: bounds.height)
        )
    }
}

/// The board's "working" mark: a grey ring with a white quarter. It holds still: the only motion
/// D allows here is the live level.
private struct ProgressArc: View {
    var body: some View {
        ZStack {
            Circle().stroke(PastelChrome.stagePending, lineWidth: 2)
            Circle().trim(from: 0, to: 0.25)
                .stroke(PastelCards.textPrimary, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .frame(width: 14, height: 14)
        .padding(2)
    }
}

