import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

/// The recording Live Activity: "Recording", the timer, a red dot and Mark. Nothing about the
/// lecture — no name, no folder — because the Lock Screen is Private by default (Design D).
///
/// - Compact: red dot + timer. Minimal: red dot.
/// - Expanded (long-press the island): "Recording", timer, Mark.
/// - Lock Screen: the same, as a banner.
///
/// Mark runs `MarkRecordingIntent`, a `LiveActivityIntent`, which performs in the app's process
/// (where the recorder is) even with the phone locked. There is deliberately no Stop button: the
/// Action Button's next press, or the app, stops and saves (decision logged 2026-11-14).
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
                DynamicIslandExpandedRegion(.bottom) {
                    HStack {
                        MarksCount(state: context.state)
                        Spacer()
                        MarkButton(state: context.state)
                    }
                    .padding(.horizontal, 4)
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
            MarkButton(state: state)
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

/// "Mark" — adds a mark at this moment, via the app. Disabled unless capturing, so a paused
/// recording's Lock Screen does not offer something that would not land.
private struct MarkButton: View {
    let state: RecordingActivityAttributes.ContentState

    var body: some View {
        Button(intent: MarkRecordingIntent()) {
            Label("Mark", systemImage: "bookmark.fill")
                .font(.subheadline.weight(.semibold))
        }
        .buttonStyle(.bordered)
        .tint(.white)
        .disabled(state.status != .recording)
    }
}

/// "2 marks", or nothing at none. A count only.
private struct MarksCount: View {
    let state: RecordingActivityAttributes.ContentState

    var body: some View {
        if let marks = state.marks, marks > 0 {
            Text(marks == 1 ? "1 mark" : "\(marks) marks")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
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
