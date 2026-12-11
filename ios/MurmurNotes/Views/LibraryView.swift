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

    /// The app's one recorder, owned by `RecordingRemote` so the Action Button and Shortcuts drive
    /// the same instance this screen does.
    @State private var recorder = RecordingRemote.shared.recorder
    /// How Action Button / Shortcuts commands reach `startRecording` and `finishRecording`.
    @State private var remoteLink = RecordingRemote.Link()
    @State private var isRecording = false
    @State private var error: LibraryError?
    @Environment(\.openURL) private var openURL
    /// What is being transcribed on this phone, and how far along. Design §4 requires progress be
    /// shown: transcription of a 90-minute lecture takes a couple of minutes even at ~50× real
    /// time, and a Stop button that appears to do nothing for that long reads as a crash.
    ///
    /// Not view state any more: a pass now outlives the screen — it runs in a background task with
    /// the phone locked, or is started by iOS with no library on screen at all — so the library
    /// reads it from the one object that owns it.
    private let transcription = BackgroundTranscription.shared
    private var transcribingProgress: Double? { transcription.progress }

    /// Both halves of what the list shows, as one value — the recordings the server has and the
    /// ones still waiting on this phone.
    ///
    /// One value and not two arrays, and every change to it goes through `show(_:)`. See
    /// `LibraryContents`: a `List` is a `UICollectionView`, changing its rows twice inside one
    /// row-removal animation aborts the process, and holding the two halves apart made that
    /// happen on an ordinary reload as well as on delete.
    @State private var contents = LibraryContents()
    /// Every recording still on this phone, whatever folder is on screen. `contents.waiting` is
    /// only the current filter's share; Search looks through all of them.
    @State private var allWaiting: [QueuedCapture] = []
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
    @State private var isSearching = false

    /// Whether the phone has a network path, for the offline bar.
    private let network = NetworkStatus.shared

    #if DEBUG
    /// Sample contents for the debug component gallery and the design screenshots. Nil in the app;
    /// when set, nothing on this screen touches the network, the outbox or the Keychain.
    private let preview: LibraryPreview?

    init(preview: LibraryPreview? = nil) {
        self.preview = preview
        if let preview {
            _contents = State(initialValue: LibraryContents(
                waiting: preview.waiting, captures: preview.captures
            ))
            _allWaiting = State(initialValue: preview.waiting)
            _folders = State(initialValue: preview.folders)
            _hasLoadedOnce = State(initialValue: true)
            _filter = State(initialValue: preview.filter)
        }
    }

    private var isPreview: Bool { preview != nil }
    private var isOffline: Bool { preview?.isOffline ?? network.isOffline }
    #else
    private var isPreview: Bool { false }
    private var isOffline: Bool { network.isOffline }
    #endif

    /// Whether the speech model is on this phone, read once per reload rather than per redraw.
    ///
    /// It decides which of two buttons the waiting section offers, and offering "Finish
    /// transcribing" when the model is missing is a button that can only fail — which is exactly
    /// what the user has been experiencing. A directory listing in a view body would run on every
    /// frame; a `@State` refreshed alongside the rows is the same answer at a hundredth of the
    /// cost.
    @State private var isSpeechModelReady = SpeechModelFiles.isDownloadedOnThisDevice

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
    @State private var pendingNewFolderMove: CaptureSummary?
    /// Presented after the move sheet dismisses when the user tapped "New folder…", so the lecture
    /// is filed into the new folder as soon as it is created.
    @State private var creatingFolderForMove: CaptureSummary?
    /// A confirmed discard whose marker could not be written, so nothing was discarded.
    @State private var discardFailed = false
    /// A "New folder" whose folder was made but whose move failed: kept, so "Try again" only
    /// moves (a second create would make a second folder).
    @State private var unfinishedMove: (capture: CaptureSummary, flow: FolderCreateMove)?
    /// The latest move asked for each lecture, so a create-and-move still waiting on its folder
    /// reload cannot file a lecture the student has since moved elsewhere. The app's one fence,
    /// shared with the lecture's own screen. See `CaptureMoveFence`.
    private var moves: CaptureMoveFence { .shared }
    /// Whether the folders screen should open straight into its new-folder sheet. Only true on the
    /// one route that has already asked for a new folder; cleared when that screen closes.
    @State private var foldersOpenToCreate = false
    /// Which lectures changed since they were last opened, backing the 10pt "New" dot. Shared, so
    /// a lecture opened from Search clears its dot too. See `NewNotesTracker`.
    private let newNotes = NewNotes.shared
    /// Which reload may publish, and the server's last rows for each filter (shown when it
    /// cannot be asked). One value, because a confirmed change has to correct the rows *and*
    /// outdate the reloads in flight — see `LibraryLoads` and `settle(after:mutation:)`.
    @State private var loads = LibraryLoads<FolderFilter, CaptureSummary>()
    /// `loads.readTo` when `load` last put rows on screen: `contents.captures` reflects every
    /// logged mutation below it. Search applies the rest to those rows; see `SearchSnapshot.pool`.
    @State private var contentsReadTo: CaptureMutations.Cursor?
    /// The enrolment this screen was made in. Once it is no longer the current one this screen
    /// writes no state, posts nothing and sends nothing: asked after every `await`. See
    /// `AccountFence`.
    @State private var fence = AccountFence()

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
        .environment(\.murmurTheme, .pastelCards)
        .fullScreenCover(isPresented: $isRecording) {
            RecordingView(
                recorder: recorder,
                onStop: { finishRecording() },
                // Puts the screen away and leaves the microphone open. Safe only because
                // `floatingControls` replaces the record button with a way back in while
                // `recorder.isCapturing` — see there.
                onMinimise: { isRecording = false },
                // Already confirmed on the recording screen — see `DiscardRecordingDialog`. This
                // side does the irreversible half.
                onDiscard: { discardRecording() },
                title: plan?.title ?? "",
                folderName: folderName(recordingFolderId),
                // Through the folder list, so the chip over a live recording is the colour the
                // folder actually wears — including one the user chose. Deriving here would show a
                // different colour from the card the same recording lands on ten seconds later.
                folderTint: theme.tint(forFolder: recordingFolderId, in: folders),
                folders: folders,
                currentFolderId: recordingFolderId,
                onPickFolder: { filing in applyRecordingFolder(filing) },
                discardFailed: $discardFailed,
                isNaming: $isNamingRecording,
                proposedName: $proposedName,
                onName: { name in applyName(name) }
            )
        }
        // `onDismiss` rather than opening the folder editor from inside the sheet's own callback.
        //
        // Dismissing one sheet and presenting another in the same turn is the case SwiftUI
        // reliably drops on the floor: the first is still animating out when the second is asked
        // for, and the second simply never appears — so "New folder…" would look like a dead
        // button, intermittently. `onDismiss` fires once the first sheet is actually gone, which
        // makes the second an ordinary presentation rather than a race. A flag and a real callback
        // rather than a timed hop, because a `Task.sleep` long enough to be safe is also long
        // enough to feel broken, and one short enough to feel right is not safe.
        .sheet(item: $moving, onDismiss: {
            guard let target = pendingNewFolderMove else { return }
            pendingNewFolderMove = nil
            creatingFolderForMove = target
        }) { capture in
            MoveToFolderSheet(
                captureTitle: capture.title,
                currentFolderId: capture.folderId,
                folders: folders,
                onPick: { filing in
                    let turn = moves.begin(capture.id)
                    Task { await file(capture, as: filing, turn: turn) }
                },
                onNewFolder: { pendingNewFolderMove = capture }
            )
        }
        .sheet(item: $creatingFolderForMove) { capture in
            FolderEditSheet(folder: nil, usedTints: folders.map(\.displayTint)) { intent in
                let turn = moves.begin(capture.id)
                Task { await createFolderAndMove(capture, intent: intent, turn: turn) }
            }
        }
        .sheet(isPresented: $isManagingFolders, onDismiss: { foldersOpenToCreate = false }) {
            // `settle(after:)` handed down rather than the sheet publishing for itself. It is the
            // one place that decides what a change owes this screen, driven by the table in
            // `LibraryAction` — and that table is what the row-write invariant is checked against.
            // A sheet that published directly would be outside it. See `LibraryContents`.
            FoldersView(
                folders: folders,
                startsCreating: foldersOpenToCreate,
                settle: { await settle(after: $0) }
            )
        }
        .fullScreenCover(isPresented: $isSearching) {
            SearchView(
                folders: folders,
                localCaptures: contents.captures,
                localReadTo: contentsReadTo,
                waiting: allWaiting,
                isOffline: isOffline,
                loadAll: { await loadEverythingForSearch() }
            )
            .environment(\.murmurTheme, .pastelCards)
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
            error?.title ?? "Couldn’t finish that",
            isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })
        ) {
            if error?.opensSettings == true {
                Button(MicrophoneDeniedAlert.openSettings) {
                    error = nil
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
                Button("Not now", role: .cancel) { error = nil }
            } else if error?.retriesMove == true, let pending = unfinishedMove {
                Button("Try again") {
                    error = nil
                    let turn = moves.begin(pending.capture.id)
                    Task { await runCreateAndMove(pending.capture, flow: pending.flow, intent: nil, turn: turn) }
                }
                Button("Cancel", role: .cancel) { error = nil; unfinishedMove = nil }
            } else {
                Button("OK") { error = nil }
            }
        } message: {
            Text(error?.message ?? "")
        }
    }

    private var screen: some View {
        ZStack {
            FrostedBackdrop()

            scrollingLibrary

            floatingControls
        }
        // The screen draws its own header, so the system bar would be a second, empty one above
        // it. Every screen pushed from here draws its own D back control as well.
        .toolbar(.hidden, for: .navigationBar)
        // Pushed rather than presented, as on board S1: "‹ Lectures" back, and its own pages
        // (Folders, Lock Screen & widgets, Marks…) push on from it. Folders are handed down with
        // `settle(after:)` so a change made in Settings › Folders goes through the one place that
        // decides what the library owes — see `FoldersView`.
        .navigationDestination(isPresented: $isShowingSettings) {
            SettingsView(folders: folders, settle: { await settle(after: $0) })
        }
        .refreshable { await refresh() }
        .task { await refresh() }
        // The other half of the missing signal. `NoteJobDriver` and `SyncQueue` publish when
        // something they did changed what this screen should show; this is what turns that
        // into a reload. Deliberately `reload()` and not `refresh()`: reloading re-reads,
        // while refreshing also drains the outbox and nudges the note queue, and a signal
        // that re-triggered the work that produced it is a loop that spends money.
        //
        // Every mutation in this file publishes through the same broadcaster and lands here,
        // which is why none of them needs its own refresh path. The loop stays impossible because
        // `reload()` mutates nothing, so it publishes nothing.
        //
        // The event is recorded as a change the moment it arrives, and the reload is not awaited
        // here. Awaiting it kept the next event waiting behind a whole server round trip, and the
        // reload in flight — which had asked before that event's change — published and cached
        // its answer meanwhile. A reload already in flight re-reads by itself once the change is
        // recorded (see `reload`), so a burst of events is still one reload.
        .task {
            guard !isPreview else { return }
            let events = await SyncActivity.shared.events()
            guard fence.holds else { return }
            // This task stops while the screen is away and the stream is future events only, so
            // a move, delete or rename confirmed on a lecture screen meanwhile was announced to
            // nobody. `CaptureMutations` kept it: apply it now, and look again.
            if absorbMutations(), !isLoading {
                Task { await reload() }
            }
            for await _ in events {
                guard fence.holds else { return }
                absorbMutations()
                loads.commit(.edited)
                if !isLoading {
                    Task { await reload() }
                }
            }
        }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active, hasLoadedOnce else { return }
            Task { await refresh() }
        }
        // Back online: offline reloads skip the server, so nothing else would fetch what changed
        // while the phone was away, or push the uploads that waited.
        .onChange(of: isOffline) { wasOffline, nowOffline in
            guard wasOffline, !nowOffline, hasLoadedOnce else { return }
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
        // this view existed and there is no change to observe.
        .task { handleShortcut() }
        // Action Button, Shortcuts and Siri run the same start and stop as the buttons.
        .task {
            remoteLink.attach(
                start: {
                    // Recording beats transcribing: a pass in progress pauses (keeping its
                    // checkpoint) rather than the Action Button being refused.
                    startRecording()
                    return recorder.isCapturing ? .started : .failed
                },
                stop: { finishRecording() },
                adopt: { plan = $0 }
            )
        }
        // One place, rather than a call beside each assignment to `folders`: the home-screen menu
        // has to agree with the folder list.
        .onChange(of: folders) { _, current in
            QuickActions.publish(folders: current)
        }
    }

    // MARK: - Pieces

    /// The whole scrolling screen (D · Pastel Cards, p-3-0 "02 Library"): the title row with Search
    /// and Settings, the subtitle, the offline bar, the folder chips, the lectures still being
    /// written up as full-width dashed cards, then everything else in a two-column masonry.
    ///
    /// A `ScrollView` and a layout, not a `List`, so the `UICollectionView` batch-update abort that
    /// `LibraryContents` was written against is unreachable from here. **That is not licence to
    /// relax the invariant**: the split into in-progress and grid is computed off the one stored
    /// `contents` value, never stored, and `show(_:)` is still the only place the rows change.
    private var scrollingLibrary: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                titleRow
                subtitle

                if isOffline {
                    OfflineBar(message: "You’re offline. Uploads and new notes wait until you’re back.")
                        .padding(.horizontal, PastelMetrics.screenMargin)
                        .padding(.top, 14)
                }

                if !folders.isEmpty {
                    chipRow
                }

                if contents.isEmpty && hasLoadedOnce && !isLoading {
                    emptyState
                } else {
                    inProgressSection
                    gridSection
                }

                // Room for the Record pill to sit over, so the last card is reachable rather than
                // permanently half-hidden.
                Color.clear.frame(height: PastelMetrics.fabHeight + 64)
            }
        }
        .scrollIndicators(.hidden)
    }

    /// "Lectures", with the two 52pt controls. No tab bar: Search and Settings live here.
    private var titleRow: some View {
        HStack(alignment: .center, spacing: 10) {
            Text("Lectures")
                .murmurText(.libraryTitle)
                .foregroundStyle(theme.palette.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .accessibilityAddTraits(.isHeader)

            Spacer(minLength: 8)

            // Only once something has been shown. On a cold launch the grid area is a spinner
            // already, and a second one up here reads as two things loading.
            if isLoading && hasLoadedOnce {
                ProgressView()
                    .tint(theme.palette.inkMuted)
                    .accessibilityLabel("Loading lectures")
            }

            RoundIconControl(systemImage: "magnifyingglass", accessibilityLabel: "Search") {
                isSearching = true
            }
            RoundIconControl(systemImage: "gearshape", accessibilityLabel: "Settings") {
                isShowingSettings = true
            }
        }
        .padding(.leading, PastelMetrics.titleMargin)
        .padding(.trailing, PastelMetrics.screenMargin)
        .padding(.top, 14)
    }

    /// "One lecture needs attention.", and nothing at all when nothing does. In `faint` on
    /// charcoal (4.93:1).
    @ViewBuilder
    private var subtitle: some View {
        if let line = subtitleLine {
            Text(line)
                .murmurText(.subtitle)
                .foregroundStyle(theme.palette.inkFaint)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, PastelMetrics.titleMargin)
                .padding(.top, 4)
        }
    }

    /// Only when something needs the user: a failed lecture, or one the note queue cannot move.
    /// Lectures on their way already say so on their own dashed cards, directly below, so a
    /// "still being written up" line here would be the same news twice.
    private var subtitleLine: String? {
        guard hasLoadedOnce else { return nil }
        let queueNote = NoteQueueStatus.shared.alert?.rowNote
        let failedCount = contents.captures.filter {
            CaptureBadge.of($0, queueNote: queueNote)?.mark == .attention
        }.count
        if failedCount > 0 {
            if failedCount == 1 { return "One lecture needs attention." }
            return "\(Self.spelledCount(failedCount)) lectures need attention."
        }
        return nil
    }

    private static func spelledCount(_ count: Int) -> String {
        let words = ["Two", "Three", "Four", "Five", "Six", "Seven", "Eight", "Nine", "Ten"]
        return (2...10).contains(count) ? words[count - 2] : "\(count)"
    }

    /// Empty library: a dashed slot saying where the first lecture will come from and the four
    /// stages it passes through, and the peach "one folder per subject" card (p-3-0 "F3").
    @ViewBuilder
    private var emptyState: some View {
        VStack(alignment: .leading, spacing: PastelMetrics.cardGap) {
            switch filter {
            case .all:
                EmptyCardSlot {
                    Text("Your first lecture lands here")
                        .murmurText(.cardTitleWide)
                        .foregroundStyle(theme.palette.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("Tap Record when the lecture starts. You can lock your phone and put it away; it keeps recording. When you stop, it is saved here first, then transcribed, uploaded and written up as notes.")
                        .murmurText(.captionMuted)
                        .foregroundStyle(theme.palette.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if folders.isEmpty {
                    folderInvitation
                }
            case .unfiled:
                EmptyCardSlot {
                    Text("Nothing in No folder")
                        .murmurText(.cardTitleWide)
                        .foregroundStyle(theme.palette.ink)
                    Text("Every lecture you have is in a folder.")
                        .murmurText(.captionMuted)
                        .foregroundStyle(theme.palette.inkSecondary)
                }
            case .folder(let id):
                EmptyCardSlot {
                    Text("Nothing in \(folderName(id) ?? "this folder") yet.")
                        .murmurText(.cardTitleWide)
                        .foregroundStyle(theme.palette.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    // Names the long press rather than a swipe: the grid has no swipe actions.
                    Text("Record into it, or press and hold a lecture in All and choose Move to folder.")
                        .murmurText(.captionMuted)
                        .foregroundStyle(theme.palette.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(.horizontal, PastelMetrics.screenMargin)
        .padding(.top, 18)
    }

    /// "One folder per subject" on peach, with "Make a folder". Only while there are no folders.
    private var folderInvitation: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 4) {
                ForEach([FolderTint.slate, .sage, .clay], id: \.self) { tint in
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(theme.palette.fill(for: tint))
                        .overlay(
                            RoundedRectangle(cornerRadius: 3, style: .continuous)
                                .strokeBorder(theme.palette.inkOnCard, lineWidth: 1)
                        )
                        .frame(width: 12, height: 12)
                }
            }
            .accessibilityHidden(true)
            Text("One folder per subject")
                .murmurText(.cardTitleGrid)
                .foregroundStyle(theme.palette.inkOnCard)
            Text("Each gets a colour and notes shaped to it: maths, history, economics…")
                .murmurText(.captionMuted)
                .foregroundStyle(theme.palette.mutedInk(on: .tan))
                .fixedSize(horizontal: false, vertical: true)
            Button {
                foldersOpenToCreate = true
                isManagingFolders = true
            } label: {
                Text("Make a folder")
                    .murmurText(.button)
                    .foregroundStyle(theme.palette.ink)
                    .padding(.horizontal, 16)
                    .frame(minHeight: 44)
                    .background(
                        theme.palette.inkOnCard,
                        in: RoundedRectangle(cornerRadius: PastelMetrics.smallButtonRadius, style: .continuous)
                    )
            }
            .buttonStyle(PressedFill())
            .padding(.top, 4)
        }
        .padding(PastelMetrics.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            theme.palette.fill(for: .tan),
            in: RoundedRectangle(cornerRadius: PastelMetrics.cardRadius, style: .continuous)
        )
    }

    /// Which slice of the library is on screen: All, then each folder with its swatch.
    ///
    /// No Unfiled chip: All leaves the `folderId` parameter off entirely, which the server treats
    /// as "every capture, filed or not", so an unfiled lecture is in All. `FolderFilter.unfiled`
    /// itself is kept — see the empty state.
    ///
    /// Scrolls horizontally and bleeds past the margin on the right, so a row of five folders
    /// shows a cut-off chip: the cut edge is what says there is more to the side.
    private var chipRow: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                FilterChip(title: "All", tint: nil, isSelected: filter == .all) {
                    filter = .all
                }
                ForEach(folders) { folder in
                    FilterChip(
                        title: folder.name,
                        // `displayTint`, not the derivation: a folder the user has coloured wears
                        // that colour here as well as on its cards.
                        tint: folder.displayTint,
                        isSelected: filter == .folder(folder.id)
                    ) {
                        filter = .folder(folder.id)
                    }
                }
                // Folders are made and edited in Settings › Folders (board F1); the move sheet's
                // "New folder…" still opens the editor straight from here.
            }
            .padding(.leading, PastelMetrics.titleMargin)
            .padding(.trailing, PastelMetrics.screenMargin)
        }
        .scrollIndicators(.hidden)
        .padding(.top, 12)
    }

    // MARK: - In progress

    /// Every lecture still on its way, full width, dashed, with its stage bars: first the ones
    /// still on this phone, then the ones the server is writing up.
    ///
    /// The phone's ones are above the rest because they are the only things on the screen that can
    /// still be lost. Every word comes from `WaitingSectionText` and `CaptureBadge`; none is
    /// decided here.
    @ViewBuilder
    private var inProgressSection: some View {
        let queueNote = NoteQueueStatus.shared.alert?.rowNote
        let working = contents.captures.filter {
            CardTreatment.of($0, queueNote: queueNote).isInProgress
        }

        if !contents.waiting.isEmpty || !working.isEmpty {
            VStack(alignment: .leading, spacing: PastelMetrics.cardGap) {
                ForEach(contents.waiting, id: \.payload.clientId) { item in
                    waitingCard(item)
                }

                if let action = WaitingSectionText.action(
                    contents.waiting, isSpeechModelReady: isSpeechModelReady
                ) {
                    PastelButton(title: action.title, kind: .secondary) { perform(action) }
                        // A transcription pass is already running; a second tap would find every
                        // item already in flight and do nothing, which reads as a dead button.
                        .disabled(transcribingProgress != nil)
                }

                if !contents.waiting.isEmpty {
                    Text(WaitingSectionText.footnote(contents.waiting))
                        .murmurText(.footnote)
                        .foregroundStyle(theme.palette.inkQuiet)
                        .fixedSize(horizontal: false, vertical: true)
                }

                ForEach(working) { capture in
                    card(for: capture, size: .wide, queueNote: queueNote)
                }
            }
            .padding(.horizontal, PastelMetrics.screenMargin)
            .padding(.top, 18)
        }
    }

    /// One of the outbox's recordings: dashed in the colour of the folder it will be filed in,
    /// lilac when none. Not navigable — it has no server id yet — and its one action, Discard,
    /// is behind a long press because it is irreversible.
    private func waitingCard(_ item: QueuedCapture) -> some View {
        let tint: FolderTint = {
            if case .folder(let id) = item.filing { return theme.tint(forFolder: id, in: folders) }
            return .none
        }()
        return LectureCard(
            title: item.payload.title,
            meta: [CardMetaText.stamp(for: item.payload.startedAt)
                + " · " + CaptureCardText.duration(seconds: item.payload.durationSeconds)],
            tint: tint,
            treatment: .of(item, transcribingNow: transcribingProgress != nil
                && TranscribingMatch.isActive(item.payload.clientId, active: transcription.status?.clientId)),
            size: .wide
        )
        .contextMenu {
            Button(role: .destructive) { discarding = item } label: {
                Label("Discard", systemImage: "trash")
            }
        }
        .accessibilityAction(named: "Discard") { discarding = item }
    }

    // MARK: - The grid

    /// Everything else in two columns, shortest column first, in date order. The newest lecture
    /// with readable notes and a summary is drawn wide across both. One column at accessibility
    /// text sizes, where a half-width card fits two words a line.
    @ViewBuilder
    private var gridSection: some View {
        let queueNote = NoteQueueStatus.shared.alert?.rowNote
        let hasInProgress = !contents.waiting.isEmpty || contents.captures.contains {
            CardTreatment.of($0, queueNote: queueNote).isInProgress
        }
        let settled = contents.captures.filter {
            !CardTreatment.of($0, queueNote: queueNote).isInProgress
        }
        // Never stack a second full-width card beneath an in-progress card: keep settled cards
        // in the two-column grid so the coloured cards sit immediately above the fold.
        let featured = hasInProgress ? nil : CardTreatment.featuredIndex(in: settled)

        if !settled.isEmpty {
            MasonryLayout(columns: dynamicTypeSize.isAccessibilitySize ? 1 : 2)
            {
                ForEach(Array(settled.enumerated()), id: \.element.id) { index, capture in
                    card(for: capture, size: index == featured ? .wide : .grid, queueNote: queueNote)
                        .masonrySpansAllColumns(index == featured)
                }
            }
            .padding(.horizontal, PastelMetrics.screenMargin)
            .padding(.top, 12)
        }

        if isLoading && !hasLoadedOnce {
            ProgressView()
                .tint(theme.palette.inkMuted)
                .frame(maxWidth: .infinity)
                .padding(.top, 60)
                .accessibilityLabel("Loading lectures")
        }
    }

    private func card(
        for capture: CaptureSummary, size: LectureCard.Size, queueNote: String?
    ) -> some View {
        CaptureCard(
            capture: capture,
            size: size,
            // Resolved here rather than inside the card, because the answer needs the folder list.
            // See `MurmurTheme.tint(forFolder:in:)`, which is also where the cold-launch case is
            // explained.
            tint: theme.tint(forFolder: capture.folderId, in: folders),
            // Only worth saying when the library is not already one folder's worth.
            folderName: filter.folderId == nil
                ? (capture.folderId == nil ? "No folder" : folderName(capture.folderId))
                : nil,
            subject: folderSubject(capture.folderId),
            queueNote: queueNote,
            isChanged: isChanged(capture),
            onOpen: { markSeen(capture) },
            onRename: { beginRename(capture) },
            onMove: { moving = capture },
            onDelete: { deleting = capture }
        )
    }

    /// The section's one button, whichever of the three it currently is.
    ///
    /// `getSpeechModel` opens Settings rather than starting the download from here, deliberately:
    /// it is ~600 MB, it wants a word about Wi-Fi, and it needs somewhere to show progress and an
    /// error.
    private func perform(_ action: WaitingSectionText.Action) {
        switch action {
        case .getSpeechModel:
            isShowingSettings = true
        case .finishTranscribing:
            Task { await finishTranscribing() }
        case .retryUpload:
            Task { await retryUploads() }
        }
    }

    /// Transcribe what is left — through a background run when iOS will take one, so a tap
    /// followed by locking the phone gets the same outcome as a Stop followed by locking it.
    private func finishTranscribing() async {
        // Already durable and already visible, whatever this says. See
        // `TranscriptionAttemptFailure` for why the message names the speech model.
        let message = await transcription.finishTranscribing()
        guard fence.holds else { return }
        if let message {
            self.error = LibraryError(title: "Transcription paused", message: message)
        }
        await reload()
    }

    private func folderName(_ id: String?) -> String? {
        guard let id else { return nil }
        return folders.first { $0.id == id }?.name
    }

    private func folderSubject(_ id: String?) -> FolderSubject? {
        guard let id else { return nil }
        return folders.first { $0.id == id }?.subject
    }

    private func isChanged(_ capture: CaptureSummary) -> Bool {
        guard !isPreview else { return false }
        return newNotes.isChanged(capture)
    }

    /// Called when the lecture screen appears, however it was opened.
    private func markSeen(_ capture: CaptureSummary) {
        guard !isPreview else { return }
        newNotes.markSeen(capture)
    }

    private func observeNewNotes(_ captures: [CaptureSummary]) {
        guard !isPreview else { return }
        newNotes.observe(captures)
    }

    /// Commit what other screens confirmed since this one last read `CaptureMutations`: moves,
    /// deletes and renames made on a lecture screen, with the row and destination, so the
    /// offline cache is corrected as for the Library's own (`file`, `delete`, `commitRename`).
    @discardableResult
    private func absorbMutations() -> Bool {
        loads.catchUp(
            with: .shared, id: \.id, folder: \.folderId,
            filter: { $0.map(FolderFilter.folder) ?? .unfiled }, wider: .all,
            edit: { $0.applying($1) },
            // The server lists newest first.
            before: { $0.startedAt > $1.startedAt }
        )
    }

    /// `loads.mayPublish`, after `absorbMutations()` — the one question `load` asks before it
    /// shows fetched or cached rows. A mutation found here outdates `ticket`, so `reload` asks
    /// again and the rows it then reads are corrected.
    private func mayPublish(_ ticket: LibraryLoads<FolderFilter, CaptureSummary>.Ticket) -> Bool {
        guard fence.holds else { return false }
        absorbMutations()
        return loads.mayPublish(ticket, filter: filter)
    }

    /// The server's last rows for `filter`, or the loaded page of All narrowed to it — never
    /// another folder's rows.
    private func cachedRows(for filter: FolderFilter) -> [CaptureSummary] {
        loads.rows(for: filter, wider: .all) { capture, filter in
            switch filter {
            case .all: return true
            case .unfiled: return capture.folderId == nil
            case .folder(let id): return capture.folderId == id
            }
        }
    }

    /// The Record pill, and what is happening on this phone after Stop.
    ///
    /// Outside the scroll and pinned 20pt from the trailing edge, 42pt above the bottom.
    private var floatingControls: some View {
        VStack(alignment: .trailing, spacing: 12) {
            Spacer(minLength: 0)

            // A stop that appears to do nothing for two minutes reads as a crash, so the work after
            // Stop is shown — as its stage, in words, never as a percentage (user decision). When a
            // waiting card on screen is itself showing "transcribing" it carries this status on its
            // own; a queued row that only needs uploading does not, so it must not hide it.
            if transcribingProgress != nil, TranscribingMatch.showsNotice(
                waiting: contents.waiting.map(\.payload.clientId),
                active: transcription.status?.clientId
            ) {
                transcribingNotice
            }

            // **The other half of the recording screen's minimise button.** While a lecture is
            // live there is no Record pill, there is a way back to it — otherwise minimising would
            // strand a running recording behind a button that opens a second microphone.
            //
            // Keyed on `recorder.isCapturing` rather than `isRecording`, because `isRecording` is
            // "is the screen up?" and the two part company the moment the screen is put away.
            if recorder.isCapturing {
                ReturnToRecordingButton(isPaused: recorder.isPaused) {
                    isRecording = true
                }
            } else {
                RecordFAB(
                    // "Record into Physics" for VoiceOver; sighted users get the folder from the
                    // selected chip.
                    accessibilityLabel: recordButtonTitle,
                    // Never disabled for transcription: starting a lecture pauses the pass.
                    isDisabled: false
                ) {
                    startRecording()
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.horizontal, PastelMetrics.screenMargin)
        .padding(.bottom, 8)
    }

    /// "Transcribing on this phone…" with the stage bars at step 2. No percentage.
    private var transcribingNotice: some View {
        let strip = StageStrip(
            stages: [.done, .current, .pending, .pending],
            words: "Transcribing on this phone…",
            needsAttention: false
        )
        return StageStripRow(strip: strip, tint: recordingTintAfterStop)
            .padding(.vertical, 12)
            .padding(.horizontal, 16)
            .background(
                theme.palette.groundRaised,
                in: RoundedRectangle(cornerRadius: PastelMetrics.cardRadius, style: .continuous)
            )
    }

    /// The colour of whatever was just recorded: the filter's folder, lilac when none.
    private var recordingTintAfterStop: FolderTint {
        theme.tint(forFolder: filter.folderId, in: folders)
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
        guard !isPreview else { return }
        // **First, before anything else looks at the outbox.** This is what reaches the lectures
        // that the old ordering left stranded — audio on disk with no queue entry, invisible to
        // every screen in the app. Adoption writes an entry for each, so the `reload` below finds
        // them and they become rows the user can see and act on.
        //
        // Cheap by design: it lists a directory and writes a small JSON file per orphan. It
        // deliberately does *not* transcribe anything, which is what stops a phone with no speech
        // model from grinding through five ninety-minute passes on every refresh.
        //
        // The live recording is excluded by id. Audio for a lecture in progress is on disk from
        // its first second and has no queue entry until Stop, so without this it would look
        // exactly like an orphan. See `CaptureFinisher.adoptOrphans`.
        guard fence.holds else { return }
        await CaptureCoordinator.shared.adoptOrphanedRecordings(
            excluding: recorder.session?.clientId
        )
        guard fence.holds else { return }
        await CaptureCoordinator.shared.drainPending()
        await reload(pushingQueue: true)
        guard fence.holds else { return }
        // A pass iOS interrupted — background time ran out, a recording pre-empted it, the app was
        // killed — carries on from its checkpoint, if the model is here. Not awaited: it is
        // minutes of work and the pill shows it.
        Task { await transcription.resumeIfNeeded() }
    }

    /// Re-read, and change nothing.
    ///
    /// What a `SyncActivity` event triggers. It must not drain or nudge: the event was published
    /// *by* a drain or a nudge, and re-entering the thing that published it is a loop — and one
    /// that costs a model call per turn.
    private func reload(pushingQueue: Bool = false) async {
        guard !isPreview, fence.holds else { return }
        var ticket = loads.begin(for: filter)
        isLoading = true
        await load(ticket, pushingQueue: pushingQueue)
        // A change was confirmed (a move, delete, rename, upload…) after this reload asked, so
        // `load` published nothing. This is still the reload the screen is waiting for, so it
        // asks again; returning would leave the spinner up and the old rows with nothing in
        // flight. One more round per change, so it ends when the changes do.
        while fence.holds, loads.mustRestart(ticket, filter: filter) {
            ticket = loads.begin(for: filter)
            await load(ticket, pushingQueue: pushingQueue)
        }
        guard fence.holds else { return }
        if loads.isNewest(ticket) {
            isLoading = false
            hasLoadedOnce = true
        }
    }

    /// One attempt at a reload. Publishes only while `ticket` may: newest, for the filter on
    /// screen, and begun after the last confirmed change.
    private func load(
        _ ticket: LibraryLoads<FolderFilter, CaptureSummary>.Ticket, pushingQueue: Bool
    ) async {
        // Every await below is a point where the user can change folders, another reload can
        // start, or a change can be confirmed.
        let requested = ticket.filter

        // Outbox recordings carry their own `filing` choice from when Record was tapped, so each
        // folder view shows the local recordings filed into it rather than hiding them until sync.
        //
        // Read into a local and held, rather than assigned to state here. One reload, one change
        // to the rows — see `show(_:)`.
        let allPending = await CaptureCoordinator.shared.pendingUploads()
        guard mayPublish(ticket) else { return }
        let pending = allPending.filter { Self.matches($0, filter: requested) }

        // Re-read here rather than once at launch: the user can leave for Settings, download the
        // model and come back, and a button still saying "Get the speech model" over a model that
        // has arrived is the same class of stale as the copy this section had before.
        isSpeechModelReady = SpeechModelFiles.isDownloadedOnThisDevice

        // Skip network calls while offline so the OfflineBar speaks on its own instead of popping
        // a blocking alert over it. Local outbox rows and speech-model state still refresh above,
        // and the server half is this filter's own cached rows, not whatever was last on screen.
        guard !isOffline, let client = makeClient() else {
            allWaiting = allPending
            contentsReadTo = loads.readTo
            show(LibraryContents(waiting: pending, captures: cachedRows(for: requested)))
            return
        }
        do {
            // Together, because the library is not correct with only one of them: the rows need
            // the folder list to name what they are filed in, and the filter menu needs it to
            // offer anywhere to go.
            async let fetchedFolders = client.listFolders()
            async let fetchedCaptures = client.listCaptures(in: requested)
            let (loadedFolders, loadedCaptures) = try await (fetchedFolders, fetchedCaptures)

            // A capture still `generating` means the server has queued work it has not finished,
            // and nothing on the server side is scheduled to finish it — so this is the moment
            // to push the queue. Matched positively rather than by exclusion: the server owns
            // this vocabulary, and a status this build has never heard of should not start a
            // loop that spends money. Before the staleness check: what the server said is true
            // whichever reload is now current.
            if pushingQueue, fence.holds, loadedCaptures.contains(where: { $0.status == "generating" }) {
                NoteQueueNudger.shared.nudge()
            }

            guard mayPublish(ticket) else { return }

            // The selected folder can be deleted from the sheet, or from another device. Its
            // recordings were *not* deleted — they are unfiled now — so falling back to All shows
            // the user where everything went instead of an empty view of something gone.
            //
            // The fallback returns without touching the rows, and that early exit is the point:
            // changing `filter` re-enters this function through `onChange`, so putting the dead
            // folder's listing on screen first would change the rows twice for one event. The
            // reload the filter change starts is the one that writes them.
            if let id = requested.folderId, !loadedFolders.contains(where: { $0.id == id }) {
                folders = loadedFolders
                filter = .all
                return
            }

            // Both assignments, with no `await` between them, so SwiftUI sees one transaction.
            // `folders` changes no row identities — it only renames the label a row already has —
            // but keeping it in the same turn as the rows means there is one redraw rather than
            // two, and no window between them where a row names a folder the list no longer has.
            folders = loadedFolders
            loads.publish(loadedCaptures, for: ticket, filter: filter)
            observeNewNotes(loadedCaptures)
            allWaiting = allPending
            contentsReadTo = loads.readTo
            show(LibraryContents(waiting: pending, captures: loadedCaptures))
        } catch {
            guard mayPublish(ticket) else { return }
            // Deliberately keeps this filter's rows from its last good load: a failed refresh
            // should leave what the user was reading rather than blanking a library. The outbox
            // was read locally and did not fail, so that half is still worth showing.
            allWaiting = allPending
            contentsReadTo = loads.readTo
            show(LibraryContents(waiting: pending, captures: cachedRows(for: requested)))
            if !Self.isCancellation(error) && !isOffline && !Self.isOfflineError(error) {
                self.error = Self.plainError(for: error, title: "Couldn’t update lectures")
            }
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
    ///
    /// An answer that a later change overtook is dropped: it was read before that change, and
    /// the change's own re-read (this function again, or a reload) is the one to believe.
    private func reloadFolders() async {
        guard let client = makeClient() else { return }
        let mark = loads.changeMark
        guard let loaded = try? await client.listFolders() else { return }
        guard fence.holds, loads.isUnchanged(since: mark) else { return }
        folders = loaded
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
    ///
    /// **Also the one place a confirmed change is recorded**, and it is recorded first, with no
    /// `await` before it: `loads.commit` corrects the cached rows and outdates every reload
    /// already in flight, so one that asked the server before the change cannot put its answer
    /// back on screen or into the cache. Call this straight after the server confirms. `change`
    /// is what the caller knows about the rows; the folder screens know only the action.
    ///
    /// A move, delete or rename of one lecture is given as `mutation` and goes through
    /// `CaptureMutations`, the log the lecture screen posts to, rather than straight into the
    /// cache: the log is drained in order, so a change this screen confirms now is applied after
    /// one a lecture screen confirmed earlier and this screen had not read yet.
    private func settle(after action: LibraryAction, mutation: CaptureMutation? = nil) async {
        guard fence.holds else { return }
        absorbMutations()
        if let mutation {
            fence.post(mutation)
            absorbMutations()
        } else {
            loads.commit(Self.change(for: action))
        }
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

    /// What an action does to the rows when the caller can say no more than which action it was.
    private static func change(
        for action: LibraryAction
    ) -> LibraryLoads<FolderFilter, CaptureSummary>.Change {
        switch action {
        // Rows changed folder, and which rows is not known here. Not reached: `file` always
        // gives its `mutation`.
        case .fileCapture: return .refiledUnknownRows
        // Its lectures are unfiled now. `FoldersView` logged which folder before it called
        // `settle`, and the log, drained just above, has corrected the cache precisely.
        case .deleteFolder: return .edited
        // No row changed filter. The lecture actions arrive with a `mutation` and are not
        // looked up here.
        case .renameCapture, .createFolder, .editFolder, .deleteCapture: return .edited
        }
    }

    /// Every lecture the server will list, whatever the filter on screen — what search looks
    /// through. Nil when the server cannot be reached: the rows on screen may be one folder's,
    /// and Search must not take them for the whole library (it has them as `localCaptures`).
    private func loadEverythingForSearch() async -> [CaptureSummary]? {
        guard !isPreview, let client = makeClient() else { return nil }
        let fetched = try? await client.listCaptures(in: .all)
        return fence.holds ? fetched : nil
    }

    private func makeClient() -> MurmurAPIClient? {
        // Never the next enrolment's key for a screen of the last one.
        guard fence.holds, let key = DeviceEnrolment.deviceKey else { return nil }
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
            let update = try CaptureUpdate.rename(to: wanted)
            try await client.updateCapture(id: capture.id, update)
            await settle(
                after: .renameCapture,
                mutation: .renamed(captureId: capture.id, title: update.title ?? wanted)
            )
        } catch {
            guard fence.holds else { return }
            self.error = Self.plainError(for: error, title: "Couldn’t rename lecture")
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
    ///
    /// `turn` was taken when the student picked the folder. A move that has been superseded by a
    /// later one for the same lecture before it could be sent is not sent.
    private func file(
        _ capture: CaptureSummary, as filing: CaptureUpdate.Filing, turn: CaptureMoveFence.Turn
    ) async {
        guard let client = makeClient(), moves.isCurrent(turn) else { return }
        do {
            try await client.updateCapture(id: capture.id, CaptureUpdate.file(filing))
            // Every cached filter that held the lecture before the move is now wrong about it.
            // `.unchanged` never reaches here — `CaptureUpdate.file(_:)` refuses it.
            let destination: String? = {
                if case .folder(let id) = filing { return id }
                return nil
            }()
            await settle(
                after: .fileCapture,
                mutation: .moved(captureId: capture.id, toFolderId: destination)
            )
        } catch {
            guard fence.holds else { return }
            self.error = Self.plainError(for: error, title: "Couldn’t move lecture")
        }
    }

    /// Create a new folder from "Move to folder" and file the waiting lecture into it straight away.
    private func createFolderAndMove(
        _ capture: CaptureSummary, intent: FolderEditIntent, turn: CaptureMoveFence.Turn
    ) async {
        await runCreateAndMove(capture, flow: FolderCreateMove(), intent: intent, turn: turn)
    }

    /// The create (skipped once the folder exists), recorded as soon as it succeeds, then the move.
    /// A failed move keeps the folder and offers "Try again" for the move alone.
    ///
    /// The row stays usable while the folder reload inside `recordCreated` is awaited. If the
    /// student moves this lecture somewhere else in that time, `turn` is no longer the latest and
    /// the move here is not sent: the folder is kept, and the lecture stays where they put it.
    private func runCreateAndMove(
        _ capture: CaptureSummary, flow: FolderCreateMove, intent: FolderEditIntent?,
        turn: CaptureMoveFence.Turn
    ) async {
        guard let client = makeClient() else { return }
        unfinishedMove = nil
        do throws(FolderCreateMove.Failure) {
            try await flow.run(
                create: {
                    guard let intent else { throw CancellationError() }
                    return try await client.createFolder(
                        name: intent.name, tint: intent.tint.tint, subject: intent.subject
                    ).id
                },
                recordCreated: { _ in await settle(after: .createFolder) },
                // The account as well as the turn: the folder reload above is a suspension, and a
                // sign-out in it must not send this move with the previous enrolment's client.
                mayMove: { moves.maySend(turn, under: fence) },
                move: { folderId in
                    try await client.updateCapture(id: capture.id, CaptureUpdate.file(.folder(folderId)))
                    await settle(
                        after: .fileCapture,
                        mutation: .moved(captureId: capture.id, toFolderId: folderId)
                    )
                }
            )
        } catch {
            guard fence.holds else { return }
            switch error {
            case .create(let failure):
                self.error = Self.plainError(for: failure, title: "Couldn’t create folder")
            case .move(let failure):
                // The folder exists and the library already shows it; only the move is retried.
                unfinishedMove = (capture, flow)
                var shown = Self.plainError(for: failure, title: "Couldn’t move lecture")
                shown.retriesMove = true
                self.error = shown
            }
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
            guard fence.holds else { return }
            show(contents.removingCapture(id: capture.id))
            // Drops the row from every cached filter, and makes a reload that still lists it ask
            // again instead of bringing it back.
            await settle(after: .deleteCapture, mutation: .removed(captureId: capture.id))
        } catch {
            guard fence.holds else { return }
            self.error = Self.plainError(for: error, title: "Couldn’t delete lecture")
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
        guard !recorder.isCapturing else {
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
        } catch AudioRecorderService.RecordingError.microphoneDenied {
            // Trying again cannot help while the permission is off; say so and offer Settings.
            self.error = LibraryError(
                title: MicrophoneDeniedAlert.title,
                message: MicrophoneDeniedAlert.message,
                opensSettings: true
            )
            return
        } catch {
            self.error = Self.plainError(for: error, title: "Couldn’t start recording")
            return
        }

        self.plan = plan
        if let id = recorder.session?.clientId { Self.persist(plan, for: id) }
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
        rememberPlan((try? current.named(typed)) ?? current)
    }

    /// The plan for the live recording, in state and on disk, so a Stop from the Lock Screen or
    /// Action Button after this screen has gone, or orphan recovery after the process has gone,
    /// files it the same way. See `RecordingPlanStore`.
    private func rememberPlan(_ next: CapturePlan) {
        plan = next
        if let id = recorder.session?.clientId { Self.persist(next, for: id) }
    }

    /// Saved for a Stop or recovery after this screen or process has gone. A failed write is
    /// logged: this process still files the recording under `next` (the store and `plan` both hold
    /// it), and only a stop after the process has died could fall back to the suggested name.
    private static func persist(_ next: CapturePlan, for id: UUID) {
        do {
            try CaptureCoordinator.plans.save(next, for: id)
        } catch {
            murmurLog(.error, Log.app, "app",
                      "could not save this recording's folder and name: \(error.localizedDescription)")
        }
    }

    /// Switch the folder a live recording will be filed into when it finishes.
    private func applyRecordingFolder(_ filing: CaptureUpdate.Filing) {
        guard let current = plan else { return }
        let normalized: CaptureUpdate.Filing
        switch filing {
        case .folder(let id):
            normalized = .folder(id)
            MurmurPreferences.noteFolderUsed(id, in: .standard)
            if !folders.isEmpty { QuickActions.publish(folders: folders) }
        case .unfiled, .unchanged:
            normalized = .unchanged
        }
        rememberPlan(CapturePlan(title: current.title, filing: normalized))
    }

    /// Throw away the recording in progress. Confirmed already; this is the irreversible half.
    ///
    /// **Read against `finishRecording` below, which is the same function with the opposite
    /// meaning, and every line that differs is the feature.** There is no `transcribingProgress`,
    /// because nothing is transcribed. There is no `CaptureCoordinator.finish`, because that is the
    /// only thing in the app that writes a queue entry — so the capture is never enqueued, there is
    /// nothing for the outbox to drain on the next launch, and no "Waiting to upload" row to clean
    /// up later. And there is no `refresh()`: the library's rows are unchanged, because a recording
    /// in progress was never one of them.
    ///
    /// `plan` is dropped without being read. It was the title and the folder this recording was
    /// going to get, and both are now facts about nothing.
    ///
    /// **`isRecording = false` is what releases the idle-timer hold**, through the recording
    /// screen's own `onDisappear`, exactly as Stop does. The audio session and the metering ticker
    /// are released inside `recorder.discard()`; leaving any of the three held would leave the next
    /// recording unable to start, which is the one way this button could do more damage than it
    /// promises.
    ///
    /// The delete is fired into a `Task` rather than awaited, and the screen goes first. A user who
    /// has just confirmed destroying a lecture should not be made to watch a spinner over it while
    /// two `unlink` calls return — and nothing downstream depends on the file being gone: the
    /// session is already `.discarded`, so nothing can enqueue it whether the bytes have gone yet
    /// or not.
    private func discardRecording() {
        // The marker first, before anything is acknowledged or deleted: a crash, or an unlink that
        // fails, must never let orphan adoption bring this recording back. If it cannot be
        // written, nothing is discarded and the recording carries on. See `DiscardedRecordings`.
        if let live = recorder.session?.clientId, recorder.isCapturing {
            do {
                try CaptureCoordinator.discards.mark(live)
            } catch {
                murmurLog(.error, Log.app, "app",
                          "could not record a discard, so the recording continues: \(error.localizedDescription)")
                discardFailed = true
                return
            }
        }
        let clientId = recorder.discard()

        // Unconditionally, and *before* the guard. `discard()` answers nil when there is nothing
        // live, which on this path means the recording ended some other way between the tap and
        // the confirmation — and leaving the cover up would strand the user on a recording screen
        // with no recording behind it. Putting the screen away is right in both cases; only the
        // deletion below is conditional on there having been something to delete.
        isRecording = false
        isNamingRecording = false
        plan = nil

        guard let clientId else { return }
        Task { await CaptureCoordinator.shared.discardInProgress(clientId) }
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
        // This session's plan first: it is the newest choice, even if writing it to disk failed.
        // Then the store (this screen was rebuilt mid-lecture and lost its state). A recording with
        // neither still saves, under the suggested name.
        let remembered = plan
        isRecording = false
        isNamingRecording = false
        plan = nil

        guard let url, let session else { return }
        let finished = remembered ?? CaptureCoordinator.plans.plan(
            for: session.clientId,
            otherwise: CapturePlan(
                title: CaptureNaming.suggestedTitle(folderName: nil, at: session.startedAt)
            )
        )

        // Outbox first, then a background run (iOS 26: the system's progress UI, screen off) or an
        // inline pass. See `BackgroundTranscription.finish`.
        let stop = transcription.finish(recording: url, session: session, plan: finished)
        Task {
            let message = await stop.value
            guard fence.holds else { return }
            if let message {
                // The audio file is still on disk and the capture keeps its clientId, so this is
                // recoverable rather than a lost lecture (design §4).
                self.error = LibraryError(title: "Transcription paused", message: message)
            }
            await refresh()
        }
    }

    private static func matches(_ item: QueuedCapture, filter: FolderFilter) -> Bool {
        switch filter {
        case .all:
            return true
        case .unfiled:
            switch item.filing {
            case .unfiled, .unchanged: return true
            case .folder: return false
            }
        case .folder(let id):
            return item.filing == .folder(id)
        }
    }

    /// Offline, whether the failure arrived as a `URLError`, wrapped in another error, or as
    /// MurmurKit's `APIError.transport`, which keeps only the description. See `OfflineErrors`.
    private static func isOfflineError(_ error: Error) -> Bool {
        if case .transport(let detail)? = error as? APIError {
            return OfflineErrors.isOffline(transportDetail: detail)
        }
        return OfflineErrors.isOffline(error)
    }

    /// A cancelled request is nobody's error, including one MurmurKit wrapped as transport.
    private static func isCancellation(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        if let urlError = error as? URLError { return urlError.code == .cancelled }
        if case .transport(let detail)? = error as? APIError {
            return detail == URLError(.cancelled).localizedDescription
        }
        return false
    }

    private static func plainError(for error: Error, title: String) -> LibraryError {
        if isOfflineError(error) {
            return LibraryError(
                title: "You’re offline",
                message: "Check your connection and try again."
            )
        }
        if let apiError = error as? APIError {
            switch apiError {
            case .unauthorized:
                return LibraryError(
                    title: "Reconnect this iPhone",
                    message: "This iPhone isn’t authorised with Murmur. Connect it again in Settings."
                )
            case .forbidden:
                return LibraryError(
                    title: title,
                    message: "Murmur didn’t accept that request. Check your connection in Settings."
                )
            case .transport:
                return LibraryError(
                    title: "Can’t reach Murmur",
                    message: "Check your connection and pull to refresh."
                )
            case .server:
                return LibraryError(
                    title: "Can’t reach Murmur",
                    message: "Murmur is having trouble right now. Try again in a moment."
                )
            case .notConfigured:
                return LibraryError(
                    title: title,
                    message: "Murmur isn’t set up for that yet."
                )
            case .rejected:
                return LibraryError(
                    title: title,
                    message: "Murmur couldn’t complete that request. Try again in a moment."
                )
            }
        }
        if error is URLError {
            return LibraryError(
                title: "Can’t reach Murmur",
                message: "Check your connection and try again."
            )
        }
        return LibraryError(
            title: title,
            message: "Try again in a moment."
        )
    }
}

private struct LibraryError: Equatable {
    let title: String
    let message: String
    /// The alert offers to open Murmur's page in the Settings app (the microphone is off).
    var opensSettings = false
    /// The alert offers "Try again" for a move into a folder that was just made.
    var retriesMove = false
}

/// The app's one "New" dot state: a `NewNotesTracker` kept between launches.
///
/// Shared rather than Library state so any screen that opens a lecture can clear its dot. The
/// Library clears it from `CaptureCard`; another screen that pushes `CaptureDetailView` needs
/// only `.onAppear { NewNotes.shared.markSeen(capture) }` on it.
@MainActor
@Observable
final class NewNotes {
    static let shared = NewNotes()

    private static let key = "murmur.library.newNotesTracker"
    private var tracker: NewNotesTracker

    private init() {
        if let data = UserDefaults.standard.data(forKey: Self.key),
           let saved = try? JSONDecoder().decode(NewNotesTracker.self, from: data) {
            tracker = saved
        } else {
            tracker = NewNotesTracker()
        }
    }

    func isChanged(_ capture: CaptureSummary) -> Bool {
        tracker.isChanged(Self.snapshot(capture))
    }

    func markSeen(_ capture: CaptureSummary) {
        var next = tracker
        next.markSeen(Self.snapshot(capture))
        commit(next)
    }

    func observe(_ captures: [CaptureSummary]) {
        var next = tracker
        next.observe(captures.map(Self.snapshot), now: Date())
        commit(next)
    }

    private func commit(_ next: NewNotesTracker) {
        guard next != tracker else { return }
        tracker = next
        guard let data = try? JSONEncoder().encode(next) else { return }
        UserDefaults.standard.set(data, forKey: Self.key)
    }

    private static func snapshot(_ capture: CaptureSummary) -> NoteSnapshot {
        NoteSnapshot(
            id: capture.id,
            startedAt: capture.startedAt,
            settledState: settledState(capture),
            summary: capture.noteSummary
        )
    }

    /// Nil while the server is still working on it — including a regeneration, where the old
    /// notes are readable but a new version is coming. A word once notes arrive or fail.
    private static func settledState(_ capture: CaptureSummary) -> String? {
        if let failure = capture.noteFailure, !failure.isEmpty {
            return capture.hasNotes ? "newVersionFailed" : "notesFailed"
        }
        switch capture.status {
        case "generating", "transcribing", "syncing": return nil
        case "failed": return "failed"
        case "transcript_only": return capture.hasNotes ? "ready" : "transcriptOnly"
        default: return capture.hasNotes ? "ready" : nil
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
            "Rename lecture",
            isPresented: Binding(get: { capture != nil }, set: { if !$0 { capture = nil } })
        ) {
            TextField("Name", text: $title)
            Button("Cancel", role: .cancel) { capture = nil }
            Button("Save") { Task { await commit() } }
                // A courtesy, not the check — `CaptureUpdate.rename(to:)` refuses a blank name
                // whatever this button does, and the server refuses it after that.
                .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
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
            Button("Delete lecture", role: .destructive) {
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
        guard let capture else { return "Delete this lecture?" }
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
            Button("Discard lecture", role: .destructive) {
                Task { await confirm(target) }
            }
            // "Keep trying" rather than "Keep it": the honest alternative to discarding a parked
            // upload is leaving it in the outbox to be retried.
            Button("Keep trying", role: .cancel) { item = nil }
        } message: { target in
            // Two forms, because the sentence that used to stand here promised to delete "its
            // transcript", and a recording that was never transcribed has not got one. See
            // `WaitingSectionText.discardMessage`.
            Text(WaitingSectionText.discardMessage(for: target))
        }
    }

    private var title: String {
        guard let item else { return "Discard this lecture?" }
        return "Discard “\(item.payload.title)”?"
    }
}
