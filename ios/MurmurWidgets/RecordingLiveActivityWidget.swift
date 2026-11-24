import ActivityKit
import SwiftUI
import WidgetKit

/// The recording Live Activity: "Recording", the timer and a red dot. Nothing about the lecture —
/// the Lock Screen is Private by default (Design D).
struct RecordingLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: RecordingActivityAttributes.self) { context in
            LockScreenRecordingView(state: context.state)
                .activityBackgroundTint(Color.black.opacity(0.85))
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    RecordingDot(status: context.state.status)
                        .padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.center) {
                    Text(context.state.status.label)
                        .font(.headline)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    RecordingTimer(state: context.state)
                        .font(.headline.monospacedDigit())
                        .padding(.trailing, 4)
                }
            } compactLeading: {
                RecordingDot(status: context.state.status)
            } compactTrailing: {
                RecordingTimer(state: context.state)
                    .font(.caption.monospacedDigit())
                    .frame(maxWidth: 52)
            } minimal: {
                RecordingDot(status: context.state.status)
            }
        }
    }
}

private struct LockScreenRecordingView: View {
    let state: RecordingActivityAttributes.ContentState

    var body: some View {
        HStack(spacing: 12) {
            RecordingDot(status: state.status)
            Text(state.status.label)
                .font(.headline)
            Spacer()
            RecordingTimer(state: state)
                .font(.title2.monospacedDigit().weight(.semibold))
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
    }
}

/// `#FF6B5E` while capturing; hollow while paused or interrupted, so the dot never claims to be
/// recording when it is not.
private struct RecordingDot: View {
    static let red = Color(red: 0xFF / 255, green: 0x6B / 255, blue: 0x5E / 255)
    let status: RecordingActivityAttributes.ContentState.Status

    var body: some View {
        Group {
            if status == .recording {
                Circle().fill(Self.red)
            } else {
                Circle().strokeBorder(Self.red, lineWidth: 2)
            }
        }
        .frame(width: 12, height: 12)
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
