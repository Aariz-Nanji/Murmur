import SwiftUI
import MurmurKit

/// One capture, in two halves: the AI-generated notes, and the raw transcript they came from.
///
/// Keeping both visible is deliberate. Generated notes are a lossy summary of a lecture that
/// happened once, and the only way to check one is against what was actually said — so the
/// transcript is never hidden behind the notes, and the notes never silently replace it.
struct CaptureDetailView: View {
    let summary: CaptureSummary

    /// Deleting a recording leaves this screen with nothing to show, so it takes itself off.
    @Environment(\.dismiss) private var dismiss
    @Environment(\.murmurTheme) private var theme

    private var palette: MurmurPalette { theme.palette }

    @State private var detail: CaptureDetail?
    @State private var isLoading = false
    @State private var error: String?
    @State private var section: Section = .notes

    /// The folders this recording could be moved into. Fetched here rather than handed down from
    /// the library, so the menu is right even if the library's copy is a minute old.
    @State private var folders: [Folder] = []
    @State private var isRenaming = false
    @State private var renamedTitle = ""
    @State private var isConfirmingDelete = false

    /// True only while the regeneration request is being *queued* — a couple of seconds. The
    /// generation itself takes minutes and happens on the server, so nothing on this screen waits
    /// for it and the button comes back almost immediately.
    @State private var isRegenerating = false
    /// Set once a regeneration has been accepted, so the screen can explain what will happen
    /// rather than looking as though the button did nothing.
    @State private var regenerationNotice: String?

    /// Where this lecture already is in Google Drive, for the "In Drive: Maths · Open" line.
    /// Empty when it has never been exported, or when Drive export is not available at all.
    @State private var driveLocations: [CaptureExportLocation] = []
    @State private var isExportingToDrive = false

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
        // The fetched title, not the one the library was holding when this screen was pushed —
        // otherwise renaming from here leaves the old name in the navigation bar above the new one.
        .navigationTitle(detail?.title ?? summary.title)
        .navigationBarTitleDisplayMode(.inline)
        // The note screen is the light half of the palette (`paper`, `inkDark`), so everything the
        // system draws for us (the picker, list chrome, the bar's text and the status bar) is told
        // it is on a light surface. Left to follow the device setting, a phone in dark mode would
        // put white system text on `paper`.
        .background(palette.paper)
        .environment(\.colorScheme, .light)
        .toolbarColorScheme(.light, for: .navigationBar)
        .toolbarBackground(palette.paper, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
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
            ToolbarItem(placement: .topBarTrailing) { editMenu }
        }
        .task { await load() }
        .task { await loadFolders() }
        .task { await loadDriveLocations() }
        .sheet(isPresented: $isExportingToDrive) {
            SingleExportSheet(
                captureId: summary.id,
                folderId: detail?.folderId ?? summary.folderId,
                existing: driveLocations,
                onFinished: { Task { await loadDriveLocations() } }
            )
            // The sheet is the dark half of the palette; this screen forces light for `paper`.
            .environment(\.colorScheme, .dark)
        }
        .alert("Rename recording", isPresented: $isRenaming) {
            TextField("Name", text: $renamedTitle)
            Button("Cancel", role: .cancel) { }
            Button("Save") { Task { await commitRename() } }
                // A courtesy. `CaptureUpdate.rename(to:)` is the check that actually holds, and
                // the server is the authority after it.
                .disabled(renamedTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        } message: {
            Text("A blank name makes a row you cannot tell from its neighbours.")
        }
        .confirmationDialog(
            "Delete “\(detail?.title ?? summary.title)”?",
            isPresented: $isConfirmingDelete,
            titleVisibility: .visible
        ) {
            Button("Delete recording", role: .destructive) {
                Task { await delete() }
            }
            Button("Keep it", role: .cancel) { }
        } message: {
            Text(deletionWarning)
        }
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
        // A real binding, not `.constant`: a constant one discards the `false` SwiftUI writes
        // when the alert goes away, so an alert dismissed by anything other than its own OK
        // button left `error` set and came straight back. See the matching note in
        // `LibraryView`, where the same line was found.
        .alert(
            "Something went wrong",
            isPresented: Binding(
                get: { error != nil && detail != nil }, set: { if !$0 { error = nil } }
            )
        ) {
            Button("OK") { error = nil }
        } message: {
            Text(error ?? "")
        }
        // Last, after every alert and dialog: `tint` only reaches what is declared above it, and
        // an alert's buttons otherwise draw in system blue, which reads as a different app.
        .tint(palette.accent)
    }

    private func content(for detail: CaptureDetail) -> some View {
        VStack(spacing: 0) {
            driveLine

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
            // One ordered list of every section, typed and generic together, because the reading
            // order cuts across that split: drawing all six typed sections first put a maths
            // note's practice questions above the worked examples they test. `inReadingOrder` is
            // MurmurKit's, where `swift test` can reach it — see `NoteSectionOrder`.
            let sections = note.sections.inReadingOrder
            List {
                ForEach(sections.indices, id: \.self) { index in
                    noteSection(sections[index])
                }

                versionSection(note: note, detail: detail)
            }
            .noteListChrome(palette)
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

    /// One section of a note, drawn by whichever view fits its shape.
    ///
    /// Exhaustive over `NoteSections.Section` and with no `default`, so adding a seventh typed
    /// section is a compile error here rather than a section that silently never appears. The
    /// headings are literals rather than `SectionCatalogue.heading(for:)` lookups because each of
    /// these is a bespoke view that owns its own wording; the catalogue carries the same words so
    /// a second renderer agrees with this one, and `SectionCatalogue` says so above its table.
    @ViewBuilder
    private func noteSection(_ section: NoteSections.Section) -> some View {
        switch section {
        case .summary(let text):
            NoteSection("Summary") { Text(text).murmurText(.body).foregroundStyle(palette.inkDark) }

        case .keyPoints(let points):
            NoteSection("Key points") {
                ForEach(points.indices, id: \.self) { index in
                    Label(points[index], systemImage: "circle.fill")
                        .labelStyle(BulletLabelStyle(dot: palette.inkDarkMuted))
                        .murmurText(.body)
                        .foregroundStyle(palette.inkDark)
                }
            }

        case .outline(let outline):
            NoteSection("Outline") {
                ForEach(outline.indices, id: \.self) { index in
                    outlineRow(outline[index])
                }
            }

        case .actionItems(let actions):
            NoteSection("Action items") {
                ForEach(actions.indices, id: \.self) { index in
                    let item = actions[index]
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.text).murmurText(.body).foregroundStyle(palette.inkDark)
                        if let owner = item.owner {
                            Text(owner).murmurText(.captionMuted)
                                .foregroundStyle(palette.inkDarkMuted)
                        }
                    }
                }
            }

        case .definitions(let definitions):
            NoteSection("Definitions") {
                ForEach(definitions.indices, id: \.self) { index in
                    let definition = definitions[index]
                    VStack(alignment: .leading, spacing: 2) {
                        Text(definition.term).murmurText(.rowSelected)
                            .foregroundStyle(palette.inkDark)
                        Text(definition.definition).murmurText(.body)
                            .foregroundStyle(palette.inkDark)
                    }
                }
            }

        case .examQuestions(let questions):
            NoteSection("Practice questions") {
                ForEach(questions.indices, id: \.self) { index in
                    let question = questions[index]
                    VStack(alignment: .leading, spacing: 4) {
                        Text(question.question).murmurText(.rowSelected)
                            .foregroundStyle(palette.inkDark)
                        Text(question.answer).murmurText(.body)
                            .foregroundStyle(palette.inkDarkMuted)
                    }
                }
            }

        case .subject(let subject):
            SubjectSectionView(section: subject)
        }
    }

    @ViewBuilder
    private func outlineRow(_ item: NoteSections.OutlineItem) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(item.heading).murmurText(.rowSelected).foregroundStyle(palette.inkDark)
                Spacer(minLength: 8)
                // The one thing in the notes that can be checked against the transcript without
                // reading both end to end, which is why it is on screen rather than merely in the
                // payload: a heading timed at 00:00 is a visible sign the outline is not grounded.
                if let startMs = item.startMs {
                    Text(timeText(startMs))
                        .murmurText(.captionMutedTabular)
                        .foregroundStyle(palette.inkDarkMuted)
                }
            }
            ForEach(item.points.indices, id: \.self) { index in
                Text("• " + item.points[index]).murmurText(.body).foregroundStyle(palette.inkDark)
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
        NoteSection("This version") {
            LabeledContent {
                Text(note.model).murmurText(.body).foregroundStyle(palette.inkDarkMuted)
            } label: {
                Text("Generated by").murmurText(.body).foregroundStyle(palette.inkDark)
            }
            LabeledContent {
                Text(note.generatedAt.formatted(date: .abbreviated, time: .shortened))
                    .murmurText(.body)
                    .foregroundStyle(palette.inkDarkMuted)
            } label: {
                Text("Generated").murmurText(.body).foregroundStyle(palette.inkDark)
            }

            if detail.notes.count > 1 {
                Text("\(detail.notes.count) versions kept. This is the newest.")
                    .murmurText(.captionMuted).foregroundStyle(palette.inkDarkMuted)
            }

            if let blocked = blockedNote(for: detail) {
                // The capture is `generating` and the queue cannot move it. Said instead of "a
                // new version is being generated", which is technically true of the row in the
                // database and entirely misleading about what is going to happen.
                Label(blocked, systemImage: "exclamationmark.triangle")
                    .murmurText(.captionMuted).foregroundStyle(palette.attention)
            } else if isGenerating(detail) {
                Text("A new version is being generated. These notes stay until it arrives.")
                    .murmurText(.captionMuted).foregroundStyle(palette.inkDarkMuted)
            }

            // The entire visible difference between "you never pressed the button" and "you
            // pressed it, three attempts failed over three and a half minutes and the job was
            // abandoned". Everything else on this screen — the notes, the model, the timestamp,
            // the capture's status — is identical in both cases, which is exactly why a failed
            // regeneration used to be invisible.
            if let failure = detail.noteFailure {
                Label(failure, systemImage: "exclamationmark.triangle")
                    .murmurText(.captionMuted).foregroundStyle(palette.attention)
            }

            Button(isRegenerating ? "Requesting…" : "Regenerate on a better model") {
                Task { await regenerate() }
            }
            .murmurText(.row)
            // Disabled while a generation is in flight, because there is nothing for it to do:
            // the server leaves an unfinished job alone rather than restarting it, so the
            // button's only possible effect would be to say "already running".
            .disabled(isRegenerating || isGenerating(detail))

            // Said plainly because otherwise the button reads as destructive. It is not: the
            // regeneration runs on a different, stronger model and is stored as an additional
            // version, so the worst case is two sets of notes rather than a good set overwritten
            // by a worse one. That is the whole reason notes are versioned.
            Text(regenerationNotice ?? regenerateCaption(for: detail))
                .murmurText(.captionMuted).foregroundStyle(palette.inkDarkMuted)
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
                    NoteSection("Bookmarks") {
                        ForEach(detail.bookmarks.indices, id: \.self) { index in
                            let mark = detail.bookmarks[index]
                            HStack {
                                Text(timeText(mark.atMs))
                                    .murmurText(.captionMutedTabular)
                                    .foregroundStyle(palette.inkDarkMuted)
                                    .frame(width: 52, alignment: .leading)
                                Text(mark.label ?? "Bookmark")
                                    .murmurText(.body).foregroundStyle(palette.inkDark)
                            }
                        }
                    }
                }
                NoteSection("Transcript") {
                    // Segment by segment rather than one wall of text, so a 90-minute lecture
                    // stays navigable and the timeline is visible.
                    ForEach(transcript.segments.indices, id: \.self) { index in
                        let segment = transcript.segments[index]
                        VStack(alignment: .leading, spacing: 4) {
                            Text(timeText(segment.startMs))
                                .murmurText(.captionMutedTabular)
                                .foregroundStyle(palette.inkDarkMuted)
                            Text(segment.text).murmurText(.body).foregroundStyle(palette.inkDark)
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
            .noteListChrome(palette)
        } else {
            ContentUnavailableView(
                "No transcript",
                systemImage: "text.alignleft",
                description: Text("This recording has not finished syncing.")
            )
        }
    }

    // MARK: - Renaming, filing and deleting

    /// Everything that changes or destroys this recording, behind one button.
    ///
    /// Behind a menu rather than on the bar, and that placement is the point for the last item:
    /// a destructive action with no undo should take two deliberate taps and a confirmation, not
    /// sit one mis-tap away from the refresh button somebody is pressing repeatedly while they
    /// wait for notes.
    private var editMenu: some View {
        Menu {
            Button {
                renamedTitle = detail?.title ?? summary.title
                isRenaming = true
            } label: {
                Label("Rename", systemImage: "pencil")
            }

            Menu {
                if folders.isEmpty {
                    Text("No folders yet")
                }
                ForEach(folders) { folder in
                    Button {
                        Task { await file(into: folder.id) }
                    } label: {
                        if folder.id == detail?.folderId {
                            Label(folder.name, systemImage: "checkmark")
                        } else {
                            Text(folder.name)
                        }
                    }
                }
                if detail?.folderId != nil {
                    Divider()
                    Button {
                        Task { await file(into: nil) }
                    } label: {
                        Label("Remove from folder", systemImage: "folder.badge.minus")
                    }
                }
            } label: {
                Label("Move to folder", systemImage: "folder")
            }

            Button {
                isExportingToDrive = true
            } label: {
                Label(DriveExportText.exportToDriveMenuItem, systemImage: "square.and.arrow.up")
            }

            Divider()

            Button(role: .destructive) {
                isConfirmingDelete = true
            } label: {
                Label("Delete recording", systemImage: "trash")
            }
        } label: {
            Image(systemName: "ellipsis.circle")
        }
    }

    /// What is lost, named, before anything is lost.
    ///
    /// The same promise the library's dialog makes, and it has to be the same because it is the
    /// same delete. Said in terms of what this screen is showing: the reader is looking at the
    /// notes and the transcript, and both are about to go.
    private var deletionWarning: String {
        let versions = detail?.notes.count ?? 0
        let notes: String
        switch versions {
        case 0: notes = "any notes it would have had"
        case 1: notes = "its notes"
        default: notes = "all \(versions) versions of its notes"
        }
        return """
        Its transcript, its bookmarks and \(notes) are deleted with it, \
        on the server and on this phone. Nothing brings this one back.
        """
    }

    private func makeClient() -> MurmurAPIClient? {
        guard let key = DeviceEnrolment.deviceKey else { return nil }
        return MurmurAPIClient(baseURL: DeviceEnrolment.baseURL, deviceKey: key)
    }

    // MARK: - Google Drive

    /// "In Drive: Maths · Open", under the title. One "Open" for one destination; a menu of them
    /// when the lecture is in several folders, because each is its own Doc.
    @ViewBuilder
    private var driveLine: some View {
        if let line = DriveExportText.inDriveLine(folderNames: driveLocations.map(\.folderName)) {
            HStack(spacing: 8) {
                Image(systemName: "externaldrive")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(palette.inkDarkMuted)
                    .accessibilityHidden(true)
                Text(line)
                    .murmurText(.captionMuted)
                    .foregroundStyle(palette.inkDarkMuted)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                if driveLocations.count == 1, let only = driveLocations.first {
                    Link(DriveExportText.open, destination: only.docUrl)
                        .murmurText(.caption)
                        .frame(minWidth: 44, minHeight: 44)
                } else {
                    Menu {
                        ForEach(driveLocations.indices, id: \.self) { index in
                            let location = driveLocations[index]
                            Link(
                                location.folderName ?? DriveExportText.openInDrive,
                                destination: location.docUrl
                            )
                        }
                    } label: {
                        Text(DriveExportText.open)
                            .murmurText(.caption)
                            .frame(minWidth: 44, minHeight: 44)
                    }
                }
            }
            .padding(.horizontal)
            .accessibilityElement(children: .contain)
        }
    }

    /// Quiet on failure: a server without Drive export, or a lecture never exported, has no line.
    private func loadDriveLocations() async {
        guard let api = DriveExportCenter.shared.api else { return }
        driveLocations = (try? await api.captureExports(captureId: summary.id)) ?? []
    }

    /// Folders are cheap to list and there are tens of them, so this is its own small fetch rather
    /// than something bolted onto `reload()` — a failure to load folders must not be able to stop
    /// the notes and the transcript from appearing.
    private func loadFolders() async {
        guard let client = makeClient() else { return }
        folders = (try? await client.listFolders()) ?? []
    }

    private func commitRename() async {
        guard let client = makeClient() else { return }
        do {
            // `.rename(to:)` and nothing hand-built: it is what guarantees the request carries no
            // `folderId` key at all, and a rename that sent `folderId: null` would take this
            // recording out of its folder with nothing on screen to say so.
            try await client.updateCapture(id: summary.id, CaptureUpdate.rename(to: renamedTitle))
            // The library is a different screen with its own copy of this row.
            await SyncActivity.shared.publish(.capturesChanged)
            // And this screen's own copy, which is what the navigation title reads.
            await reload()
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func file(into folderId: String?) async {
        guard let client = makeClient() else { return }
        do {
            try await client.updateCapture(id: summary.id, .file(into: folderId))
            await SyncActivity.shared.publish(.capturesChanged)
            await reload()
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// Delete the recording and leave, in that order.
    ///
    /// Dismissed only after the server confirms. Popping first would be the friendlier animation
    /// and a lie: a delete that failed would leave the user back in a library still listing a
    /// lecture they were told was gone, with no error anywhere because this screen no longer
    /// exists to show one.
    private func delete() async {
        guard let client = makeClient() else { return }
        do {
            try await client.deleteCapture(id: summary.id)
            // Published before dismissing, so the library has already been told to drop the row
            // by the time it comes back on screen.
            await SyncActivity.shared.publish(.capturesChanged)
            dismiss()
        } catch {
            self.error = error.localizedDescription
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
    let dot: Color

    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            configuration.icon.font(.system(size: 5)).foregroundStyle(dot)
            configuration.title
        }
    }
}

private extension View {
    /// The note screen's list: `paper` behind it instead of the system grouped grey, and hairlines
    /// from the light half of the palette.
    func noteListChrome(_ palette: MurmurPalette) -> some View {
        scrollContentBackground(.hidden)
            .background(palette.paper)
            .listRowSeparatorTint(palette.hairlineLight)
    }
}
