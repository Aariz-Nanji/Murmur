import SwiftUI
import MurmurKit

struct LibraryView: View {
    @State private var recorder = AudioRecorderService()
    @State private var isRecording = false
    @State private var error: String?
    /// Non-nil while a finished recording is being transcribed. Design §4 requires progress be
    /// shown: transcription of a 90-minute lecture takes a couple of minutes even at ~50× real
    /// time, and a Stop button that appears to do nothing for that long reads as a crash.
    @State private var transcribingProgress: Double?

    var body: some View {
        NavigationStack {
            VStack {
                Spacer()
                Button {
                    do {
                        try recorder.start(type: .lecture, title: defaultTitle())
                        isRecording = true
                    } catch {
                        self.error = error.localizedDescription
                    }
                } label: {
                    Label("Record a lecture", systemImage: "record.circle")
                        .font(.title2)
                        .padding()
                }
                .buttonStyle(.borderedProminent)
                .disabled(transcribingProgress != nil)

                if let progress = transcribingProgress {
                    VStack(spacing: 8) {
                        ProgressView(value: progress)
                            .frame(maxWidth: 220)
                        Text("Transcribing… \(Int(progress * 100))%")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.top, 24)
                }
                Spacer()
            }
            .navigationTitle("Library")
            .fullScreenCover(isPresented: $isRecording) {
                RecordingView(recorder: recorder) { finishRecording() }
            }
            .alert("Could not record", isPresented: .constant(error != nil)) {
                Button("OK") { error = nil }
            } message: {
                Text(error ?? "")
            }
        }
    }

    /// Stop, then transcribe and queue what was recorded.
    ///
    /// The ordering in the `guard` is load-bearing and easy to get wrong: `recorder.stop()` is
    /// what calls `RecordingSession.finish()`, and `durationSeconds` is only valid afterwards.
    /// Reading `recorder.session` first would capture a session that had not been finished and
    /// report a duration of zero. Swift evaluates the conditions left to right, so this is
    /// correct — but it is correct by accident of ordering, hence the comment.
    private func finishRecording() {
        let url = recorder.stop()
        let session = recorder.session
        isRecording = false

        guard let url, let session else { return }

        transcribingProgress = 0
        Task {
            do {
                try await CaptureCoordinator.shared.finish(
                    recording: url,
                    session: session,
                    title: defaultTitle()
                ) { fraction in
                    Task { @MainActor in transcribingProgress = fraction }
                }
            } catch {
                // The audio file is still on disk and the capture keeps its clientId, so this is
                // recoverable rather than a lost lecture (design §4).
                self.error = error.localizedDescription
            }
            transcribingProgress = nil
        }
    }

    private func defaultTitle() -> String {
        "Lecture — " + Date().formatted(date: .abbreviated, time: .shortened)
    }
}
