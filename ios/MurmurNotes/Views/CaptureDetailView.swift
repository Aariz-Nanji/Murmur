import SwiftUI
import MurmurKit

/// One capture, in two halves: the AI-generated notes, and the raw transcript they came from.
///
/// Keeping both visible is deliberate. Generated notes are a lossy summary of a lecture that
/// happened once, and the only way to check one is against what was actually said — so the
/// transcript is never hidden behind the notes, and the notes never silently replace it.
struct CaptureDetailView: View {
    let summary: CaptureSummary

    @State private var detail: CaptureDetail?
    @State private var isLoading = false
    @State private var error: String?
    @State private var section: Section = .notes

    /// True only while the regeneration request is being *queued* — a couple of seconds. The
    /// generation itself takes minutes and happens on the server, so nothing on this screen waits
    /// for it and the button comes back almost immediately.
    @State private var isRegenerating = false
    /// Set once a regeneration has been accepted, so the screen can explain what will happen
    /// rather than looking as though the button did nothing.
    @State private var regenerationNotice: String?

    private enum Section: String, CaseIterable {
        case notes = "Notes"
        case transcript = "Transcript"
    }

    var body: some View {
        Group {
            if let detail {
                content(for: detail)
            } else if isLoading {
                ProgressView("Loading…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let error {
                ContentUnavailableView("Could not load", systemImage: "exclamationmark.triangle", description: Text(error))
            } else {
                Color.clear
            }
        }
        .navigationTitle(summary.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                // Notes arrive minutes after they are asked for, so there has to be a way to look
                // again. Pull-to-refresh would only work in the states that happen to be a List.
                Button {
                    Task { await reload() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .disabled(isLoading)
            }
        }
        .task { await load() }
        // The signal half of the fix: without it this screen sat on "Notes are being generated
        // now… refresh to check" through a successful three-minute generation and afterwards.
        // `reload()` and not `regenerate()` — a screen must never re-enter the work that told it
        // something happened.
        .task {
            for await event in await SyncActivity.shared.events() {
                guard event == .notesChanged else { continue }
                await reload()
            }
        }
        // Once `detail` is non-nil the body never shows the inline error view again, so a failure
        // from a refresh or a regeneration needs somewhere else to go.
        .alert("Something went wrong", isPresented: .constant(error != nil && detail != nil)) {
            Button("OK") { error = nil }
        } message: {
            Text(error ?? "")
        }
    }

    private func content(for detail: CaptureDetail) -> some View {
        VStack(spacing: 0) {
            Picker("Section", selection: $section) {
                ForEach(Section.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal)
            .padding(.bottom, 8)

            switch section {
            case .notes: notesView(detail)
            case .transcript: transcriptView(detail)
            }
        }
    }

    // MARK: - Notes

    // A note on the `ForEach` identities below: every one of them keys on position rather than on
    // content. Keying on the text itself looks tidier and is wrong — a model repeating a key point
    // verbatim, or emitting two sections both headed "Introduction", is entirely ordinary output,
    // and SwiftUI's documented behaviour for duplicate `ForEach` ids is undefined results: dropped
    // rows and misapplied animations. Deduplicating server-side would be worse still, since a
    // legitimately repeated point would be silently lost. These lists are rebuilt wholesale when a
    // new version arrives, so position is a perfectly good identity for them.
    @ViewBuilder
    private func notesView(_ detail: CaptureDetail) -> some View {
        if let note = detail.latestNotes, !note.sections.isEmpty {
            List {
                if let summaryText = note.sections.summary {
                    SwiftUI.Section("Summary") { Text(summaryText) }
                }
                if let points = note.sections.keyPoints, !points.isEmpty {
                    SwiftUI.Section("Key points") {
                        ForEach(points.indices, id: \.self) { index in
                            Label(points[index], systemImage: "circle.fill")
                                .labelStyle(BulletLabelStyle())
                        }
                    }
                }
                if let outline = note.sections.outline, !outline.isEmpty {
                    SwiftUI.Section("Outline") {
                        ForEach(outline.indices, id: \.self) { index in
                            outlineRow(outline[index])
                        }
                    }
                }
                if let actions = note.sections.actionItems, !actions.isEmpty {
                    SwiftUI.Section("Action items") {
                        ForEach(actions.indices, id: \.self) { index in
                            let item = actions[index]
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.text)
                                if let owner = item.owner {
                                    Text(owner).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
                if let definitions = note.sections.definitions, !definitions.isEmpty {
                    SwiftUI.Section("Definitions") {
                        ForEach(definitions.indices, id: \.self) { index in
                            let d = definitions[index]
                            VStack(alignment: .leading, spacing: 2) {
                                Text(d.term).font(.headline)
                                Text(d.definition).font(.callout)
                            }
                        }
                    }
                }
                if let questions = note.sections.examQuestions, !questions.isEmpty {
                    SwiftUI.Section("Practice questions") {
                        ForEach(questions.indices, id: \.self) { index in
                            let q = questions[index]
                            VStack(alignment: .leading, spacing: 4) {
                                Text(q.question).font(.headline)
                                Text(q.answer).font(.callout).foregroundStyle(.secondary)
                            }
                        }
                    }
                }

                versionSection(note: note, detail: detail)
            }
        } else {
            ContentUnavailableView {
                Label("No notes yet", systemImage: "sparkles")
            } description: {
                // The queue's own blockage comes first. Everything below it describes a job that
                // is in flight or has finished; when the server is refusing every nudge outright,
                // all of those are politely false and "refresh to check" is advice that can never
                // work. This is the sentence the user needed and never got.
                Text(
                    blockedNote(for: detail)
                        ?? regenerationNotice
                        ?? detail.noteFailure
                        ?? emptyStateDescription(for: detail)
                )
            } actions: {
                Button("Read the transcript") { section = .transcript }

                // Two buttons, never both, and which one appears is decided by whether the
                // server already owes this capture some notes.
                //
                // The old screen showed "Generate notes" unconditionally, directly under text
                // saying "Notes are being generated now". Pressing it was the *expected* thing
                // to do — nothing else on the screen ever changed — and it called the
                // regenerate endpoint, which used to discard a part-finished job's already-paid-
                // for chunk summaries and restart on the premium model the user had not chosen.
                // The server no longer destroys that work, but a screen should not offer an
                // action whose honest description is "do again, differently, what is already
                // happening". Offering the refresh is what the user actually wanted.
                if isGenerating(detail) {
                    Button(isLoading ? "Checking…" : "Check for notes") {
                        Task { await reload() }
                    }
                    .disabled(isLoading)
                } else {
                    // Named for what it does. The empty state's button and `versionSection`'s
                    // hit the same endpoint and the same premium model; only one of them used
                    // to say so.
                    Button(isRegenerating ? "Requesting…" : "Generate on a better model") {
                        Task { await regenerate() }
                    }
                    .disabled(isRegenerating)
                }
            }
        }
    }

    /// Whether the server currently owes this capture a set of notes.
    ///
    /// `status` is the server's word and is treated as a closed question with an open
    /// vocabulary: only the exact string `generating` means work is in flight, and anything
    /// unrecognised means "not in flight", which leaves the regenerate button available. That is
    /// the safe direction to be wrong in — the server refuses to clobber an unfinished job
    /// anyway, so the worst case is a button that reports "already being generated".
    private func isGenerating(_ detail: CaptureDetail) -> Bool {
        detail.status == "generating"
    }

    /// Why the note queue is not moving, when this capture is one of the things waiting on it.
    ///
    /// Read from `NoteQueueStatus`, which holds what the last nudge learned. Nil unless the
    /// failure is permanent *and* actionable — a tunnel, a cold-start 502 or a timeout leaves
    /// nothing here on purpose, because the job is durable and the next refresh retries.
    ///
    /// Gated on `isGenerating` because the alert is about the queue rather than this capture: a
    /// capture that already has its notes is not waiting for anything, and telling its reader
    /// that notes cannot be generated would be false.
    private func blockedNote(for detail: CaptureDetail) -> String? {
        guard isGenerating(detail) else { return nil }
        return NoteQueueStatus.shared.alert?.message
    }

    @ViewBuilder
    private func outlineRow(_ item: NoteSections.OutlineItem) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(item.heading).font(.headline)
                Spacer(minLength: 8)
                // The one thing in the notes that can be checked against the transcript without
                // reading both end to end, which is why it is on screen rather than merely in the
                // payload: a heading timed at 00:00 is a visible sign the outline is not grounded.
                if let startMs = item.startMs {
                    Text(timeText(startMs))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            ForEach(item.points.indices, id: \.self) { index in
                Text("• " + item.points[index]).font(.callout)
            }
        }
    }

    /// Which model wrote these notes, and how to ask for a better set.
    ///
    /// The model name is not trivia. Automatic generation and an explicit regeneration run on
    /// different providers, and the backend records whichever model actually answered rather than
    /// the one it asked for — so this line is the only way a reader can tell which of the two
    /// produced what they are looking at.
    @ViewBuilder
    private func versionSection(note: NoteVersion, detail: CaptureDetail) -> some View {
        SwiftUI.Section {
            LabeledContent("Generated by", value: note.model)
            LabeledContent(
                "Generated",
                value: note.generatedAt.formatted(date: .abbreviated, time: .shortened)
            )

            if detail.notes.count > 1 {
                Text("\(detail.notes.count) versions kept. This is the newest.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            if let blocked = blockedNote(for: detail) {
                // The capture is `generating` and the queue cannot move it. Said instead of "a
                // new version is being generated", which is technically true of the row in the
                // database and entirely misleading about what is going to happen.
                Label(blocked, systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange)
            } else if isGenerating(detail) {
                Text("A new version is being generated. These notes stay until it arrives.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            // The entire visible difference between "you never pressed the button" and "you
            // pressed it, three attempts failed over three and a half minutes and the job was
            // abandoned". Everything else on this screen — the notes, the model, the timestamp,
            // the capture's status — is identical in both cases, which is exactly why a failed
            // regeneration used to be invisible.
            if let failure = detail.noteFailure {
                Label(failure, systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange)
            }

            Button(isRegenerating ? "Requesting…" : "Regenerate on a better model") {
                Task { await regenerate() }
            }
            // Disabled while a generation is in flight, because there is nothing for it to do:
            // the server leaves an unfinished job alone rather than restarting it, so the
            // button's only possible effect would be to say "already running".
            .disabled(isRegenerating || isGenerating(detail))

            // Said plainly because otherwise the button reads as destructive. It is not: the
            // regeneration runs on a different, stronger model and is stored as an additional
            // version, so the worst case is two sets of notes rather than a good set overwritten
            // by a worse one. That is the whole reason notes are versioned.
            Text(regenerationNotice ?? regenerateCaption(for: detail))
                .font(.caption).foregroundStyle(.secondary)
        } header: {
            Text("This version")
        }
    }

    private func regenerateCaption(for detail: CaptureDetail) -> String {
        isGenerating(detail)
            ? "Available again once the version in progress finishes."
            : "Adds a new version on a different, stronger model. This one is kept either way."
    }

    /// What to say when a capture has no notes.
    ///
    /// `status` is a plain string because the server owns the vocabulary and a value this build
    /// has never seen must not break anything — hence the default, which is true of every possible
    /// status rather than a guess about which one this is.
    private func emptyStateDescription(for detail: CaptureDetail) -> String {
        switch detail.status {
        case "transcript_only":
            return "Note generation did not succeed for this recording. The transcript is still here, and you can try again on a better model."
        case "failed":
            return "This recording did not finish processing. The transcript below is whatever arrived; you can still ask for notes."
        case "generating":
            return "Notes are being generated now. This takes a few minutes for a long lecture — refresh to check."
        case "transcribing", "syncing":
            return "This recording is still being processed. Notes are generated once its transcript reaches the server."
        default:
            return "No notes have been generated for this recording yet."
        }
    }

    // MARK: - Transcript

    @ViewBuilder
    private func transcriptView(_ detail: CaptureDetail) -> some View {
        if let transcript = detail.transcript {
            List {
                if !detail.bookmarks.isEmpty {
                    SwiftUI.Section("Bookmarks") {
                        ForEach(detail.bookmarks.indices, id: \.self) { index in
                            let mark = detail.bookmarks[index]
                            HStack {
                                Text(timeText(mark.atMs))
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                    .frame(width: 52, alignment: .leading)
                                Text(mark.label ?? "Bookmark")
                            }
                        }
                    }
                }
                SwiftUI.Section("Transcript") {
                    // Segment by segment rather than one wall of text, so a 90-minute lecture
                    // stays navigable and the timeline is visible.
                    ForEach(transcript.segments.indices, id: \.self) { index in
                        let segment = transcript.segments[index]
                        VStack(alignment: .leading, spacing: 4) {
                            Text(timeText(segment.startMs))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                            Text(segment.text)
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
        } else {
            ContentUnavailableView(
                "No transcript",
                systemImage: "text.alignleft",
                description: Text("This recording has not finished syncing.")
            )
        }
    }

    // MARK: - Loading

    private func load() async {
        guard detail == nil else { return }
        await reload()
    }

    /// Fetch the capture again, whatever is already on screen.
    ///
    /// Deliberately does not clear `detail` on failure: a refresh that could not reach the server
    /// should leave the notes the user was reading exactly where they were.
    private func reload() async {
        guard !isLoading, let key = DeviceEnrolment.deviceKey else { return }
        isLoading = true
        defer { isLoading = false }

        let client = MurmurAPIClient(baseURL: DeviceEnrolment.baseURL, deviceKey: key)
        do {
            let fetched = try await client.fetchCapture(id: summary.id)
            detail = fetched

            if isGenerating(fetched) {
                // Refreshing is not just looking — it is the moment to push the queue, exactly as
                // the library does. Without this, a regeneration requested from this screen gets
                // one nudge and is then never pushed again from here, and the user has to go back
                // to the library to make progress on notes they asked for from this one.
                //
                // Safe against the event subscription above, which also calls this: a nudge
                // publishes only when a job *finishes*, and a capture whose job just finished is
                // no longer `generating`, so the event cannot drive a nudge for the capture it
                // was published about. For a different capture's event it starts (or folds
                // into) a loop that this capture genuinely still needs.
                NoteQueueNudger.shared.nudge()
            } else {
                // The work this notice was describing has landed (or been abandoned), so the
                // notice is now false. Leaving it would have "refresh in a few minutes" sitting
                // under the very notes it was waiting for.
                regenerationNotice = nil
            }
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// Ask the server for a fresh attempt on the premium model.
    ///
    /// Queues rather than generates — the endpoint answers 202 and the notes appear minutes later
    /// — so this pushes the queue and returns. Waiting would mean a disabled button and a stuck
    /// screen for the length of a model run, for no benefit: the result has to be refreshed into
    /// view either way.
    private func regenerate() async {
        guard !isRegenerating, let key = DeviceEnrolment.deviceKey else { return }
        isRegenerating = true
        defer { isRegenerating = false }

        let client = MurmurAPIClient(baseURL: DeviceEnrolment.baseURL, deviceKey: key)
        do {
            let queued = try await client.regenerateNotes(captureId: summary.id)
            // Two different true sentences, because the server now does two different things.
            // Claiming "queued on a stronger model" when the server left an existing job alone
            // would be the same class of lie the old unconditional re-enqueue told in reverse.
            regenerationNotice = queued.alreadyRunning
                ? "A version was already being generated, so that one was left to finish rather than restarted. It will appear here when it is ready."
                : "Queued on a different, stronger model. This takes a few minutes — anything already here is kept."
            // Not awaited: this loops until the server says the queue is empty, which is minutes.
            // If a loop is already running it is asked to take another look rather than dropped,
            // which is what gets the job just queued above pushed at all.
            NoteQueueNudger.shared.nudge()
            // Picks up the capture's new `generating` status so the screen reflects the request
            // immediately, rather than looking unchanged until the notes themselves land.
            await reload()
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func timeText(_ ms: Int) -> String {
        let total = ms / 1000
        return total < 3600
            ? String(format: "%02d:%02d", total / 60, total % 60)
            : String(format: "%d:%02d:%02d", total / 3600, (total % 3600) / 60, total % 60)
    }
}

private struct BulletLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            configuration.icon.font(.system(size: 5)).foregroundStyle(.secondary)
            configuration.title
        }
    }
}
