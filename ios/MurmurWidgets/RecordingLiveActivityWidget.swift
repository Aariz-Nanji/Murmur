import ActivityKit
import SwiftUI
import WidgetKit

/// The recording Live Activity, D · Pastel Cards (board U1, Private): charcoal, the dark ink chip
/// with the red dot and "Recording", and the timer. Nothing about the lecture — no name, no
/// folder — because the Lock Screen is Private (Design D).
///
/// The extension does not compile the app's design files, so the few D tokens it needs are
/// restated in `LiveActivityTokens` below, by value, from `design-tokens.json`.
struct RecordingLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: RecordingActivityAttributes.self) { context in
            LockScreenRecordingView(state: context.state)
                .activityBackgroundTint(LiveActivityTokens.charcoal)
                .activitySystemActionForegroundColor(LiveActivityTokens.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    StatusChip(status: context.state.status)
                        .padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    RecordingTimer(state: context.state)
                        .font(.title2.monospacedDigit().weight(.medium))
                        .foregroundStyle(LiveActivityTokens.white)
                        .padding(.trailing, 4)
                }
            } compactLeading: {
                RecordingDot(status: context.state.status)
            } compactTrailing: {
                RecordingTimer(state: context.state)
                    .font(.caption.monospacedDigit().weight(.medium))
                    .foregroundStyle(LiveActivityTokens.white)
                    .frame(maxWidth: 52)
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
}

private struct LockScreenRecordingView: View {
    let state: RecordingActivityAttributes.ContentState

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            StatusChip(status: state.status)
            Spacer(minLength: 8)
            RecordingTimer(state: state)
                .font(.system(size: 34, weight: .medium).monospacedDigit())
                .foregroundStyle(LiveActivityTokens.white)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 18)
        .accessibilityElement(children: .combine)
    }
}

/// "● Recording" in the dark chip (radius 8). Paused or interrupted: a hollow white ring, because
/// it is not recording, so it is not red.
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
            Text(Duration.seconds(state.elapsedSeconds), format: .time(pattern: .minuteSecond))
        }
    }
}

extension RecordingActivityAttributes.ContentState.Status {
    var label: LocalizedStringKey {
        switch self {
        case .recording: "Recording"
        case .paused: "Paused"
        case .interrupted: "Interrupted"
        }
    }
}
