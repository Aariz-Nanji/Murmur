import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

/// The recording Live Activity, D · Pastel Cards (board U1, Private): charcoal, the dark ink chip
/// with the red dot and "Recording", the timer, and Mark. Nothing about the lecture — no name, no
/// folder — because the Lock Screen is Private (Design D).
///
/// - Compact: red dot + timer. Minimal: red dot.
/// - Expanded (long-press the island): the chip ("Recording"), the timer, and Mark.
/// - Lock Screen: chip and timer, then the mark count and Mark.
///
/// Mark runs `MarkRecordingIntent`, a `LiveActivityIntent`, which performs in the app's process
/// (where the recorder is) even with the phone locked. There is deliberately no Stop button: the
/// app stops and saves (decision logged 2026-11-14). The Action Button's next press marks too.
///
/// The extension does not compile the app's design files, so the few D tokens it needs are
/// restated in `LiveActivityTokens` below, by value, from `design-tokens.json`.
struct RecordingLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: RecordingActivityAttributes.self) { context in
            Group {
                if context.state.status == .afterStop {
                    LockScreenAfterStopView(state: context.state)
                } else {
                    LockScreenRecordingView(state: context.state)
                }
            }
            .activityBackgroundTint(LiveActivityTokens.charcoal)
            .activitySystemActionForegroundColor(LiveActivityTokens.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    StatusChip(status: context.state.status)
                        .padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    if context.state.status != .afterStop {
                        RecordingTimer(state: context.state)
                            .font(.title2.monospacedDigit().weight(.medium))
                            .foregroundStyle(LiveActivityTokens.white)
                            .padding(.trailing, 4)
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    if context.state.status == .afterStop {
                        AfterStopWords(state: context.state)
                            .padding(.horizontal, 4)
                    } else {
                        HStack {
                            MarksCount(state: context.state)
                            Spacer()
                            MarkButton(state: context.state)
                        }
                        .padding(.horizontal, 4)
                    }
                }
            } compactLeading: {
                RecordingDot(status: context.state.status)
            } compactTrailing: {
                if context.state.status == .afterStop {
                    Image(systemName: "checkmark")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(LiveActivityTokens.white)
                        .accessibilityLabel("Saved")
                } else {
                    // No fixed width: a 52pt cap clipped "1:05:12", and lectures run 50-90
                    // minutes. The system sizes the compact region; the scale factor keeps an
                    // hour-plus time on one line.
                    RecordingTimer(state: context.state)
                        .font(.caption.monospacedDigit().weight(.medium))
                        .foregroundStyle(LiveActivityTokens.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }
            } minimal: {
                RecordingDot(status: context.state.status)
            }
        }
    }
}

/// The D values this extension draws with (design-tokens.json): the charcoal ground, the dark
/// chip, white, and the one red, which means "recording now" and nothing else.
private enum LiveActivityTokens {
    static let charcoal = Color(.sRGB, red: 0x25 / 255, green: 0x25 / 255, blue: 0x25 / 255, opacity: 1)
    static let chip = Color(.sRGB, red: 0x1C / 255, green: 0x1C / 255, blue: 0x1C / 255, opacity: 1)
    static let white = Color(.sRGB, red: 1, green: 1, blue: 1, opacity: 1)
    static let red = Color(.sRGB, red: 0xFF / 255, green: 0x6B / 255, blue: 0x5E / 255, opacity: 1)
    /// Ink on a white control, as the app's own white Mark button draws it.
    static let ink = Color(.sRGB, red: 0x1A / 255, green: 0x1A / 255, blue: 0x1A / 255, opacity: 1)
    /// The disabled control fill and the quietest grey allowed on charcoal.
    static let control = Color(.sRGB, red: 0x3B / 255, green: 0x3B / 255, blue: 0x3B / 255, opacity: 1)
    static let quiet = Color(.sRGB, red: 0x8F / 255, green: 0x8F / 255, blue: 0x8F / 255, opacity: 1)
}

private struct LockScreenRecordingView: View {
    let state: RecordingActivityAttributes.ContentState

    var body: some View {
        VStack(spacing: 12) {
            HStack(alignment: .center, spacing: 12) {
                StatusChip(status: state.status)
                Spacer(minLength: 8)
                RecordingTimer(state: state)
                    .font(.system(size: 34, weight: .medium).monospacedDigit())
                    .foregroundStyle(LiveActivityTokens.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .accessibilityElement(children: .combine)
            HStack {
                MarksCount(state: state)
                Spacer(minLength: 8)
                MarkButton(state: state)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 18)
    }
}

/// After Stop (Design D, "After Stop"): "Your recording", then the state words —
/// "Saved · Transcribing on this iPhone" → "Writing notes" → "Notes ready". State words only: no
/// timer, no Mark, **no progress bar** (the system's own continued-processing UI carries progress
/// on iOS 26; this card says what stage the lecture is at).
private struct LockScreenAfterStopView: View {
    let state: RecordingActivityAttributes.ContentState

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            StatusChip(status: state.status)
            AfterStopWords(state: state)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 20)
        .padding(.vertical, 18)
        .accessibilityElement(children: .combine)
    }
}

private struct AfterStopWords: View {
    let state: RecordingActivityAttributes.ContentState

    var body: some View {
        Text(state.detail ?? "Saved")
            .font(.headline.weight(.semibold))
            .foregroundStyle(LiveActivityTokens.white)
            .lineLimit(2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.updatesFrequently)
    }
}

/// "Mark" — a white rounded control with an ink glyph, as the app's own Mark is drawn. Adds a
/// mark at this moment, via the app. Disabled unless capturing, so a paused recording's Lock
/// Screen does not offer something that would not land.
///
/// At least 44 by 44pt (`size.minTargetIOS`), drawn at that size as on Paper U1: a miss on a
/// smaller button lands on the card, which opens the app instead of marking.
private struct MarkButton: View {
    let state: RecordingActivityAttributes.ContentState

    private var isEnabled: Bool { state.status == .recording }

    var body: some View {
        Button(intent: MarkRecordingIntent()) {
            HStack(spacing: 6) {
                Image(systemName: "bookmark.fill")
                Text("Mark")
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(isEnabled ? LiveActivityTokens.ink : LiveActivityTokens.quiet)
            .padding(.horizontal, 14)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .background(
                isEnabled ? LiveActivityTokens.white : LiveActivityTokens.control,
                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
            )
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
    }
}

/// "2 marks", or nothing at none. A count only — never a mark's label.
private struct MarksCount: View {
    let state: RecordingActivityAttributes.ContentState

    var body: some View {
        if let marks = state.marks, marks > 0 {
            Text(marks == 1 ? "1 mark" : "\(marks) marks")
                .font(.footnote.weight(.medium))
                .foregroundStyle(LiveActivityTokens.quiet)
        }
    }
}

/// "● Recording" in the dark chip (radius 8). Paused or interrupted: a hollow white ring, because
/// it is not recording, so it is not red. After Stop: the hollow ring and "Your recording".
private struct StatusChip: View {
    let status: RecordingActivityAttributes.ContentState.Status

    var body: some View {
        HStack(spacing: 8) {
            RecordingDot(status: status)
            Text(status.label)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(LiveActivityTokens.white)
                .lineLimit(1)
        }
        .padding(.leading, 10)
        .padding(.trailing, 12)
        .padding(.vertical, 7)
        .background(LiveActivityTokens.chip, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

/// `#FF6B5E` while capturing; a hollow white ring while paused or interrupted, so the dot never
/// claims to be recording when it is not.
private struct RecordingDot: View {
    let status: RecordingActivityAttributes.ContentState.Status

    var body: some View {
        Group {
            if status == .recording {
                Circle().fill(LiveActivityTokens.red)
            } else {
                Circle().strokeBorder(LiveActivityTokens.white, lineWidth: 1.5)
            }
        }
        .frame(width: 10, height: 10)
        .accessibilityHidden(true)
    }
}

/// Counts up by itself while recording (drawn by the system from a start date, so no updates are
/// needed); frozen at the captured length while paused or interrupted.
private struct RecordingTimer: View {
    let state: RecordingActivityAttributes.ContentState

    var body: some View {
        if state.status == .recording {
            Text(timerInterval: state.timerStart...Date.distantFuture, countsDown: false)
                .multilineTextAlignment(.trailing)
        } else {
            Text(state.frozenTimerText)
        }
    }
}

extension RecordingActivityAttributes.ContentState.Status {
    var label: LocalizedStringKey {
        switch self {
        case .recording: "Recording"
        case .paused: "Paused"
        case .interrupted: "Interrupted"
        // Private Lock Screen: never the lecture's name. Matches `AfterStopPhase.privateTitle`.
        case .afterStop: "Your recording"
        }
    }
}
