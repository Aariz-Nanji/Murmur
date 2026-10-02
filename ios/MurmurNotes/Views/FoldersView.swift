import SwiftUI
import MurmurKit

/// Making, editing and deleting folders.
///
/// Built to the approved design (Paper file `Murmur-UI`, page "Main ui"): a 46pt title with a Done
/// pill opposite, a line saying what the screen is holding, then one row per folder over a
/// full-width accent button. Drawn entirely through `\.murmurTheme`; there is no colour literal in
/// this file.
///
/// It replaces a `List` of system rows with swipe actions and an `.alert` containing a `TextField`.
/// What that cost, and why the redesign is not only cosmetic: a system alert cannot show a colour,
/// so there was nowhere to *put* the tint picker; and swipe actions are invisible until you swipe,
/// which on a screen whose entire purpose is editing meant the editing was hidden. Every behaviour
/// that screen had is still here — create, rename, delete, the warning that counts the recordings
/// and promises they are kept, and the notice that says where they went.
///
/// ### There is no "Unfiled" row
///
/// On request, and consistent with the library, whose Unfiled chip is gone for the same reason.
/// Unfiled is not a folder — it cannot be renamed, coloured or deleted — so a row for it on a
/// screen of folders would be a row where every action is disabled. `FolderFilter.unfiled` is
/// untouched in the model; this is a decision about what to draw.
///
/// ### One change to the library's rows per action
///
/// Every mutation here ends in `settle(_:)`, which is `LibraryView.settle(after:)` — the one place
/// that decides what a change owes the screen, driven by the table in `LibraryAction`. This sheet
/// never touches the library's rows itself, so the combination that crashed the app (put the rows
/// right locally *and* ask for them to be re-read) cannot be assembled here. See `LibraryContents`.
struct FoldersView: View {

    /// A snapshot, refreshed by the library rather than re-fetched here.
    ///
    /// Passed by value with the parent owning the truth: every mutation below settles through the
    /// library, which reloads and rebuilds this sheet with the new list. One fetch path, the same
    /// one the rest of the app uses, rather than a second copy of the folder list that can disagree
    /// with the chip row behind this sheet.
    let folders: [Folder]

    /// Opens straight into the new-folder sheet.
    ///
    /// For one caller: the move sheet's "New folder…" row. Somebody who tapped that has already
    /// said what they want, and landing them on a list with a button to press again is a tap they
    /// have already made. The old folder manager put a name field at the top of the screen, so this
    /// preserves that flow rather than being a new idea.
    var startsCreating = false

    /// What this change owes the library. `LibraryView.settle(after:)`, handed in so the decision
    /// stays in the one place that makes it.
    let settle: (LibraryAction) async -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.murmurTheme) private var theme

    /// Optional-as-presentation, the shape the rest of the app uses: one piece of state says both
    /// whether to show the dialog and what it is about, so it cannot name one folder while deleting
    /// another.
    @State private var deleting: Folder?
    /// Which folder the edit sheet is about. `editing == .some(nil)` would be unrepresentable, so
    /// "new folder" is its own flag rather than a nested optional nobody can read.
    @State private var editing: Folder?
    @State private var isCreating = false

    @State private var notice: String?
    @State private var error: String?
    @State private var isWorking = false

    var body: some View {
        ZStack {
            scrollingFolders

            VStack(spacing: 0) {
                Spacer(minLength: 0)
                newFolderButton
            }
        }
        .murmurSheet()
        // A sheet over a sheet, which is fine here in a way it is not in the library: this one
        // stays on screen underneath rather than being dismissed in the same turn as the second is
        // presented. See `LibraryView`'s note on `onDismiss` for the case that does not work.
        .sheet(item: $editing) { folder in
            FolderEditSheet(folder: folder) { intent in
                Task { await commit(intent) }
            }
        }
        .sheet(isPresented: $isCreating) {
            FolderEditSheet(folder: nil) { intent in
                Task { await commit(intent) }
            }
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
            // Named rather than "Cancel", because at the moment of reading it the question is about
            // the folder, not about the dialog.
            Button("Keep it", role: .cancel) { deleting = nil }
        } message: { folder in
            Text(Self.folderDeletionWarning(for: folder))
        }
        // A real binding, not `.constant`: a constant binding throws away the `false` SwiftUI
        // writes when an alert goes away, so the condition stays true and the alert comes straight
        // back. The library carries the same fix for the same reason.
        .alert(
            "Something went wrong",
            isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })
        ) {
            Button("OK") { error = nil }
        } message: {
            Text(error ?? "")
        }
        // `onAppear` rather than an initial value for `isCreating`, because presenting a sheet from
        // a sheet's own initial state is the case SwiftUI drops: this one is still animating in when
        // the second is asked for. A turn later it is an ordinary presentation.
        .onAppear { if startsCreating { isCreating = true } }
    }

    // MARK: - Pieces

    private var scrollingFolders: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                SheetGrabHandle()
                    .frame(maxWidth: .infinity)

                ScreenHeading(title: "Folders", subtitle: subtitle) { dismiss() }
                    .padding(.bottom, 26)

                if folders.isEmpty {
                    emptyState
                } else {
                    VStack(spacing: 4) {
                        ForEach(folders) { folder in
                            row(folder)
                        }
                    }
                }

                if let notice {
                    GroupFootnote(notice)
                        .padding(.top, 18)
                }

                GroupFootnote(Self.deletionNote)
                    .padding(.top, notice == nil ? 18 : 10)

                // Room for the button and its fade to sit over, so the last folder is reachable
                // rather than permanently half-hidden.
                Color.clear.frame(height: 108)
            }
        }
        .scrollIndicators(.hidden)
    }

    /// "4 folders · 28 recordings filed".
    ///
    /// The second half is the number the user cannot get anywhere else: the library's chips say how
    /// many folders there are simply by existing, but how much of the library is actually filed is
    /// only ever the sum of these counts. Counted from `captureCount`, which comes from the server
    /// — the phone cannot derive it, because the capture list is paged and the counts are not.
    private var subtitle: String? {
        // Nil rather than "0 folders · 0 recordings filed", which would say the same thing as the
        // empty state directly underneath it, twice, in two different registers.
        guard !folders.isEmpty else { return nil }

        let filed = folders.reduce(0) { $0 + $1.captureCount }
        let folderPart = folders.count == 1 ? "1 folder" : "\(folders.count) folders"
        let filedPart = filed == 1 ? "1 recording filed" : "\(filed) recordings filed"
        return "\(folderPart) · \(filedPart)"
    }

    /// One folder, in fixed lanes.
    ///
    /// The swatch lane and the trailing lane are fixed widths — `metrics.swatch` and
    /// `metrics.rowAction` — with the name taking whatever is left. Laid out with spacing alone,
    /// the middle column's width would vary per row and the swatches and the `⋯` would stop lining
    /// up down the list, which is the difference between a table and a stack of similar things.
    private func row(_ folder: Folder) -> some View {
        let palette = theme.palette

        return Button {
            editing = folder
        } label: {
            HStack(spacing: 14) {
                TintSwatch(tint: folder.displayTint, isSelected: false)
                    .frame(width: theme.metrics.swatch)

                VStack(alignment: .leading, spacing: 2) {
                    Text(folder.name)
                        .murmurText(.row)
                        .foregroundStyle(palette.ink)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)

                    Text(Self.countText(folder.captureCount))
                        .murmurText(.microMuted)
                        .foregroundStyle(palette.inkMuted)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                // Reserved, and drawn as nothing. The menu is an overlay — it has to be, or its
                // taps would go to the row's own button — and an overlay takes no space unless the
                // layout gives it some, which is what keeps the name from running underneath it.
                Color.clear.frame(width: theme.metrics.rowAction, height: 1)
            }
            .padding(.vertical, 12)
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay(alignment: .trailing) { overflow(folder) }
        // The same three actions by long press, because the `⋯` is discoverable and the long press
        // is what a user who knows iOS reaches for first. The library's cards offer both too.
        .contextMenu { actions(folder) }
        .padding(.horizontal, theme.metrics.gutter - 14)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(folder.name)
        .accessibilityValue(
            "\(Self.countText(folder.captureCount)), \(colourDescription(folder))"
        )
        .accessibilityHint("Opens the folder editor")
    }

    private func overflow(_ folder: Folder) -> some View {
        Menu {
            actions(folder)
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(theme.palette.inkMuted)
                .frame(width: theme.metrics.rowAction, height: theme.metrics.rowAction)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("More actions for \(folder.name)")
    }

    @ViewBuilder
    private func actions(_ folder: Folder) -> some View {
        Button { editing = folder } label: {
            Label("Edit name and colour", systemImage: "pencil")
        }
        Divider()
        Button(role: .destructive) { deleting = folder } label: {
            Label("Delete", systemImage: "trash")
        }
    }

    /// Spoken, because the colour is the one thing on this row that a screen reader cannot get from
    /// the text. Says whether it was chosen as well as which it is: "Sage, chosen" and "Sage,
    /// automatic" are the difference between a colour that will stay and one that is derived.
    private func colourDescription(_ folder: Folder) -> String {
        let name = FolderEditSheet.name(of: folder.displayTint)
        return folder.hasChosenTint ? "\(name), chosen" : "\(name), automatic"
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("No folders yet")
                .murmurText(.sheetTitle)
                .foregroundStyle(theme.palette.ink)
            Text("Make one below, then file recordings into it from the library — tap ⋯ on a recording and choose Move to folder.")
                .murmurText(.body)
                .foregroundStyle(theme.palette.inkMuted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, theme.metrics.gutter)
        .padding(.top, 8)
    }

    /// The accent button, pinned to the screen rather than to the content, over the fade.
    private var newFolderButton: some View {
        ZStack(alignment: .bottom) {
            BottomFade()
                .allowsHitTesting(false)

            WideAccentButton(
                title: "New folder", systemImage: "folder.badge.plus", isDisabled: isWorking
            ) {
                isCreating = true
            }
            .padding(.horizontal, theme.metrics.gutter)
            .padding(.bottom, 10)
        }
    }

    // MARK: - Wording

    private static func countText(_ count: Int) -> String {
        count == 1 ? "1 recording" : "\(count) recordings"
    }

    /// The promise the delete dialog makes, kept on screen even when no dialog is open — it is the
    /// one thing about this screen that is not obvious, and finding it out from the dialog is
    /// finding it out one tap before it is too late.
    private static let deletionNote =
        "Deleting a folder keeps the recordings in it. They move to Unfiled."

    /// What deleting this folder will do, said **before** it happens.
    ///
    /// Built on `captureCount` from `GET /api/folders` rather than on the `unfiled` count the delete
    /// comes back with, because a warning that arrives with the result is not a warning. The
    /// emphasis is on what survives: a cascade here would take a term of lectures with their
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

    private func makeClient() -> MurmurAPIClient? {
        guard let key = DeviceEnrolment.deviceKey else { return nil }
        return MurmurAPIClient(baseURL: DeviceEnrolment.baseURL, deviceKey: key)
    }

    /// Make or edit a folder, as one request either way.
    ///
    /// **The request is built here rather than in the sheet**, and the reason is the line marked
    /// below. `intent.tinting(was:)` compares the picked colour against the one the folder came in
    /// with and answers `.unchanged` when the user did not touch it — which writes no `tint` key at
    /// all, which is what stops a rename resetting a colour the user chose. A sheet that built its
    /// own `FolderUpdate` from its own `@State` would have nothing to compare against. See
    /// `FolderUpdate`.
    private func commit(_ intent: FolderEditIntent) async {
        guard !isWorking, let client = makeClient() else { return }
        isWorking = true
        defer { isWorking = false }

        do {
            guard let folder = intent.folder else {
                let made = try await client.createFolder(name: intent.name, tint: intent.tint.tint, subject: intent.subject)
                notice = "Made “\(made.name)”. Move recordings into it from the library."
                await settle(.createFolder)
                return
            }

            let tinting = intent.tinting(was: folder)
            let subjecting = intent.subjecting(was: folder)
            let renamed = intent.name != folder.name

            // Each path through a validating factory rather than one memberwise initialiser with
            // two optionals in it. `.rename(to:)` is the one that guarantees no `tint` key; making
            // that guarantee depend on a `nil` computed three lines earlier is how it gets lost.
            let update: FolderUpdate
            switch (renamed, tinting, subjecting) {
            case (true, .unchanged, .unchanged): update = try FolderUpdate.rename(to: intent.name)
            case (true, _, _):
                update = try FolderUpdate.edit(name: intent.name, tinting: tinting, subjecting: subjecting)
            case (false, .unchanged, .unchanged):
                // Nothing was edited. Not an error and not a request: the server answers an empty
                // patch `400`, and there is nothing to tell the user about a Save that changed
                // nothing.
                return
            case (false, _, _): update = try FolderUpdate.recolour(tinting, subjecting: subjecting)
            }

            _ = try await client.updateFolder(id: folder.id, update)
            notice = nil
            await settle(.editFolder)
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func remove(_ folder: Folder) async {
        deleting = nil
        guard let client = makeClient() else { return }
        do {
            let result = try await client.deleteFolder(id: folder.id)
            // Says where they went, not how many were destroyed. The count comes from the server so
            // it is the number that actually moved, and it confirms the promise the dialog made a
            // moment ago rather than restating it.
            notice = result.unfiled == 0
                ? "Deleted “\(folder.name)”."
                : "Deleted “\(folder.name)”. \(Self.countText(result.unfiled)) moved to Unfiled."
            await settle(.deleteFolder)
        } catch {
            self.error = error.localizedDescription
        }
    }
}

#Preview("Folders") {
    Color.clear.sheet(isPresented: .constant(true)) {
        FoldersView(
            folders: [
                Folder(id: "3f1c0b7e-5c2a-4f9d-9a3b-1d2e3f4a5b6c", name: "Physics",
                       captureCount: 12, createdAt: .now, updatedAt: .now),
                Folder(id: "8a4a1c2b-3d5e-4f7a-9b0c-1d2e3f4a5b6c", name: "Fluid Mechanics",
                       tint: .rose, captureCount: 4, createdAt: .now, updatedAt: .now),
                Folder(id: "9b5b2d3c-4e6f-4a8b-ac1d-2e3f4a5b6c7d", name: "Thermodynamics",
                       captureCount: 1, createdAt: .now, updatedAt: .now),
                Folder(id: "a1b2c3d4-5e6f-4a8b-ac1d-2e3f4a5b6c7d", name: "Michaelmas seminars",
                       tint: .slate, captureCount: 0, createdAt: .now, updatedAt: .now),
            ],
            settle: { _ in }
        )
    }
}
