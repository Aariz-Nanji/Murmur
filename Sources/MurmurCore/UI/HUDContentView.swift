import MurmurKit
import SwiftUI

/// What the floating dictation indicator draws (FR-5), in Design D · Pastel Cards.
///
/// Kept deliberately small and quiet: this appears over whatever the user is working in, so it
/// reads as a status light, not a window. A charcoal panel at the popover's radius, white type,
/// and the one red in Murmur beside the word "Recording" while the microphone is open. Nothing
/// else is coloured: a problem is a white glyph and words, never amber.
///
/// No looping animation except the live level (DESIGN.md › Motion); under Reduce Motion the bars
/// hold still.
struct HUDContentView: View {
    @Bindable var model: HUDModel

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: PastelChrome.radiusPanel, style: .continuous)
                .fill(PastelCards.charcoal)
                .overlay(
                    RoundedRectangle(cornerRadius: PastelChrome.radiusPanel, style: .continuous)
                        .strokeBorder(PastelCards.control, lineWidth: 1)
                )
                // It floats over other apps, which is the one case D allows a shadow.
                .shadow(color: .black.opacity(0.35), radius: 14, y: 6)

            content
                .padding(.horizontal, 16)
        }
        .padding(8)
        .environment(\.colorScheme, .dark)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: model.presentation)
    }

    @ViewBuilder
    private var content: some View {
        switch model.presentation {
        case .recording(let isToggle):
            recording(isToggle: isToggle)
        case .transcribing:
            message(symbol: "waveform", label: "Transcribing…")
        case .inserting:
            message(symbol: "text.cursor", label: "Inserting…")
        case .empty:
            message(symbol: "ear", label: "Didn't catch that")
        case .error(let text):
            message(symbol: "exclamationmark.circle", label: text)
        }
    }

    // MARK: - States

    private func recording(isToggle: Bool) -> some View {
        HStack(spacing: 10) {
            HStack(spacing: 7) {
                RecordingDot()
                Text(verbatim: "Recording")
                    .font(PastelCards.label)
                    .foregroundStyle(PastelCards.textPrimary)
                    .fixedSize()
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Recording")

            LevelBars(levels: Array(model.levels.suffix(isToggle ? 8 : 16)), barWidth: 2.5, spacing: 2.5)
                .frame(height: 22)

            if isToggle {
                VStack(alignment: .trailing, spacing: 1) {
                    Text(verbatim: PopoverText.timer(model.elapsed))
                        .font(PastelCards.label.monospacedDigit())
                        .foregroundStyle(PastelCards.textPrimary)
                    Text(verbatim: "tap to stop")
                        .font(PastelType.stageLabel.font)
                        .foregroundStyle(PastelCards.textTertiary)
                }
                .fixedSize()
            }
        }
    }

    private func message(symbol: String, label: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .regular))
                .foregroundStyle(PastelCards.textPrimary)
                .accessibilityHidden(true)
            Text(verbatim: label)
                .font(PastelCards.label)
                .foregroundStyle(PastelCards.textPrimary)
                .lineLimit(2)
                .minimumScaleFactor(0.8)
            Spacer(minLength: 0)
        }
    }
}
