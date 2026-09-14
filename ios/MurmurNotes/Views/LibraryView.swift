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

    @State private var captures: [CaptureSummary] = []
    @State private var isLoading = false
    /// Distinguishes "we have not looked yet" from "we looked and there is nothing", so a fresh
    /// launch does not flash an empty-library message before the first request returns.
    @State private var hasLoadedOnce = false

    var body: some View {
        NavigationStack {
            Group {
                if captures.isEmpty && hasLoadedOnce && !isLoading {
                    emptyState
                } else {
                    list
                }
            }
            .navigationTitle("Library")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    if isLoading { ProgressView() }
                }
            }
            .safeAreaInset(edge: .bottom) { recordBar }
            .refreshable { await load() }
            .task { await load() }
            .fullScreenCover(isPresented: $isRecording) {
                RecordingView(recorder: recorder) { finishRecording() }
            }
            .alert("Something went wrong", isPresented: .constant(error != nil)) {
                Button("OK") { error = nil }
            } message: {
                Text(error ?? "")
            }
        }
    }

    // MARK: - Pieces

    private var list: some View {
        List(captures) { capture in
            NavigationLink {
                CaptureDetailView(summary: capture)
            } label: {
                CaptureRow(capture: capture)
            }
        }
        .listStyle(.plain)
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label("No recordings yet", systemImage: "waveform")
        } description: {
            Text("Recordings you make appear here once they have been transcribed and synced.")
        }
    }

    private var recordBar: some View {
        VStack(spacing: 10) {
            if let progress = transcribingProgress {
                VStack(spacing: 6) {
                    ProgressView(value: progress).frame(maxWidth: 260)
                    Text("Transcribing… \(Int(progress * 100))%")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }

            Button {
                startRecording()
            } label: {
                Label("Record a lecture", systemImage: "record.circle")
                    .font(.title3.weight(.medium))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
            .disabled(transcribingProgress != nil)
        }
        .padding(.horizontal)
        .padding(.vertical, 12)
        .background(.bar)
    }

    // MARK: - Actions

    private func load() async {
        isLoading = true
        defer { isLoading = false; hasLoadedOnce = true }

        guard let key = DeviceEnrolment.deviceKey else { return }
        let client = MurmurAPIClient(baseURL: DeviceEnrolment.baseURL, deviceKey: key)
        do {
            captures = try await client.listCaptures()

            // A capture still `generating` means the server has queued work it has not finished,
            // and on Hobby the scheduled backstop only runs once a day — so pull-to-refresh is
            // the moment to push the queue. Matched positively rather than by exclusion: the
            // server owns this vocabulary, and a status this build has never heard of should not
            // start a loop that spends money.
            if captures.contains(where: { $0.status == "generating" }) {
                NoteQueueNudger.shared.nudge()
            }
        } catch {
            // Deliberately does not clear `captures`: a failed refresh should leave what is
            // already on screen rather than blanking a library the user was reading.
            self.error = error.localizedDescription
        }
    }

    private func startRecording() {
        do {
            try recorder.start(type: .lecture, title: defaultTitle())
            isRecording = true
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// Stop, then transcribe and queue what was recorded.
    ///
    /// The ordering here is load-bearing: `recorder.stop()` is what calls
    /// `RecordingSession.finish()`, and `durationSeconds` is only valid afterwards. Reading
    /// `recorder.session` first would capture an unfinished session and report a duration of zero.
    private func finishRecording() {
        let url = recorder.stop()
        let session = recorder.session
        isRecording = false

        guard let url, let session else { return }

        transcribingProgress = 0
        Task {
            do {
                try await CaptureCoordinator.shared.finish(
                    recording: url, session: session, title: defaultTitle()
                ) { fraction in
                    Task { @MainActor in transcribingProgress = fraction }
                }
                await load()
            } catch {
                // The audio file is still on disk and the capture keeps its clientId, so this is
                // recoverable rather than a lost lecture (design §4).
                self.error = error.localizedDescription
            }
            transcribingProgress = nil
        }
    }

    /// Minute precision, so two lectures recorded in the same minute get the same name. Worth
    /// fixing when titles become editable; not worth inventing a scheme for now.
    private func defaultTitle() -> String {
        "Lecture — " + Date().formatted(date: .abbreviated, time: .shortened)
    }
}

private struct CaptureRow: View {
    let capture: CaptureSummary

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(capture.title).font(.headline).lineLimit(2)

            HStack(spacing: 6) {
                Text(capture.startedAt.formatted(date: .abbreviated, time: .shortened))
                Text("·")
                Text(durationText)
                if capture.hasNotes {
                    Text("·")
                    Label("Notes", systemImage: "sparkles").labelStyle(.titleAndIcon)
                }
                if let note = statusNote {
                    Text("·")
                    Text(note)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }

    /// What, if anything, to say about this capture's progress beyond the Notes badge.
    ///
    /// `status` is a plain string because the server owns the vocabulary, so the only branch that
    /// really matters is the last one: a value this build has never seen is not an error and must
    /// not render as one. It says nothing extra and the row stays perfectly usable.
    private var statusNote: String? {
        switch capture.status {
        case "generating":
            // With notes already present this is a regeneration, and saying so matters — the
            // existing notes are not about to vanish, a second version is on its way.
            return capture.hasNotes ? "New version coming" : "Notes pending"
        case "transcribing": return "Transcribing"
        case "syncing": return "Syncing"
        case "transcript_only": return capture.hasNotes ? nil : "Transcript only"
        case "failed": return "Did not finish"
        case "ready": return nil
        default: return nil
        }
    }

    private var durationText: String {
        let total = capture.durationSeconds
        if total < 60 { return "\(total)s" }
        let minutes = total / 60
        return minutes < 60 ? "\(minutes) min" : String(format: "%dh %02dm", minutes / 60, minutes % 60)
    }
}
