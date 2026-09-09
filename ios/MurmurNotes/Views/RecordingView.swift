import SwiftUI
import MurmurKit
import UIKit

struct RecordingView: View {
    @Bindable var recorder: AudioRecorderService
    let onStop: () -> Void

    var body: some View {
        VStack(spacing: 32) {
            Text(timeString(recorder.elapsed))
                .font(.system(size: 64, weight: .light, design: .rounded))
                .monospacedDigit()          // stops the layout jittering as digits change
                .contentTransition(.numericText())

            // A live meter is the only honest proof the microphone is working. A spinner is not.
            LevelMeter(level: recorder.level)
                .frame(height: 8)
                .padding(.horizontal, 40)

            if case .low(let seconds) = recorder.diskWarning {
                Label("About \(seconds / 60) minutes of space left", systemImage: "externaldrive.badge.exclamationmark")
                    .foregroundStyle(.orange)
            } else if case .critical(let seconds) = recorder.diskWarning {
                Label("Storage almost full — \(seconds / 60) minutes left", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
            }

            Spacer()

            HStack(spacing: 48) {
                Button {
                    recorder.addBookmark()
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                } label: {
                    VStack {
                        Image(systemName: "bookmark.fill").font(.title)
                        Text("Bookmark").font(.caption)
                    }
                }
                .disabled(recorder.session?.state != .recording)

                Button(role: .destructive, action: onStop) {
                    VStack {
                        Image(systemName: "stop.circle.fill").font(.system(size: 56))
                        Text("Stop").font(.caption)
                    }
                }
            }
            .padding(.bottom, 48)
        }
        .padding()
        // The screen must not sleep mid-lecture — the recording survives it, but the user
        // watching the timer should not have to keep tapping.
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
    }

    private func timeString(_ interval: TimeInterval) -> String {
        let total = Int(interval)
        return String(format: "%02d:%02d:%02d", total / 3600, (total % 3600) / 60, total % 60)
    }
}

struct LevelMeter: View {
    let level: Float

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                Capsule()
                    .fill(.tint)
                    .frame(width: proxy.size.width * CGFloat(level))
                    .animation(.linear(duration: 0.1), value: level)
            }
        }
    }
}
