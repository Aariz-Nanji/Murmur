import SwiftUI
import MurmurKit

struct LibraryView: View {
    /// Foregrounding is one of the two automatic re-entry points into background work — the
    /// other is `refresh()` itself. Without it, a nudge loop that hit its iteration or time
    /// bound while the user was elsewhere left the rest of a lecture unpushed until something
    /// was tapped, and an outbox item that failed its one attempt waited indefinitely.
    @Environment(\.scenePhase) private var scenePhase

    /// Every colour, radius and gutter on this screen. Read once here and passed down through the
    /// environment rather than named at each call site — see `MurmurTheme`.
    @Environment(\.murmurTheme) private var theme
    /// Read so the grid can drop to one column at accessibility sizes. A `@State` mirror of this
    /// would be a second source of truth for something the system already owns.
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @State private var recorder = AudioRecorderService()
    @State private var isRecording = false
    @State private var error: String?
    /// Non-nil while a finished recording is being transcribed. Design §4 requires progress be
    /// shown: transcription of a 90-minute lecture takes a couple of minutes even at ~50× real
    /// time, and a Stop button that appears to do nothing for that long reads as a crash.
    @State private var transcribingProgress: Double?

    /// Both halves of what the list shows, as one value — the recordings the server has and the
    /// ones still waiting on this phone.
    ///
    /// One value and not two arrays, and every change to it goes through `show(_:)`. See
    /// `LibraryContents`: a `List` is a `UICollectionView`, changing its rows twice inside one
    /// row-removal animation aborts the process, and holding the two halves apart made that
    /// happen on an ordinary reload as well as on delete.
    @State private var contents = LibraryContents()
    @State private var isLoading = false
    /// Distinguishes "we have not looked yet" from "we looked and there is nothing", so a fresh
    /// launch does not flash an empty-library message before the first request returns.
    @State private var hasLoadedOnce = false

    /// What the recording in flight is called and where it goes, decided before the microphone
    /// opened and carried until the transcript is queued. See `CapturePlan` — both halves used to
    /// be worked out at Stop, and the title one was wrong because of it.
    @State private var plan: CapturePlan?
    /// Whether the name field is on screen **over a recording that is already running**. It never
    /// gates the microphone; see `startRecording`.
    @State private var isNamingRecording = false
    @State private var proposedName = ""

    @State private var isShowingSettings = false

    /// Where a tapped quick action waits. A plain `let` and not `@State`: it is a singleton with
    /// a process lifetime, and reading its `pending` inside `body` is what registers the
    /// observation.
    private let shortcuts = ShortcutInbox.shared

    /// Every folder the user has made, with its count. Re-read on every reload alongside the
    /// captures, because the count is what the warning before deleting a folder is built on and a
    /// stale one would promise the wrong thing.
    ///
    /// Also what the home screen's long-press menu is drawn from — see the `onChange` below,
    /// which is the one place the two are kept in step.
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
    /// The recording the move-to-folder sheet is currently about, in the same
    /// optional-as-presentation shape as the three above: one piece of state says both whether to
    /// show the sheet and what it is about, so it cannot offer to move one lecture while naming
    /// another.
    @State private var moving: CaptureSummary?
    /// Set by the move sheet's "New folder…" row, acted on once that sheet has actually gone. See
    /// the `onDismiss` on its presentation.
    @State private var wantsNewFolder = false

    /// Split into a screen and a stack of presentations, and not for tidiness: as one chain this
    /// exceeded the Swift type checker's budget outright — "unable to type-check this expression
    /// in reasonable time" — which is what a SwiftUI `body` does when it grows an alert too many.
    /// The pieces are small enough to check individually, and each one is a thing with a name.
    var body: some View {
        NavigationStack {
            screen
        }
        // **The one place the app's look is chosen.** A second theme ships by handing a different
        // `MurmurPalette` to this line; no view below it is edited, because no view below it names
        // a colour. See `MurmurTheme`.
        .environment(\.murmurTheme, .warmDark)
        .fullScreenCover(isPresented: $isRecording) {
            RecordingView(
                recorder: recorder,
                onStop: { finishRecording() },
                // Puts the screen away and leaves the microphone open. Safe only because
                // `floatingControls` replaces the record button with a way back in while
                // `recorder.isCapturing` — see there.
                onMinimise: { isRecording = false },
                folderName: folderName(recordingFolderId),
                folderTint: FolderTint.forFolder(id: recordingFolderId),
                isNaming: $isNamingRecording,
                proposedName: $proposedName,
                onName: { name in applyName(name) }
            )
        }
        // `onDismiss` rather than opening the folder manager from inside the sheet's own callback.
        //
        // Dismissing one sheet and presenting another in the same turn is the case SwiftUI
        // reliably drops on the floor: the first is still animating out when the second is asked
        // for, and the second simply never appears — so "New folder…" would look like a dead
        // button, intermittently. `onDismiss` fires once the first sheet is actually gone, which
        // makes the second an ordinary presentation rather than a race. A flag and a real callback
        // rather than a timed hop, because a `Task.sleep` long enough to be safe is also long
        // enough to feel broken, and one short enough to feel right is not safe.
        .sheet(item: $moving, onDismiss: {
            guard wantsNewFolder else { return }
            wantsNewFolder = false
            isManagingFolders = true
        }) { capture in
            MoveToFolderSheet(
                captureTitle: capture.title,
                currentFolderId: capture.folderId,
                folders: folders,
                onPick: { filing in
                    Task { await file(capture, as: filing) }
                },
                onNewFolder: { wantsNewFolder = true }
            )
        }
        .sheet(isPresented: $isManagingFolders) {
            FolderManagerView(folders: folders)
        }
        .sheet(isPresented: $isShowingSettings) {
            SettingsView()
        }
        .modifier(RenameAlert(
            capture: $renaming, title: $renamedTitle, commit: { await commitRename() }
        ))
        .modifier(DeleteCaptureDialog(capture: $deleting, confirm: delete))
        .modifier(DiscardWaitingDialog(item: $discarding, confirm: discard))
        // A real binding, not `.constant`. Every other presentation in this file already uses
        // this shape and this one was the exception: a constant binding throws away the `false`
        // SwiftUI writes when an alert goes away, so the only thing that could clear `error` was
        // the OK button. Dismissed any other way — and an alert can be replaced by a sheet, torn
        // down by a scene change, or interrupted by a system alert — `error` stayed set, the
        // condition stayed true, and the alert came straight back. A second failure arriving
        // while the first was on screen was swallowed for the same reason: `isPresented` never
        // went false, so nothing re-presented, and the user was left reading the older message.
        //
        // Not the crash. The stack is a `UICollectionView` batch-update abort with no alert in
        // it, and this is a stuck dialog rather than a dead process. A real defect, found
        // alongside, fixed on its own merits.
        .alert(
            "Something went wrong",
            isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })
        ) {
            Button("OK") { error = nil }
        } message: {
            Text(error ?? "")
        }
    }

    private var screen: some View {
        ZStack {
            FrostedBackdrop()

            scrollingLibrary

            // The fade and the record button, over the scroll and outside it. Both are pinned to
            // the screen rather than to the content, which is the only way the button stays under
            // the thumb through a long list.
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                BottomFade()
            }
            .ignoresSafeArea(edges: .bottom)
            .allowsHitTesting(false)

            floatingControls
        }
        // Over everything, cards and record button included. Grain *behind* the cards would make
        // textured wallpaper with clean rectangles on it; over them it is one frosted surface.
        .frostedGrain()
        // The screen draws its own header, so the system bar would be a second, empty one above
        // it. Only the library's — the detail screen pushed from here keeps its back button.
        .toolbar(.hidden, for: .navigationBar)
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
        // A quick action tapped while the app was in the background: the intent arrives while
        // this view is already on screen, so only a change can carry it.
        .onChange(of: shortcuts.pending) { _, intent in
            guard intent != nil else { return }
            handleShortcut()
        }
        // The other arrival: a cold launch, where the scene delegate posted the intent before
        // this view existed and there is no change to observe — the value was already there.
        // Both are wired because neither alone covers both launches, and having only one is the
        // usual way this feature ships half-working.
        .task { handleShortcut() }
        // One place, rather than a call beside each of the three assignments to `folders`. The
        // home-screen menu has to agree with the folder list, and the way to guarantee that is to
        // hang it off the list changing rather than off each thing that changes it — a fourth
        // assignment added later would otherwise leave a deleted folder on the icon.
        .onChange(of: folders) { _, current in
            QuickActions.publish(folders: current)
        }
    }

    // MARK: - Pieces

    /// The whole scrolling screen: header, title, filter chips, then the recordings.
    ///
    /// A `ScrollView` and a `LazyVGrid`, not a `List`, and that is worth stating plainly because
    /// of what `LibraryContents` exists for. The `UICollectionView` batch-update abort that type
    /// was written against is unreachable from here — a `LazyVGrid` is not a `UICollectionView`
    /// and does not batch-update anything. **That is not licence to relax the invariant.** The
    /// grid is exactly the layout that tempts a second `@State` array (one for the big card, one
    /// for the rest), and two arrays written on either side of an `await` is how the rows came to
    /// be written twice in the first place. So the split is `contents.featured` and
    /// `contents.gridded` — computed off the one stored value, never stored — and `show(_:)` is
    /// still the only place the rows change.
    private var scrollingLibrary: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                header
                displayTitle
                chipRow

                if contents.isEmpty && hasLoadedOnce && !isLoading {
                    emptyState
                } else {
                    waitingSection
                    captureSection
                }

                // Room for the record button and the fade to sit over, so the last card is
                // reachable rather than permanently half-hidden.
                Color.clear.frame(height: theme.metrics.bottomFade + 20)
            }
        }
        .scrollIndicators(.hidden)
    }

    /// The overflow button. The design puts a search circle beside it; there is no search in the
    /// app, and a button that does nothing is worse than a gap, so the slot is left empty until
    /// there is something to put in it.
    private var header: some View {
        HStack(spacing: 12) {
            Spacer(minLength: 0)
            // Only once something has been shown. On a cold launch the whole screen is a spinner
            // already, and a second one in the corner reads as two things loading.
            if isLoading && hasLoadedOnce {
                ProgressView().tint(theme.palette.inkMuted)
            }
            overflowMenu
        }
        .padding(.horizontal, theme.metrics.gutter)
        .padding(.top, 18)
    }

    /// "Your Lectures", set as large as the design allows.
    ///
    /// The line break is written in rather than left to the layout, because the design's two lines
    /// are a composition — "Your" over "Lectures", centred, with the leading tight enough that
    /// they read as one block. Allowed to shrink as well as wrap: at `accessibility5` the style
    /// caps at 96pt and `minimumScaleFactor` takes it the rest of the way, so the title stays two
    /// lines and the chips below it stay on screen. Without both, 64pt scaled by the system is
    /// about 160pt and "Lectures" alone is wider than the phone.
    private var displayTitle: some View {
        Text("Your\nLectures")
            .murmurText(.display)
            .foregroundStyle(theme.palette.ink)
            .multilineTextAlignment(.center)
            .lineLimit(2)
            .minimumScaleFactor(0.5)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, theme.metrics.gutter)
            .padding(.top, 26)
            // One heading for the screen, so VoiceOver's rotor has something to land on now that
            // there is no navigation bar title.
            .accessibilityAddTraits(.isHeader)
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "waveform")
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(theme.palette.inkMuted)
                .padding(.bottom, 4)
            Text(emptyStateTitle)
                .murmurText(.title)
                .foregroundStyle(theme.palette.ink)
            Text(emptyStateMessage)
                .murmurText(.body)
                .foregroundStyle(theme.palette.inkMuted)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, theme.metrics.gutter + 8)
        .padding(.top, 56)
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
            //
            // Names the `⋯` rather than a swipe. The swipe went with the `List`; the sentence had
            // to go with it, or the empty state would be teaching a gesture the screen no longer
            // has.
            return "Tap ⋯ on a recording in All and use Move to folder to file it here."
        }
    }

    /// Which slice of the library is on screen.
    ///
    /// The toolbar's folder picker, turned into the thing the user actually looks at. A chip
    /// carries the folder's tint as a dot, which is what ties the filter to the colour of the
    /// cards it produces. A menu could never do that.
    ///
    /// ### There is no Unfiled chip, on request
    ///
    /// **Verified before removing it: nothing becomes unreachable.** "All" is `FolderFilter.all`,
    /// which leaves the `folderId` query parameter off entirely; the server documents the absent
    /// parameter as "every capture, filed or not" and implements it by applying no folder predicate
    /// to the query at all (`backend/src/api/captures.ts`, `'folderId' in options`). So an unfiled
    /// recording is in All, which is the view the app opens on. The chip was a shortcut to a subset
    /// of a list the user can already see, and it cost a permanent slot in a row that has to hold
    /// every folder they own.
    ///
    /// `FolderFilter.unfiled` itself is untouched, and deliberately: it is the only spelling of
    /// "the ones I have not put away yet", it is tested, and removing a chip is not a reason to
    /// remove a case from a model. The empty-state wording for it is likewise kept — unreachable
    /// from this row today, correct the moment anything offers the filter again.
    ///
    /// Scrolls horizontally and bleeds past the gutter on the right, so a row of five folders
    /// shows a cut-off chip rather than a neat edge: the cut edge is the only thing that says
    /// there is more to the side.
    private var chipRow: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 9) {
                FolderChip(title: "All", tint: nil, isActive: filter == .all) {
                    filter = .all
                }
                ForEach(folders) { folder in
                    FolderChip(
                        title: folder.name,
                        tint: FolderTint.forFolder(id: folder.id),
                        isActive: filter == .folder(folder.id)
                    ) {
                        filter = .folder(folder.id)
                    }
                }
                // The way into folder management, at the end of the row it is about. The old
                // "Edit folders…" lived under the picker this row replaced; it is also still in
                // the overflow and in every card's Move-to-folder submenu, because that is where
                // somebody who wants a *new* folder is standing when they want one.
                FolderChip(title: "Edit…", tint: nil, isActive: false) {
                    isManagingFolders = true
                }
                .accessibilityLabel("Edit folders")
            }
            .padding(.horizontal, theme.metrics.gutter)
        }
        .scrollIndicators(.hidden)
        .padding(.top, 28)
    }

    /// Recordings that are on this phone and have not reached the server.
    ///
    /// Above the library rather than below it, and labelled, because they are the only things on
    /// the screen that can still be lost — a phone that is wiped loses them and nothing else.
    @ViewBuilder
    private var waitingSection: some View {
        if !contents.waiting.isEmpty {
            VStack(alignment: .leading, spacing: theme.metrics.cardGap) {
                Text("WAITING TO UPLOAD")
                    .murmurText(.caption)
                    .foregroundStyle(theme.palette.inkMuted)

                ForEach(contents.waiting, id: \.payload.clientId) { item in
                    WaitingCard(item: item) { discarding = item }
                }

                if contents.waiting.contains(where: { $0.isParked }) {
                    Button("Try uploading again") {
                        Task { await retryUploads() }
                    }
                    .murmurText(.chip)
                    .foregroundStyle(theme.palette.accent)
                }

                Text("These are saved on this phone. They join the library once they reach the server.")
                    .murmurText(.microMuted)
                    .foregroundStyle(theme.palette.inkMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, theme.metrics.gutter)
            .padding(.top, 24)
        }
    }

    /// One full-width card for the newest recording, then everything else in two columns.
    ///
    /// `featured` and `gridded` are computed off `contents` — see `LibraryContents`. There is no
    /// second array here and there must never be one.
    @ViewBuilder
    private var captureSection: some View {
        // Read once per redraw rather than once per card: this registers an observation, and
        // doing it inside the loop would register one for every recording on screen.
        let queueNote = NoteQueueStatus.shared.alert?.rowNote

        VStack(spacing: theme.metrics.cardGap) {
            if let featured = contents.featured {
                card(for: featured, size: .full, queueNote: queueNote)
            }

            LazyVGrid(columns: gridColumns, spacing: theme.metrics.cardGap) {
                ForEach(contents.gridded) { capture in
                    card(for: capture, size: .grid, queueNote: queueNote)
                }
            }
        }
        .padding(.horizontal, theme.metrics.gutter)
        .padding(.top, 24)

        if isLoading && !hasLoadedOnce {
            ProgressView()
                .tint(theme.palette.inkMuted)
                .frame(maxWidth: .infinity)
                .padding(.top, 60)
        }
    }

    /// Two columns normally, one at accessibility text sizes.
    ///
    /// A half-width card at `accessibility3` fits about two words per line, so the grid stops
    /// being a grid and becomes two columns of hyphenated fragments. One column is the same
    /// information at a readable measure — and it is the size signal that gives way rather than
    /// the colour one, because colour costs no room.
    private var gridColumns: [GridItem] {
        let gap = theme.metrics.cardGap
        return dynamicTypeSize.isAccessibilitySize
            ? [GridItem(.flexible(), spacing: gap)]
            : [GridItem(.flexible(), spacing: gap), GridItem(.flexible(), spacing: gap)]
    }

    private func card(
        for capture: CaptureSummary, size: CaptureCardSize, queueNote: String?
    ) -> some View {
        CaptureCard(
            capture: capture,
            size: size,
            // Only worth saying when the library is not already one folder's worth.
            folderName: filter.folderId == nil ? folderName(capture.folderId) : nil,
            queueNote: queueNote,
            onRename: { beginRename(capture) },
            onMove: { moving = capture },
            onDelete: { deleting = capture }
        )
    }

    /// The library's overflow: Settings, and the second way into folder management.
    private var overflowMenu: some View {
        Menu {
            Button { isManagingFolders = true } label: {
                Label("Folders…", systemImage: "folder.badge.gearshape")
            }
            Button { isShowingSettings = true } label: {
                Label("Settings…", systemImage: "gearshape")
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 17, weight: .semibold))
                .rotationEffect(.degrees(90))
                .roundControl()
        }
        .accessibilityLabel("More")
    }

    private func folderName(_ id: String?) -> String? {
        guard let id else { return nil }
        return folders.first { $0.id == id }?.name
    }

    /// The record button, and the transcription progress that has to appear somewhere.
    ///
    /// Outside the scroll and pinned to the screen. The old full-width bar sat in a
    /// `safeAreaInset`, which reserved room for itself at the bottom of the list; a floating
    /// circle does not, which is why `scrollingLibrary` ends with a spacer the height of the fade.
    private var floatingControls: some View {
        VStack(alignment: .trailing, spacing: 12) {
            Spacer(minLength: 0)

            // Design §4: a stop button that appears to do nothing for two minutes reads as a
            // crash, so transcription progress has to be visible. It keeps the room it needs by
            // sitting above the button rather than over it.
            if let progress = transcribingProgress {
                transcribingPill(progress)
            }

            // **The other half of the recording screen's minimise button.**
            //
            // That chevron dismisses the full-screen cover and leaves the microphone open, which is
            // only safe because of this: while a lecture is live there is no record button, there
            // is a way back to it. Without this branch, minimising would strand a running recording
            // behind a Record button that would open a second microphone over the top of the first
            // — and the first is the one that would be lost.
            //
            // Keyed on `recorder.isCapturing` rather than on `isRecording`, because `isRecording`
            // is now "is the screen up?" and the two part company the moment the chevron is
            // tapped. See `RecordingSession.isLive`.
            if recorder.isCapturing {
                ReturnToRecordingButton(isPaused: recorder.isPaused) {
                    isRecording = true
                }
            } else {
                RecordButton(
                    // The wording the old bar carried, kept as the accessibility label. A circle
                    // with a microphone in it cannot say "Record into Physics" out loud, but
                    // VoiceOver can, and for everyone else the chip row already says which folder
                    // is on screen — the active chip is the one filled in accent.
                    title: recordButtonTitle,
                    isDisabled: transcribingProgress != nil
                ) {
                    startRecording()
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.horizontal, theme.metrics.gutter)
        .padding(.bottom, 8)
    }

    private func transcribingPill(_ progress: Double) -> some View {
        HStack(spacing: 10) {
            ProgressView(value: progress)
                .progressViewStyle(.linear)
                .tint(theme.palette.accent)
                .frame(width: 90)
            Text("Transcribing… \(Int(progress * 100))%")
                .murmurText(.captionMuted)
                .foregroundStyle(theme.palette.ink)
                .lineLimit(1)
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 16)
        .background(theme.palette.groundRaised, in: Capsule())
        .overlay(Capsule().strokeBorder(theme.palette.hairline, lineWidth: 1))
    }

    /// Falls back to the plain wording when the filter names a folder whose name has not loaded
    /// yet — "Record into Folder" would be worse than saying nothing about it.
    private var recordButtonTitle: String {
        guard let name = folderName(filter.folderId) else { return "Record a lecture" }
        return "Record into \(name)"
    }

    /// Which folder the recording in flight is going into, for the chip on the recording screen.
    ///
    /// Read off the live `CapturePlan` rather than off `filter`, and the difference is the whole
    /// reason `CapturePlan` exists. The filter can be changed while a recording is minimised, and a
    /// quick action can start a recording into a folder the library is not showing — in both cases
    /// `filter.folderId` is a different folder from the one the audio is actually going to, and the
    /// chip would be confidently wrong.
    ///
    /// Reads the three-case `Filing` rather than an optional, so `.unchanged` ("started from the
    /// library at large") and `.unfiled` stay distinguishable. Neither names a folder, so both
    /// answer nil — but they answer nil for stated reasons rather than by an `Optional` having
    /// flattened them together somewhere upstream.
    private var recordingFolderId: String? {
        switch plan?.filing {
        case .folder(let id): return id
        case .unfiled, .unchanged, nil: return nil
        }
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
        //
        // Read into a local and held, rather than assigned to state here. This used to be an
        // assignment, and it was the half of the delete crash that fired every single time: a
        // reload triggered while a row-removal animation was still running changed the rows once
        // here and again, a network round trip later, when the captures came back. One reload,
        // one change to the rows — see `show(_:)`.
        let pending = filter.folderId == nil ? await CaptureCoordinator.shared.pendingUploads() : []

        guard let client = makeClient() else {
            show(LibraryContents(waiting: pending, captures: contents.captures))
            return
        }
        do {
            // Together, because the library is not correct with only one of them: the rows need
            // the folder list to name what they are filed in, and the filter menu needs it to
            // offer anywhere to go.
            async let fetchedFolders = client.listFolders()
            async let fetchedCaptures = client.listCaptures(in: filter)
            let (loadedFolders, loadedCaptures) = try await (fetchedFolders, fetchedCaptures)

            // The selected folder can be deleted from the sheet, or from another device. Its
            // recordings were *not* deleted — they are unfiled now — so falling back to All shows
            // the user where everything went instead of an empty view of something gone.
            //
            // The fallback returns without touching the rows, and that early exit is the point:
            // changing `filter` re-enters this function through `onChange`, so putting the dead
            // folder's listing on screen first would change the rows twice for one event. The
            // reload the filter change starts is the one that writes them.
            if let id = filter.folderId, !loadedFolders.contains(where: { $0.id == id }) {
                folders = loadedFolders
                filter = .all
                return
            }

            // Both assignments, with no `await` between them, so SwiftUI sees one transaction.
            // `folders` changes no row identities — it only renames the label a row already has —
            // but keeping it in the same turn as the rows means there is one redraw rather than
            // two, and no window between them where a row names a folder the list no longer has.
            folders = loadedFolders
            show(LibraryContents(waiting: pending, captures: loadedCaptures))

            // A capture still `generating` means the server has queued work it has not finished,
            // and nothing on the server side is scheduled to finish it — so this is the moment
            // to push the queue. Matched positively rather than by exclusion: the server owns
            // this vocabulary, and a status this build has never heard of should not start a
            // loop that spends money.
            if pushingQueue, loadedCaptures.contains(where: { $0.status == "generating" }) {
                NoteQueueNudger.shared.nudge()
            }
        } catch {
            // Deliberately keeps the captures already on screen: a failed refresh should leave
            // what the user was reading rather than blanking a library. The outbox was read
            // locally and did not fail, so that half is still worth showing.
            show(LibraryContents(waiting: pending, captures: contents.captures))
            self.error = error.localizedDescription
        }
    }

    /// Re-read the folder list, and nothing else.
    ///
    /// The follow-up for an action that has already put the rows right itself — see
    /// `LibraryAction`. It exists because deleting a recording changes a folder's `captureCount`
    /// and nothing else on this screen, and the phone cannot work that count out for itself: the
    /// list is paged and the count is not.
    ///
    /// Writes `folders` and never `contents`, which is what makes it safe to call in the moments
    /// after a row has been removed. A folder's name and count appear in the filter menu and, at
    /// most, in the label on a row that already exists; neither adds or removes a row, so neither
    /// can collide with the removal animation still running.
    ///
    /// A failure keeps the folders already loaded rather than emptying them. An empty folder list
    /// would take away the filter menu's contents and the "Move to folder" submenu over a network
    /// blip, which is a bigger lie than a count that is one out.
    private func reloadFolders() async {
        guard let client = makeClient() else { return }
        folders = (try? await client.listFolders()) ?? folders
    }

    /// Put new contents on screen — **the only place the rows change.**
    ///
    /// Everything that lists a recording goes through here, so "how many times does one user
    /// action change the rows?" is answered by counting calls to this function on the path rather
    /// than by auditing assignments scattered across the file. The answer has to be one; see
    /// `LibraryContents` for what happens when it is two.
    ///
    /// The equality check is not an optimisation. `@State` has a non-mutating setter, so
    /// assigning a value identical to the one already there still marks the view dirty and still
    /// sends `List` through a batch update — which is exactly the thing that must not happen
    /// while an animation is in flight. A reload that found nothing new should be invisible.
    private func show(_ next: LibraryContents) {
        guard next != contents else { return }
        contents = next
    }

    /// Bring the screen back into agreement with the server after a change it made itself.
    ///
    /// One place, driven by the table in `LibraryAction`, so the dangerous combination — putting
    /// the rows right locally *and* asking for them to be re-read — cannot be assembled by
    /// accident at a call site. That combination is what crashed the app.
    private func settle(after action: LibraryAction) async {
        if action.refresh.rows {
            // Through the broadcaster rather than by calling `reload()` here, so that anything
            // else listening learns at the same moment. The subscriber below turns it into
            // exactly one reload, which re-reads the folder list along with the rows.
            await SyncActivity.shared.publish(.capturesChanged)
            return
        }
        if action.refresh.folders {
            await reloadFolders()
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
            await settle(after: .renameCapture)
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// File a recording where the sheet said.
    ///
    /// Takes `CaptureUpdate.Filing` and not a `String?`, which is the whole point of the sheet
    /// handing one back: `.unchanged` stays expressible all the way here, and
    /// `CaptureUpdate.file(_:)` refuses it rather than encoding `{}`. A `String?` would have
    /// collapsed "no choice" into `nil`, and `nil` means unfile.
    ///
    /// One change to the rows, as everything on this screen must be. `.fileCapture` does not
    /// rewrite the rows locally — whether a move adds, removes or keeps a row depends on which
    /// slice is on screen, which is exactly the sort of thing not to work out locally — so
    /// `settle(after:)` publishes and the single subscriber turns that into one `show(_:)`. See
    /// `LibraryContents`.
    private func file(_ capture: CaptureSummary, as filing: CaptureUpdate.Filing) async {
        guard let client = makeClient() else { return }
        do {
            try await client.updateCapture(id: capture.id, CaptureUpdate.file(filing))
            await settle(after: .fileCapture)
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// Delete a recording, and change the rows exactly once.
    ///
    /// The "exactly once" is the whole of this function's design, and it is what was wrong
    /// before. The row used to be dropped locally *and* `.capturesChanged` published — and since
    /// this screen is the only thing listening for that event, publishing it was this screen
    /// telling itself to throw the list away and fetch it again. So one tap changed the rows
    /// twice: once here, once from the reload, both inside the window in which `List` was still
    /// animating the swiped row out. `UICollectionView` aborts the process when its item count
    /// stops agreeing with the data source mid-animation, and it did, reproducibly, on device.
    ///
    /// The local removal is the half worth keeping: a recording the user has just confirmed
    /// deleting must not sit there looking alive for a network round trip. So the reload is the
    /// half that goes, and `settle(after:)` re-reads the folder list instead — which is the one
    /// thing a delete changes that this screen cannot work out for itself.
    ///
    /// What that gives up, said plainly: the server returns a page of a hundred captures, so a
    /// library holding more than that loses the chance to pull the hundred-and-first row up into
    /// the gap until the next pull-to-refresh, foregrounding or launch. A row that appears one
    /// refresh late, against a crash, on a screen that could never show the hundred-and-first row
    /// anyway.
    private func delete(_ capture: CaptureSummary) async {
        deleting = nil
        guard let client = makeClient() else { return }
        do {
            try await client.deleteCapture(id: capture.id)
            show(contents.removingCapture(id: capture.id))
            await settle(after: .deleteCapture)
        } catch {
            self.error = error.localizedDescription
            // A delete that failed may have failed because the row was already gone. Looking
            // again is how the list stops offering a recording that is not there — and it is one
            // change to the rows, because nothing was removed locally on this path.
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

    // MARK: - Recording

    /// Act on a quick action, if one is waiting.
    ///
    /// Reached from two places — `.task`, which covers a cold launch where the intent was posted
    /// before this view existed, and `.onChange`, which covers a tap while the app was in the
    /// background. `ShortcutInbox.take()` empties the box, so whichever gets there first is the
    /// only one that does anything.
    ///
    /// Note what it does *not* do: it does not change `filter`. Switching the library to the
    /// folder that was tapped would look helpful and is two mistakes. The user long-pressed the
    /// icon to record, not to browse, and the recording screen covers this one immediately
    /// anyway; and a filter change re-queries the server and rewrites the list's rows, which is a
    /// second write to the rows for one user action. See `LibraryContents` for what that costs.
    private func handleShortcut() {
        guard shortcuts.pending != nil else { return }

        // A lecture that is already running is not interruptible by a menu. Discarding rather
        // than queueing, because "record into Physics" was a thing the user wanted some seconds
        // ago, and starting it whenever the current recording happens to end is not that.
        //
        // `recorder.isCapturing` and not `isRecording`: since the recording screen can be
        // minimised, `isRecording` means "the screen is up", and a quick action tapped over a
        // minimised lecture would have passed this guard and opened a second microphone.
        guard !recorder.isCapturing, transcribingProgress == nil else {
            shortcuts.discard()
            return
        }
        guard let intent = shortcuts.take() else { return }

        switch intent {
        case .recordNow: startRecording(into: nil)
        case .recordInto(let folderId): startRecording(into: folderId)
        }
    }

    /// Open the microphone, and only then consider asking anything.
    ///
    /// **The order of the lines in this function is the feature.** A lecture happens once, and
    /// the failure this is arranged to prevent is the one where a text field has focus while the
    /// lecturer says what the lecture is about. So the recorder starts first, unconditionally, on
    /// the same run-loop turn as the tap; the name prompt — if it is switched on at all — is
    /// raised afterwards, over a recording that is already writing to disk. Nothing in this
    /// function can delay `recorder.start`, and nothing may be added that does.
    ///
    /// That also settles what the prompt is allowed to be. It cannot be a modal the recording
    /// waits on, because the recording is not waiting; it is a field over a running timer, and
    /// ignoring it leaves the suggested name in place. See `RecordingView`.
    ///
    /// `folderId` is where this recording belongs, and it comes from one of two places: the slice
    /// of the library on screen (recording from inside a folder), or the folder a quick action
    /// named. Nil for the library at large, which becomes `.unchanged` rather than `.unfiled` —
    /// those are different requests and only one of them is true.
    private func startRecording(into folderId: String? = nil) {
        let target = folderId ?? filter.folderId
        let plan = CapturePlan(
            title: CaptureNaming.suggestedTitle(folderName: folderName(target), at: Date()),
            filing: target.map(CaptureUpdate.Filing.folder) ?? .unchanged
        )

        do {
            try recorder.start(type: .lecture)
        } catch {
            self.error = error.localizedDescription
            return
        }

        self.plan = plan
        isRecording = true

        if let target {
            // The home-screen menu learns where this phone actually records, which is the only
            // signal any of the three orderings could be built on that is about the *next*
            // recording rather than the last term's. Noted at the start rather than at the sync,
            // because the user's intent is expressed here and a lecture takes an hour.
            MurmurPreferences.noteFolderUsed(target, in: .standard)
            // Guarded, and not defensively. A quick action on a cold launch gets here before the
            // first fetch has returned, so `folders` is still empty — and publishing an empty
            // list would wipe the very menu the user just tapped. The load that follows changes
            // `folders` and republishes through `onChange`, which is where the new ordering
            // actually lands.
            if !folders.isEmpty { QuickActions.publish(folders: folders) }
        }

        // Read at the moment of the tap rather than held in view state, so a change made in
        // Settings takes effect on the very next recording with nothing to keep in step.
        if MurmurPreferences.asksForNameBeforeRecording(in: .standard) {
            proposedName = plan.title
            isNamingRecording = true
        }
    }

    /// Replace the planned name with what was typed.
    ///
    /// A blank name keeps the suggestion instead of failing, and the refusal is
    /// `CaptureUpdate.rename(to:)`'s rather than a second one written here. There is no useful
    /// error to show: the recording is running, the user has a perfectly good name already, and
    /// an alert over a lecture in progress is worse than quietly keeping it.
    private func applyName(_ typed: String) {
        guard let current = plan else { return }
        plan = (try? current.named(typed)) ?? current
    }

    /// Stop, then transcribe and queue what was recorded.
    ///
    /// The ordering here is load-bearing: `recorder.stop()` is what calls
    /// `RecordingSession.finish()`, and `durationSeconds` is only valid afterwards. Reading
    /// `recorder.session` first would capture an unfinished session and report a duration of zero.
    private func finishRecording() {
        let url = recorder.stop()
        let session = recorder.session
        // Taken before the state is cleared. The plan was decided when Record was tapped — see
        // `startRecording` — and reading it here rather than rebuilding a title from `Date()` is
        // what stops a ninety-minute lecture being named for the moment it ended.
        let finished = plan
        isRecording = false
        isNamingRecording = false
        plan = nil

        guard let url, let session, let finished else { return }

        transcribingProgress = 0
        Task {
            do {
                try await CaptureCoordinator.shared.finish(
                    recording: url, session: session, plan: finished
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
            // The same fix as the library's, for the same reason — see there.
            .alert(
                "Something went wrong",
                isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })
            ) {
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
