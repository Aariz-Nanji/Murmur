import SwiftUI
import MurmurKit

/// Making, editing and deleting folders — Settings › Folders, D · Pastel Cards (board F1).
///
/// "‹ Settings" and a 52pt "+" at the top, a 38pt title, the sentence that says what a folder is
/// for, then one group of rows: the folder's swatch, its name, what its subject does to the notes,
/// how many lectures it holds. Below it, "No folder" in lilac with a dashed outline — not a folder,
/// so it cannot be edited, but it is where every unfiled lecture is, and lilac is its colour.
///
/// Tapping a folder opens the editor (board F2). Its Drive folder and Delete are on a long press
/// and as VoiceOver actions. Every behaviour the earlier screen had is still here — create,
/// rename, recolour, change subject, delete with the warning that counts the recordings and says
/// they are kept, and the notice that says where they went.
///
/// ### One change to the library's rows per action
///
/// Every mutation here ends in `settle(_:)`, which is `LibraryView.settle(after:)` — the one place
/// that decides what a change owes the screen, driven by the table in `LibraryAction`. This screen
/// never touches the library's rows itself, so the combination that crashed the app (put the rows
/// right locally *and* ask for them to be re-read) cannot be assembled here. See `LibraryContents`.
struct FoldersView: View {

    /// Pushed from Settings ("‹ Settings"), or presented over the library when the move sheet's
    /// "New folder…" asked for one ("Done").
    enum Presentation { case pushed, sheet }

    /// A snapshot, refreshed by the library rather than re-fetched here: every mutation settles
    /// through the library, which reloads and hands this screen the new list.
    let folders: [Folder]

    var presentation: Presentation = .sheet

    /// Opens straight into the new-folder editor — for the move sheet's "New folder…", where the
    /// user has already said what they want.
    var startsCreating = false

    /// What this change owes the library. `LibraryView.settle(after:)`.
    let settle: (LibraryAction) async -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.murmurTheme) private var theme
    @Environment(\.dynamicTypeSize) private var typeSize

    @State private var deleting: Folder?
    @State private var editing: Folder?
    @State private var isCreating = false
    /// Which folder's Drive pairing is open. Pairings live on the server, not on the folder.
    @State private var pairing: Folder?
    /// Action requested from inside `FolderEditSheet`, run once the edit sheet finishes dismissing.
    @State private var pendingEditFollowUp: PendingEditFollowUp?

    private enum PendingEditFollowUp {
        case drivePairing(Folder)
        case delete(Folder)
    }

    @State private var notice: String?
    @State private var error: String?
    @State private var isWorking = false
    /// For logging a deleted folder to `CaptureMutations` under the enrolment it was deleted in.
    @State private var fence = AccountFence()

    var body: some View {
        Group {
            switch presentation {
            case .pushed:
                content
                    .background(theme.palette.ground.ignoresSafeArea())
                    .toolbar(.hidden, for: .navigationBar)
            case .sheet:
                content.murmurSheet()
            }
        }
        .sheet(item: $editing, onDismiss: {
            guard let followUp = pendingEditFollowUp else { return }
            pendingEditFollowUp = nil
            switch followUp {
            case .drivePairing(let folder): pairing = folder
            case .delete(let folder): deleting = folder
            }
        }) { folder in
            FolderEditSheet(
                folder: folder,
                onCommit: { intent in
                    Task { await commit(intent) }
                },
                onDrivePairing: { pendingEditFollowUp = .drivePairing(folder) },
                onDelete: { pendingEditFollowUp = .delete(folder) }
            )
        }
        .sheet(isPresented: $isCreating) {
            FolderEditSheet(folder: nil, usedTints: folders.map(\.displayTint)) { intent in
                Task { await commit(intent) }
            }
        }
        .sheet(item: $pairing) { folder in
            DriveFolderMappingView(folder: folder)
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
        // A real binding, not `.constant`, so a dismissal clears it.
        .alert(
            "Couldn’t finish that",
            isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })
        ) {
            Button("OK") { error = nil }
        } message: {
            Text(error ?? "")
        }
        // `onAppear` rather than an initial value for `isCreating`: presenting a sheet from a
        // sheet's own initial state is the case SwiftUI drops.
        .onAppear { if startsCreating { isCreating = true } }
    }

    // MARK: - Pieces

    private var content: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if presentation == .sheet {
                    SheetGrabHandle().frame(maxWidth: .infinity)
                }

                heading

                Text("A folder's subject shapes the notes for every lecture filed in it.")
                    .murmurText(.subtitle)
                    .foregroundStyle(theme.palette.inkFaint)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, theme.metrics.gutter + 4)
                    .padding(.top, 14)

                Group {
                    if folders.isEmpty {
                        emptyState
                    } else {
                        GroupSurface {
                            ForEach(folders.indices, id: \.self) { index in
                                if index > 0 { RowDivider().padding(.leading, 50) }
                                row(folders[index])
                            }
                        }
                    }
                }
                .padding(.top, 24)

                noFolderRow
                    .padding(.top, 20)

                if let notice {
                    GroupFootnote(notice)
                        .padding(.top, 18)
                }

                GroupFootnote(Self.subjectNote)
                    .padding(.top, notice == nil ? 14 : 8)

                Color.clear.frame(height: 40)
            }
        }
        .scrollIndicators(.hidden)
    }

    private var heading: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                switch presentation {
                case .pushed: BackPill(title: "Settings") { dismiss() }
                case .sheet: DonePill { dismiss() }
                }
                Spacer(minLength: 8)
                RoundIconControl(
                    systemImage: "plus", accessibilityLabel: "New folder", isEnabled: !isWorking
                ) {
                    isCreating = true
                }
            }
            .padding(.horizontal, theme.metrics.gutter)

            Text("Folders")
                .murmurText(.libraryTitle)
                .foregroundStyle(theme.palette.ink)
                .padding(.horizontal, theme.metrics.gutter + 4)
                .accessibilityAddTraits(.isHeader)
        }
        .padding(.top, presentation == .pushed ? 6 : 0)
    }

    /// One folder, in fixed lanes: swatch, name and subject, count, chevron.
    private func row(_ folder: Folder) -> some View {
        let palette = theme.palette

        return Button {
            editing = folder
        } label: {
            HStack(spacing: 14) {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(palette.fill(for: folder.displayTint))
                    .frame(width: 28, height: 28)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    Text(folder.name)
                        .murmurText(.row)
                        .foregroundStyle(palette.ink)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(Self.subjectLine(folder.subject))
                        .murmurText(.footnote)
                        .foregroundStyle(palette.inkQuiet)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Text("\(folder.captureCount)")
                    .murmurText(.cardMeta)
                    .foregroundStyle(palette.inkQuiet)

                Image(systemName: "chevron.right")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(palette.inkQuiet)
                    .accessibilityHidden(true)
            }
            .padding(.vertical, 12)
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity, minHeight: 60)
            .contentShape(Rectangle())
        }
        .buttonStyle(RowPress())
        .contextMenu { actions(folder) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(folder.name)
        .accessibilityValue(
            "\(Self.subjectLine(folder.subject)), \(Self.countText(folder.captureCount)), \(colourDescription(folder))"
        )
        .accessibilityHint("Opens the folder editor")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(named: DriveExportText.driveFolderMenuItem) { pairing = folder }
        .accessibilityAction(named: "Delete folder") { deleting = folder }
    }

    @ViewBuilder
    private func actions(_ folder: Folder) -> some View {
        Button { editing = folder } label: {
            Label("Edit name, colour and subject", systemImage: "pencil")
        }
        Button { pairing = folder } label: {
            Label(DriveExportText.driveFolderMenuItem, systemImage: "externaldrive")
        }
        Divider()
        Button(role: .destructive) { deleting = folder } label: {
            Label("Delete", systemImage: "trash")
        }
    }

    /// "No folder": lilac, dashed, not editable. Lilac is never offered to a folder; it means this.
    private var noFolderRow: some View {
        let shape = RoundedRectangle(cornerRadius: PastelMetrics.controlRadius, style: .continuous)
        return HStack(spacing: 14) {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(theme.palette.fill(for: .none))
                .frame(width: 28, height: 28)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("No folder")
                    .murmurText(.row)
                    .foregroundStyle(theme.palette.ink)
                Text("General notes · always lilac")
                    .murmurText(.footnote)
                    .foregroundStyle(theme.palette.inkQuiet)
            }
            Spacer(minLength: 8)
        }
        .padding(.vertical, 12)
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity, minHeight: 60, alignment: .leading)
        .overlay(
            shape.strokeBorder(
                theme.palette.stagePending,
                style: StrokeStyle(lineWidth: 1.5, dash: PastelMetrics.dash)
            )
        )
        .padding(.horizontal, theme.metrics.gutter)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Lectures you haven't filed. Not a folder, so it can't be edited.")
    }

    /// Spoken, because the colour is the one thing on this row a screen reader cannot get from
    /// the text.
    private func colourDescription(_ folder: Folder) -> String {
        let name = FolderEditSheet.name(of: folder.displayTint)
        return folder.hasChosenTint ? "\(name), chosen" : "\(name), automatic"
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("No folders yet")
                .murmurText(.sheetTitle)
                .foregroundStyle(theme.palette.ink)
            Text("Make one with +, then file lectures into it from the library: touch and hold a lecture and choose Move to folder.")
                .murmurText(.body)
                .foregroundStyle(theme.palette.inkMuted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, theme.metrics.gutter + 4)
    }

    // MARK: - Wording

    private static func countText(_ count: Int) -> String {
        count == 1 ? "1 lecture" : "\(count) lectures"
    }

    /// "Maths notes", "No subject · general notes".
    static func subjectLine(_ subject: FolderSubject?) -> String {
        guard let subject else { return "No subject · general notes" }
        return "\(subject.displayName) notes"
    }

    private static let subjectNote =
        "To change a lecture's subject, move it to another folder. Notes already written keep their shape until you regenerate them."

    /// What deleting this folder will do, said **before** it happens — built on `captureCount`,
    /// because a warning that arrives with the result is not a warning.
    private static func folderDeletionWarning(for folder: Folder) -> String {
        switch folder.captureCount {
        case 0:
            return "This folder is empty, so nothing else changes."
        case 1:
            return "The lecture in it is kept — it moves to No folder. Only the folder is deleted."
        default:
            return "The \(folder.captureCount) lectures in it are kept — they move to No folder. Only the folder is deleted."
        }
    }

    // MARK: - Actions

    private func makeClient() -> MurmurAPIClient? {
        guard let key = DeviceEnrolment.deviceKey else { return nil }
        return MurmurAPIClient(baseURL: DeviceEnrolment.baseURL, deviceKey: key)
    }

    /// Make or edit a folder, as one request either way. The request is built here rather than in
    /// the sheet: `intent.tinting(was:)` and `intent.subjecting(was:)` compare against what the
    /// folder came in with and answer `.unchanged` when the user did not touch them, which is what
    /// stops a rename resetting either. See `FolderUpdate`.
    private func commit(_ intent: FolderEditIntent) async {
        guard !isWorking, let client = makeClient() else { return }
        isWorking = true
        defer { isWorking = false }

        do {
            guard let folder = intent.folder else {
                let made = try await client.createFolder(name: intent.name, tint: intent.tint.tint, subject: intent.subject)
                notice = "Made “\(made.name)”. Move lectures into it from the library."
                await settle(.createFolder)
                return
            }

            guard let update = try FolderUpdate.forEdit(
                name: intent.name,
                renamed: intent.name != folder.name,
                tinting: intent.tinting(was: folder),
                subjecting: intent.subjecting(was: folder)
            ) else { return }

            _ = try await client.updateFolder(id: folder.id, update)
            notice = nil
            await settle(.editFolder)
        } catch {
            self.error = Self.plainError(for: error)
        }
    }

    private func remove(_ folder: Folder) async {
        deleting = nil
        guard let client = makeClient() else { return }
        do {
            let result = try await client.deleteFolder(id: folder.id)
            // Before `settle`, which drains the log: the Library's cached lists unfile this
            // folder's lectures and keep every other row.
            fence.post(.folderRemoved(folderId: folder.id))
            notice = result.unfiled == 0
                ? "Deleted “\(folder.name)”."
                : "Deleted “\(folder.name)”. \(Self.countText(result.unfiled)) moved to No folder."
            await settle(.deleteFolder)
        } catch {
            self.error = Self.plainError(for: error)
        }
    }

    private static func plainError(for error: Error) -> String {
        if case .transport(let detail)? = error as? APIError,
           OfflineErrors.isOffline(transportDetail: detail) {
            return "You’re offline. Check your connection and try again."
        }
        if OfflineErrors.isOffline(error) {
            return "You’re offline. Check your connection and try again."
        }
        if let apiError = error as? APIError {
            switch apiError {
            case .unauthorized:
                return "This iPhone isn’t authorised with Murmur. Connect it again in Settings."
            case .forbidden:
                return "Murmur didn’t accept that request. Check your connection in Settings."
            case .transport:
                return "Can’t reach Murmur. Check your connection and try again."
            case .server:
                return "Murmur is having trouble right now. Try again in a moment."
            case .notConfigured:
                return "Murmur isn’t set up for that yet."
            case .rejected:
                return "Murmur couldn’t complete that request. Try again in a moment."
            }
        }
        if error is URLError {
            return "Can’t reach Murmur. Check your connection and try again."
        }
        return "Try again in a moment."
    }
}

#Preview("Folders") {
    NavigationStack {
        FoldersView(
            folders: [
                Folder(id: "3f1c0b7e-5c2a-4f9d-9a3b-1d2e3f4a5b6c", name: "Physics",
                       captureCount: 12, createdAt: .now, updatedAt: .now),
                Folder(id: "8a4a1c2b-3d5e-4f7a-9b0c-1d2e3f4a5b6c", name: "Fluid Mechanics",
                       tint: .rose, captureCount: 4, createdAt: .now, updatedAt: .now),
            ],
            presentation: .pushed,
            settle: { _ in }
        )
    }
}
