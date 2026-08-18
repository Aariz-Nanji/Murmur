import MurmurKit
import SwiftUI

/// What the floating HUD actually draws (FR-5).
///
/// Kept deliberately small and quiet: this appears over whatever the user is working in, so it
/// reads as a status light, not a window. Materials and shapes are system-standard so it looks
/// right in both appearances without shipping any assets.
struct HUDContentView: View {
    @Bindable var model: HUDModel

    var body: some View {
        ZStack {
            // A capsule rather than a rounded rectangle: it reads as a floating status pill
            // instead of a miniature window, which is the difference between "the OS is doing
            // something" and "an app has opened on top of my work".
            Capsule(style: .continuous)
                .fill(.thickMaterial)
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(.primary.opacity(0.10), lineWidth: 0.5)
                )
                .shadow(color: .black.opacity(0.28), radius: 16, y: 6)

            content
                .padding(.horizontal, 20)
        }
        .padding(8)
        .animation(.easeOut(duration: 0.15), value: model.presentation)
    }

    @ViewBuilder
    private var content: some View {
        switch model.presentation {
        case .recording(let isToggle):
            recording(isToggle: isToggle)
        case .transcribing:
            busy(symbol: "waveform.badge.magnifyingglass", label: "Transcribing…")
        case .inserting:
            busy(symbol: "text.cursor", label: "Inserting…")
        case .empty:
            message(symbol: "ear.trianglebadge.exclamationmark", label: "Didn't catch that", tint: .secondary)
        case .error(let text):
            message(symbol: "exclamationmark.triangle.fill", label: text, tint: .orange)
        }
    }

    // MARK: - States

    private func recording(isToggle: Bool) -> some View {
        HStack(spacing: 12) {
            // A steady red dot, the universal "recording" signal, rather than a mic glyph.
            Circle()
                .fill(.red)
                .frame(width: 9, height: 9)
                .shadow(color: .red.opacity(0.6), radius: 4)

            LevelMeter(levels: model.levels)
                .frame(height: 24)

            if isToggle {
                VStack(alignment: .trailing, spacing: 1) {
                    Text(timeString(model.elapsed))
                        .font(.system(size: 12, weight: .medium).monospacedDigit())
                    Text("tap to stop")
                        .font(.system(size: 9))
                        .foregroundStyle(.secondary)
                }
                .transition(.opacity)
            }
        }
    }

    private func busy(symbol: String, label: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.secondary)
                .symbolEffect(.variableColor, options: .repeating)
            Text(label)
                .font(.system(size: 13, weight: .medium))
            Spacer(minLength: 0)
        }
    }

    private func message(symbol: String, label: String, tint: Color) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(tint)
            Text(label)
                .font(.system(size: 12, weight: .medium))
                .lineLimit(2)
                .minimumScaleFactor(0.8)
            Spacer(minLength: 0)
        }
    }

    private func timeString(_ interval: TimeInterval) -> String {
        let total = Int(interval)
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

/// A row of bars showing recent audio levels.
///
/// Drawn from a rolling history rather than the instantaneous level so it looks like speech
/// moving through the window instead of a single twitching bar.
private struct LevelMeter: View {
    let levels: [Float]

    var body: some View {
        GeometryReader { geometry in
            let count = max(levels.count, 1)
            let spacing: CGFloat = 2
            let barWidth = max(1, (geometry.size.width - spacing * CGFloat(count - 1)) / CGFloat(count))

            HStack(alignment: .center, spacing: spacing) {
                ForEach(Array(levels.enumerated()), id: \.offset) { _, level in
                    Capsule(style: .continuous)
                        .fill(.primary.opacity(0.55))
                        .frame(
                            width: barWidth,
                            height: max(3, CGFloat(level) * geometry.size.height)
                        )
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            .animation(.linear(duration: 0.05), value: levels)
        }
    }
}
