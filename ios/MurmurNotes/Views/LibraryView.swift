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

    /// Every folder the user has made, with its count. Re-read on every reload alongside the
    /// captures, because the count is what the warning before deleting a folder is built on and a
    /// stale one would promise the wrong thing.
    @State private var folders: [Folder] = []
    /// Which slice is on screen. Held as a `FolderFilter` rather than an optional id so that
    /// "everything" and "the unfiled ones" stay two different things all the way to the query —
    /// see the type.
    @State private var filter: FolderFilter = .all
    @State private var isManagingFolders = false

    /// The recording a confirmation is currently about. Optional-as-presentation: one piece of
    /// state says both whether to show the dialog and what it is about, so the two cannot
    /// disagree and name the wrong lecture in a sentence about deleting it.
    @State private var deleting: CaptureSummary?
    @State private var renaming: CaptureSummary?
    @State private var renamedTitle = ""
    @State private var discarding: QueuedCapture?

    /// Split into a screen and a stack of presentations, and not for tidiness: as one chain this
    /// exceeded the Swift type checker's budget outright — "unable to type-check this expression
    /// in reasonable time" — which is what a SwiftUI `body` does when it grows an alert too many.
    /// The pieces are small enough to check individually, and each one is a thing with a name.
    var body: some View {
        NavigationStack {
            screen
        }
        .fullScreenCover(isPresented: $isRecording) {
            RecordingView(recorder: recorder) { finishRecording() }
        }
        .sheet(isPresented: $isManagingFolders) {
            FolderManagerView(folders: folders)
        }
        .modifier(RenameAlert(
            capture: $renaming, title: $renamedTitle, commit: { await commitRename() }
        ))
        .modifier(DeleteCaptureDialog(capture: $deleting, confirm: delete))
        .modifier(DiscardWaitingDialog(item: $discarding, confirm: discard))
        .alert("Something went wrong", isPresented: .constant(error != nil)) {
            Button("OK") { error = nil }
        } message: {
            Text(error ?? "")
        }
    }

    private var screen: some View {
        Group {
            if captures.isEmpty && waiting.isEmpty && hasLoadedOnce && !isLoading {
                emptyState
            } else {
                list
            }
        }
        .navigationTitle("Library")
        .toolbar {
            ToolbarItem(placement: .topBarLeading) { folderFilterMenu }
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
        //
        // Every mutation in this file publishes through the same broadcaster and lands here,
        // which is why none of them needs its own refresh path: a rename from the detail screen,
        // a folder deleted in the sheet and a capture that finished syncing in the background all
        // arrive as the same "look again". The loop stays impossible for the same reason as
        // before — `reload()` mutates nothing, so it publishes nothing.
        .task {
            for await _ in await SyncActivity.shared.events() {
                await reload()
            }
        }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active, hasLoadedOnce else { return }
            Task { await refresh() }
        }
        // Changing which folder is on screen is a different query, not a filter over what is
        // already loaded — the server pages the list, so filtering locally would show one
        // page's worth of a folder and call it the folder.
        .onChange(of: filter) { _, _ in
            Task { await reload() }
        }
    }

    // MARK: - Pieces

    private var list: some View {
        List {
            if !waiting.isEmpty {
                SwiftUI.Section {
                    ForEach(waiting, id: \.payload.clientId) { item in
                        WaitingRow(item: item)
                            // Not `onDelete`, here or anywhere below. `onDelete` gives a row
                            // swipe-all-the-way-to-destroy with no confirmation, which is the
                            // single easiest way to lose a lecture by accident.
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                Button(role: .destructive) { discarding = item } label: {
                                    Label("Discard", systemImage: "trash")
                                }
                            }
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
                    CaptureRow(
                        capture: capture,
                        queueAlert: queueAlert,
                        // Only worth saying when the list is not already one folder's worth.
                        folderName: filter.folderId == nil ? folderName(capture.folderId) : nil
                    )
                }
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    // Rename first, so the button a short swipe puts under the thumb is the one
                    // that cannot lose anything. Delete is further in and, with the full swipe
                    // turned off, can only be reached deliberately — and then still asks.
                    Button { beginRename(capture) } label: {
                        Label("Rename", systemImage: "pencil")
                    }
                    .tint(.blue)

                    Button(role: .destructive) { deleting = capture } label: {
                        Label("Delete", systemImage: "trash")
                    }
                }
                .contextMenu {
                    Button { beginRename(capture) } label: {
                        Label("Rename", systemImage: "pencil")
                    }
                    filingMenu(for: capture.folderId) { folderId in
                        Task { await file(capture, into: folderId) }
                    }
                    Divider()
                    Button(role: .destructive) { deleting = capture } label: {
                        Label("Delete", systemImage: "trash")
                    }
                }
            }
        }
        .listStyle(.plain)
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label(emptyStateTitle, systemImage: "waveform")
        } description: {
            Text(emptyStateMessage)
        }
    }

    private var emptyStateTitle: String {
        switch filter {
        case .all: return "No recordings yet"
        case .unfiled: return "Nothing unfiled"
        case .folder: return "This folder is empty"
        }
    }

    private var emptyStateMessage: String {
        switch filter {
        case .all:
            return "Recordings you make appear here once they have been transcribed and synced."
        case .unfiled:
            return "Every recording you have is in a folder. Switch to All recordings to see them."
        case .folder:
            // Said rather than left to be guessed, because an unknown folder id also answers with
            // an empty list — there is no way for the screen to tell the two apart, and "put
            // something in it" is true of both.
            return "Swipe a recording in All recordings and use Move to folder to file it here."
        }
    }

    /// Which slice of the library is on screen, and the way into folder management.
    private var folderFilterMenu: some View {
        Menu {
            Picker("Folder", selection: $filter) {
                Label("All recordings", systemImage: "tray.full").tag(FolderFilter.all)
                Label("Unfiled", systemImage: "tray").tag(FolderFilter.unfiled)
                ForEach(folders) { folder in
                    // The count is the server's, not a count of what is on screen: the list is
                    // paged, so counting rows would report a folder of 500 lectures as holding
                    // however many made this page.
                    Text("\(folder.name) (\(folder.captureCount))")
                        .tag(FolderFilter.folder(folder.id))
                }
            }

            Divider()

            Button { isManagingFolders = true } label: {
                Label("Edit folders…", systemImage: "folder.badge.gearshape")
            }
        } label: {
            Label(filterName, systemImage: "folder")
        }
    }

    private var filterName: String {
        switch filter {
        case .all: return "All"
        case .unfiled: return "Unfiled"
        case .folder(let id): return folderName(id) ?? "Folder"
        }
    }

    private func folderName(_ id: String?) -> String? {
        guard let id else { return nil }
        return folders.first { $0.id == id }?.name
    }

    /// The "move this into a folder" submenu, shared by the row's context menu and — through the
    /// same shape — the detail screen's.
    ///
    /// Takes the current folder and a callback rather than a capture, so the detail screen can
    /// reuse the identical wording without either screen knowing about the other's model.
    @ViewBuilder
    private func filingMenu(
        for currentFolderId: String?, file: @escaping (String?) -> Void
    ) -> some View {
        Menu {
            if folders.isEmpty {
                Text("No folders yet")
            }
            ForEach(folders) { folder in
                Button {
                    file(folder.id)
                } label: {
                    if folder.id == currentFolderId {
                        Label(folder.name, systemImage: "checkmark")
                    } else {
                        Text(folder.name)
                    }
                }
            }
            if currentFolderId != nil {
                Divider()
                Button {
                    file(nil)
                } label: {
                    Label("Remove from folder", systemImage: "folder.badge.minus")
                }
            }
            Divider()
            Button { isManagingFolders = true } label: {
                Label("New folder…", systemImage: "folder.badge.plus")
            }
        } label: {
            Label("Move to folder", systemImage: "folder")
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

        // A capture in the outbox is on this phone and the server has never heard of it, so it is
        // unfiled by definition. It belongs in All and in Unfiled, and in no folder's view — a
        // folder listing that quietly included it would be showing something the folder does not
        // contain and cannot be made to contain until it syncs.
        waiting = filter.folderId == nil ? await CaptureCoordinator.shared.pendingUploads() : []

        guard let client = makeClient() else { return }
        do {
            // Together, because the library is not correct with only one of them: the rows need
            // the folder list to name what they are filed in, and the filter menu needs it to
            // offer anywhere to go.
            async let fetchedFolders = client.listFolders()
            async let fetchedCaptures = client.listCaptures(in: filter)
            folders = try await fetchedFolders
            captures = try await fetchedCaptures

            // The selected folder can be deleted from the sheet, or from another device. Its
            // recordings were *not* deleted — they are unfiled now — so falling back to All shows
            // the user where everything went instead of an empty view of something gone.
            if let id = filter.folderId, !folders.contains(where: { $0.id == id }) {
                filter = .all
            }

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

    private func makeClient() -> MurmurAPIClient? {
        guard let key = DeviceEnrolment.deviceKey else { return nil }
        return MurmurAPIClient(baseURL: DeviceEnrolment.baseURL, deviceKey: key)
    }

    private func beginRename(_ capture: CaptureSummary) {
        renamedTitle = capture.title
        renaming = capture
    }

    /// Rename, having already refused a blank name in the alert.
    ///
    /// Refused again here, and the repetition is the point: the disabled Save button is a
    /// courtesy, `CaptureUpdate.rename(to:)` is the check, and the server is the authority. A
    /// whitespace-only title makes a row the user cannot tell from its neighbours or search for,
    /// and it is the case that actually happens — a name typed and then deleted, space left over.
    private func commitRename() async {
        guard let capture = renaming else { return }
        let wanted = renamedTitle
        renaming = nil

        guard let client = makeClient() else { return }
        do {
            // `.rename(to:)`, never a hand-built `CaptureUpdate`: it is what guarantees this
            // request carries no `folderId` key, and a rename that sent `folderId: null` would
            // unfile the recording it renamed with nothing on screen to say so.
            try await client.updateCapture(id: capture.id, CaptureUpdate.rename(to: wanted))
            await SyncActivity.shared.publish(.capturesChanged)
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func file(_ capture: CaptureSummary, into folderId: String?) async {
        guard let client = makeClient() else { return }
        do {
            try await client.updateCapture(id: capture.id, .file(into: folderId))
            await SyncActivity.shared.publish(.capturesChanged)
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func delete(_ capture: CaptureSummary) async {
        deleting = nil
        guard let client = makeClient() else { return }
        do {
            try await client.deleteCapture(id: capture.id)
            // Dropped locally as well as republished, so the row goes the instant the server
            // confirms rather than a network round trip later. The reload that the event
            // triggers is still the source of truth; this only stops the deleted lecture sitting
            // there looking alive while it happens.
            captures.removeAll { $0.id == capture.id }
            await SyncActivity.shared.publish(.capturesChanged)
        } catch {
            self.error = error.localizedDescription
            // A delete that failed may have failed because the row was already gone. Looking
            // again is how the list stops offering a recording that is not there.
            await reload()
        }
    }

    /// Throw away a recording that never reached the server.
    ///
    /// Not an API call at all — there is nothing on the server to delete. See
    /// `CaptureCoordinator.discardWaiting`, which removes both halves of what this phone holds.
    private func discard(_ item: QueuedCapture) async {
        discarding = nil
        await CaptureCoordinator.shared.discardWaiting(item.payload.clientId)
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

    /// Minute precision, so two lectures recorded in the same minute get the same name. That is
    /// survivable now in a way it was not before: the row can be renamed from the library or the
    /// detail screen, so a duplicate name is a thing the user can fix rather than live with.
    private func defaultTitle() -> String {
        "Lecture — " + Date().formatted(date: .abbreviated, time: .shortened)
    }
}

/// The rename alert, as a modifier so the two screens that offer renaming word it identically.
///
/// A `ViewModifier` rather than a shared function because `.alert` has to be attached to a view
/// and both call sites attach it to a different one.
private struct RenameAlert: ViewModifier {
    @Binding var capture: CaptureSummary?
    @Binding var title: String
    let commit: () async -> Void

    func body(content: Content) -> some View {
        content.alert(
            "Rename recording",
            isPresented: Binding(get: { capture != nil }, set: { if !$0 { capture = nil } })
        ) {
            TextField("Name", text: $title)
            Button("Cancel", role: .cancel) { capture = nil }
            Button("Save") { Task { await commit() } }
                // A courtesy, not the check — `CaptureUpdate.rename(to:)` refuses a blank name
                // whatever this button does, and the server refuses it after that.
                .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        } message: {
            Text("A blank name makes a row you cannot tell from its neighbours.")
        }
    }
}

/// The confirmation in front of the only irreversible thing this app can do.
///
/// One piece of state says both whether to ask and what to ask about, so the dialog cannot name
/// one lecture while deleting another. A `ViewModifier` for the same reason as `RenameAlert`: it
/// keeps `body` inside the type checker's budget, and it puts the wording in one place.
private struct DeleteCaptureDialog: ViewModifier {
    @Binding var capture: CaptureSummary?
    let confirm: (CaptureSummary) async -> Void

    func body(content: Content) -> some View {
        content.confirmationDialog(
            title,
            isPresented: Binding(get: { capture != nil }, set: { if !$0 { capture = nil } }),
            titleVisibility: .visible,
            presenting: capture
        ) { target in
            Button("Delete recording", role: .destructive) {
                Task { await confirm(target) }
            }
            // Named rather than "Cancel", because at the moment of reading it the question is
            // about the lecture, not about the dialog.
            Button("Keep it", role: .cancel) { capture = nil }
        } message: { target in
            Text(Self.warning(for: target))
        }
    }

    private var title: String {
        guard let capture else { return "Delete this recording?" }
        return "Delete “\(capture.title)”?"
    }

    /// What is lost, named, before anything is lost.
    ///
    /// **This is the only irreversible action in the app.** Everything else is additive — notes
    /// are versioned precisely so a bad regeneration can be compared against a good original
    /// rather than destroying it — so this is the one dialog that has to be read rather than
    /// dismissed. The backend has no soft delete and no undo, which is why the sentence promises
    /// neither.
    private static func warning(for capture: CaptureSummary) -> String {
        let notes = capture.hasNotes
            ? "every version of its notes"
            : "any notes it would have had"
        return """
        Its transcript, its bookmarks and \(notes) are deleted with it, \
        on the server and on this phone. Nothing brings this one back.
        """
    }
}

/// The confirmation in front of throwing away a recording that never reached the server.
///
/// A separate dialog from `DeleteCaptureDialog` because a different thing is true of it, and the
/// difference is the whole reason to say anything: there is no copy on the server to fall back on.
private struct DiscardWaitingDialog: ViewModifier {
    @Binding var item: QueuedCapture?
    let confirm: (QueuedCapture) async -> Void

    func body(content: Content) -> some View {
        content.confirmationDialog(
            title,
            isPresented: Binding(get: { item != nil }, set: { if !$0 { item = nil } }),
            titleVisibility: .visible,
            presenting: item
        ) { target in
            Button("Discard recording", role: .destructive) {
                Task { await confirm(target) }
            }
            // "Keep trying" rather than "Keep it": the honest alternative to discarding a parked
            // upload is leaving it in the outbox to be retried.
            Button("Keep trying", role: .cancel) { item = nil }
        } message: { _ in
            Text("This one is only on this phone — it never finished uploading, so there is no copy on the server. Its transcript and its audio are deleted. Nothing brings it back.")
        }
    }

    private var title: String {
        guard let item else { return "Discard this recording?" }
        return "Discard “\(item.payload.title)”?"
    }
}

/// Making, renaming and deleting folders.
///
/// Its own screen rather than more swipe actions in the library, because a folder is a thing the
/// user made rather than a thing the app found, and because deleting one needs room for a sentence
/// explaining that the recordings inside it are kept.
private struct FolderManagerView: View {
    /// A snapshot, refreshed by the library through `SyncActivity` rather than re-fetched here.
    ///
    /// Passed by value and the parent owns the truth: every mutation below publishes
    /// `.capturesChanged`, the library reloads, and this sheet is rebuilt with the new list. One
    /// fetch path, the same one the rest of the app uses, rather than a second copy of the folder
    /// list that can disagree with the menu behind this sheet.
    let folders: [Folder]

    @Environment(\.dismiss) private var dismiss

    @State private var newName = ""
    @State private var renaming: Folder?
    @State private var renamedName = ""
    @State private var deleting: Folder?
    @State private var notice: String?
    @State private var error: String?
    @State private var isWorking = false

    var body: some View {
        NavigationStack {
            List {
                SwiftUI.Section {
                    HStack {
                        TextField("New folder", text: $newName)
                            .submitLabel(.done)
                            .onSubmit { Task { await create() } }
                        Button("Add") { Task { await create() } }
                            .disabled(isBlank(newName) || isWorking)
                    }
                } footer: {
                    // Said out loud because the server allows it deliberately and a user who
                    // expected a merge should find out here rather than by ending up with two
                    // "Week 3"s and no idea which one the next recording went into.
                    Text("Two folders may share a name. They stay separate folders.")
                }

                SwiftUI.Section {
                    if folders.isEmpty {
                        Text("No folders yet.").foregroundStyle(.secondary)
                    }
                    ForEach(folders) { folder in
                        HStack {
                            Text(folder.name)
                            Spacer(minLength: 8)
                            Text(Self.countText(folder.captureCount))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button { beginRename(folder) } label: {
                                Label("Rename", systemImage: "pencil")
                            }
                            .tint(.blue)

                            Button(role: .destructive) { deleting = folder } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }
                    }
                } header: {
                    Text("Folders")
                } footer: {
                    Text(notice ?? "Deleting a folder keeps the recordings in it. They move to Unfiled.")
                }
            }
            .navigationTitle("Folders")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
            .alert(
                "Rename folder",
                isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })
            ) {
                TextField("Name", text: $renamedName)
                Button("Cancel", role: .cancel) { renaming = nil }
                Button("Save") { Task { await commitRename() } }
                    .disabled(isBlank(renamedName))
            } message: {
                // Worth saying: a folder rename looks like it might rewrite everything inside it,
                // and it does not — the name lives on the folder row alone.
                Text("The recordings in it are not changed.")
            }
            .confirmationDialog(
                deleting.map { "Delete “\($0.name)”?" } ?? "Delete this folder?",
                isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                titleVisibility: .visible,
                presenting: deleting
            ) { folder in
                Button("Delete folder", role: .destructive) {
                    Task { await remove(folder) }
                }
                Button("Keep it", role: .cancel) { deleting = nil }
            } message: { folder in
                Text(Self.folderDeletionWarning(for: folder))
            }
            .alert("Something went wrong", isPresented: .constant(error != nil)) {
                Button("OK") { error = nil }
            } message: {
                Text(error ?? "")
            }
        }
    }

    // MARK: - Wording

    private static func countText(_ count: Int) -> String {
        count == 1 ? "1 recording" : "\(count) recordings"
    }

    /// What deleting this folder will do, said **before** it happens.
    ///
    /// Built on `captureCount` from `GET /api/folders` rather than on the `unfiled` count the
    /// delete comes back with, because a warning that arrives with the result is not a warning.
    /// The emphasis is on what survives: a cascade here would take a term of lectures with their
    /// transcripts and notes, the schema deliberately does not do that, and the one thing the user
    /// needs to know is that this is tidying rather than a statement about the recordings.
    private static func folderDeletionWarning(for folder: Folder) -> String {
        switch folder.captureCount {
        case 0:
            return "This folder is empty, so nothing else changes."
        case 1:
            return "The recording in it is kept — it moves to Unfiled. Only the folder is deleted."
        default:
            return "The \(folder.captureCount) recordings in it are kept — they move to Unfiled. Only the folder is deleted."
        }
    }

    // MARK: - Actions

    private func isBlank(_ text: String) -> Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func makeClient() -> MurmurAPIClient? {
        guard let key = DeviceEnrolment.deviceKey else { return nil }
        return MurmurAPIClient(baseURL: DeviceEnrolment.baseURL, deviceKey: key)
    }

    private func create() async {
        guard !isBlank(newName), !isWorking, let client = makeClient() else { return }
        isWorking = true
        defer { isWorking = false }

        do {
            let folder = try await client.createFolder(name: newName)
            newName = ""
            notice = "Made “\(folder.name)”. Move recordings into it from the library."
            await SyncActivity.shared.publish(.capturesChanged)
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func beginRename(_ folder: Folder) {
        renamedName = folder.name
        renaming = folder
    }

    private func commitRename() async {
        guard let folder = renaming else { return }
        let wanted = renamedName
        renaming = nil

        guard let client = makeClient() else { return }
        do {
            _ = try await client.renameFolder(id: folder.id, name: wanted)
            notice = nil
            await SyncActivity.shared.publish(.capturesChanged)
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func remove(_ folder: Folder) async {
        deleting = nil
        guard let client = makeClient() else { return }
        do {
            let result = try await client.deleteFolder(id: folder.id)
            // Says where they went, not how many were destroyed. The count comes from the server
            // so it is the number that actually moved, and it confirms the promise the dialog
            // made a moment ago rather than restating it.
            notice = result.unfiled == 0
                ? "Deleted “\(folder.name)”."
                : "Deleted “\(folder.name)”. \(Self.countText(result.unfiled)) moved to Unfiled."
            await SyncActivity.shared.publish(.capturesChanged)
        } catch {
            self.error = error.localizedDescription
        }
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
    /// Which folder this is filed in, when the list is not already one folder's worth. Nil both
    /// for an unfiled recording and for a list that is showing a single folder, where repeating
    /// the folder's name on every row says nothing.
    let folderName: String?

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
                if let folderName {
                    Text("·")
                    Label(folderName, systemImage: "folder").labelStyle(.titleAndIcon)
                }
                if let note = statusNote {
                    Text("·")
                    Text(note)
                }
            }
            .font(.caption)
            .lineLimit(1)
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
