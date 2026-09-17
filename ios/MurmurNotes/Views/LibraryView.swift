import SwiftUI
import MurmurKit

struct LibraryView: View {
    /// Foregrounding is one of the two automatic re-entry points into background work — the
    /// other is `refresh()` itself. Without it, a nudge loop that hit its iteration or time
    /// bound while the user was elsewhere left the rest of a lecture unpushed until something
    /// was tapped, and an outbox item that failed its one attempt waited indefinitely.
    @Environment(\.scenePhase) private var scenePhase

    @State private var recorder = AudioRecorderService()
    @State private var isRecording = false
    @State private var error: String?
    /// Non-nil while a finished recording is being transcribed. Design §4 requires progress be
    /// shown: transcription of a 90-minute lecture takes a couple of minutes even at ~50× real
    /// time, and a Stop button that appears to do nothing for that long reads as a crash.
    @State private var transcribingProgress: Double?

    @State private var captures: [CaptureSummary] = []
    /// Recordings that are transcribed and safely on disk but have not reached the server.
    /// They are not in `captures` — the library lists what the server has — so without this the
    /// user's most recent lecture is simply absent while it waits for a signal.
    @State private var waiting: [QueuedCapture] = []
    @State private var isLoading = false
    /// Distinguishes "we have not looked yet" from "we looked and there is nothing", so a fresh
    /// launch does not flash an empty-library message before the first request returns.
    @State private var hasLoadedOnce = false

    var body: some View {
        NavigationStack {
            Group {
                if captures.isEmpty && waiting.isEmpty && hasLoadedOnce && !isLoading {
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
            .refreshable { await refresh() }
            .task { await refresh() }
            // The other half of the missing signal. `NoteJobDriver` and `SyncQueue` publish when
            // something they did changed what this screen should show; this is what turns that
            // into a reload. Deliberately `reload()` and not `refresh()`: reloading re-reads,
            // while refreshing also drains the outbox and nudges the note queue, and a signal
            // that re-triggered the work that produced it is a loop that spends money.
            .task {
                for await _ in await SyncActivity.shared.events() {
                    await reload()
                }
            }
            .onChange(of: scenePhase) { _, phase in
                guard phase == .active, hasLoadedOnce else { return }
                Task { await refresh() }
            }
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
        List {
            if !waiting.isEmpty {
                SwiftUI.Section {
                    ForEach(waiting, id: \.payload.clientId) { item in
                        WaitingRow(item: item)
                    }
                    if waiting.contains(where: { $0.isParked }) {
                        Button("Try uploading again") {
                            Task { await retryUploads() }
                        }
                    }
                } header: {
                    Text("Waiting to upload")
                } footer: {
                    Text("These are saved on this phone. They appear above once they reach the server.")
                }
            }

            // Not navigable, on purpose: a waiting capture has no server id, so a detail screen
            // for one would fetch a capture that does not exist yet and render an error.
            // The queue-wide blockage, if there is one, read here rather than inside the row so
            // that the observation registers once per redraw instead of once per capture.
            let queueAlert = NoteQueueStatus.shared.alert
            ForEach(captures) { capture in
                NavigationLink {
                    CaptureDetailView(summary: capture)
                } label: {
                    CaptureRow(capture: capture, queueAlert: queueAlert)
                }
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

    /// Look again, and push whatever still needs pushing.
    ///
    /// The app's one place where outstanding background work gets re-driven, and the reason
    /// there now is one: `SyncQueue.drain()` had a single call site (just after a recording was
    /// transcribed) and `retryParked()` had none, so a lecture that failed its one upload
    /// attempt waited for the user to record another lecture. Launch, pull-to-refresh and
    /// foregrounding all come through here.
    ///
    /// Ordered deliberately: send local work first, so a capture that reaches the server during
    /// this call is in the list this call then fetches, rather than appearing one refresh late.
    private func refresh() async {
        await CaptureCoordinator.shared.drainPending()
        await reload(pushingQueue: true)
    }

    /// Re-read, and change nothing.
    ///
    /// What a `SyncActivity` event triggers. It must not drain or nudge: the event was published
    /// *by* a drain or a nudge, and re-entering the thing that published it is a loop — and one
    /// that costs a model call per turn.
    private func reload(pushingQueue: Bool = false) async {
        isLoading = true
        defer { isLoading = false; hasLoadedOnce = true }

        waiting = await CaptureCoordinator.shared.pendingUploads()

        guard let key = DeviceEnrolment.deviceKey else { return }
        let client = MurmurAPIClient(baseURL: DeviceEnrolment.baseURL, deviceKey: key)
        do {
            captures = try await client.listCaptures()

            // A capture still `generating` means the server has queued work it has not finished,
            // and nothing on the server side is scheduled to finish it — so this is the moment
            // to push the queue. Matched positively rather than by exclusion: the server owns
            // this vocabulary, and a status this build has never heard of should not start a
            // loop that spends money.
            if pushingQueue, captures.contains(where: { $0.status == "generating" }) {
                NoteQueueNudger.shared.nudge()
            }
        } catch {
            // Deliberately does not clear `captures`: a failed refresh should leave what is
            // already on screen rather than blanking a library the user was reading.
            self.error = error.localizedDescription
        }
    }

    private func retryUploads() async {
        await CaptureCoordinator.shared.retryParkedUploads()
        await reload()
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
                await refresh()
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

/// A recording that is on this phone and not yet on the server.
///
/// Says which of the two waiting states it is in, because they call for different things from
/// the user: one needs patience, the other needs the button underneath this list.
private struct WaitingRow: View {
    let item: QueuedCapture

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(item.payload.title).font(.headline).lineLimit(2)
            HStack(spacing: 6) {
                Image(systemName: item.isParked
                      ? "exclamationmark.arrow.triangle.2.circlepath"
                      : "arrow.up.circle")
                Text(item.isParked
                     ? "Upload did not succeed — saved on this phone"
                     : "Waiting to upload")
            }
            .font(.caption)
            .foregroundStyle(item.isParked ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
        }
        .padding(.vertical, 2)
    }
}

private struct CaptureRow: View {
    let capture: CaptureSummary
    /// Why the note queue is not moving, when it is not moving for a reason a person can fix.
    /// Nil for every transient failure, which is most of them — see `NoteQueueHealth`.
    let queueAlert: NoteQueueAlert?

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
            // Orange for the one case that is asking for something, matching `WaitingRow`'s
            // parked state and the failure line on the detail screen. Not red: nothing is broken
            // and nothing has been lost, and a red row on a library of lectures reads as one.
            .foregroundStyle(blockedNote != nil ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
        }
        .padding(.vertical, 2)
    }

    /// The queue-wide blockage, but only for a capture that is actually waiting on the queue.
    ///
    /// A capture that is `ready` is not waiting for anything, so a missing API key is not its
    /// problem and putting the line on its row would make the whole library look broken over one
    /// lecture that cannot generate.
    private var blockedNote: String? {
        guard capture.status == "generating", capture.noteFailure == nil else { return nil }
        return queueAlert?.rowNote
    }

    /// What, if anything, to say about this capture's progress beyond the Notes badge.
    ///
    /// `status` is a plain string because the server owns the vocabulary, so the only branch that
    /// really matters is the last one: a value this build has never seen is not an error and must
    /// not render as one. It says nothing extra and the row stays perfectly usable.
    ///
    /// `noteFailure` is checked before the status, and that order is the fix for a regeneration
    /// that failed leaving no trace anywhere: a capture that already had notes ends up back at
    /// `ready` with its notes intact, so every status-derived label says exactly what it said
    /// before the button was pressed. The failure is the only thing that changed, so it is the
    /// thing the row leads with.
    private var statusNote: String? {
        if capture.noteFailure != nil {
            return capture.hasNotes ? "New version failed" : "Notes did not generate"
        }
        // Ahead of the status, because "Notes pending" is true and useless when the server has
        // no key: it is what the row said for a whole session while every nudge was refused, and
        // it is what made the problem take a debugging session to find. This says why.
        if let blockedNote { return blockedNote }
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
