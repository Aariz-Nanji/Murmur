import MurmurKit
import SwiftUI

/// The Library window in Design D · Pastel Cards.
///
/// Two layouts over one model. With no lecture open, **Home**: the sidebar and a full-width
/// masonry grid of cards under an in-progress strip. With a lecture open, the grid narrows to a
/// 388pt **card column** beside a dark **reading pane**.
///
/// A plain `HStack` of hand-drawn panes rather than a `NavigationSplitView`. D's sidebar is a
/// flat `#1C1C1C` at a fixed 232pt with its own rounded selection, the card column is not a split
/// column, and the reading pane carries its own toolbar row; the split view's material, accent
/// selection and titlebar toolbar are each something D draws differently. The cost is the
/// draggable sidebar divider, which D does not draw. Keyboard and VoiceOver paths are kept by
/// making every row and card a focusable button.
///
/// Dark only: the window is pinned to Dark Aqua here, so the titlebar, scrollers and any system
/// control drawn inside (the Drive sheets, context menus) match the charcoal ground whatever the
/// system appearance is.
///
/// `public` because `WindowPresenter` builds it.
public struct LibraryWindow: View {

    private let model: LibraryModel
    /// Recordings still on this Mac, for the in-progress strip. Read inside `body`, so the strip
    /// follows `AppState.waitingMeetings` as it changes.
    private let waiting: @MainActor () -> [QueuedCapture]
    private let refreshWaiting: @MainActor () async -> Void
    /// The Drive export's model, shared with Settings and the menu command.
    @Bindable private var drive: DriveSettingsModel

    @State private var showsSingleExport = false
    /// The folder a sidebar "Drive folder…" or "Export Folder…" is about.
    @State private var folderSheet: FolderSheet?
    /// Hides the sidebar and card column while reading so the note fills the window.
    @State private var isReadingExpanded = false

    private struct FolderSheet: Identifiable {
        enum Kind { case pairing, export }
        let kind: Kind
        let folder: Folder
        var id: String { "\(kind)-\(folder.id)" }
    }

    /// The app passes only the model. The other three default to the app's own state and exist
    /// so the window can be drawn over fixtures, with no keychain, outbox or network behind it.
    public init(
        model: LibraryModel,
        drive: DriveSettingsModel = .shared,
        waiting: @escaping @MainActor () -> [QueuedCapture] = { AppState.shared.waitingMeetings },
        refreshWaiting: @escaping @MainActor () async -> Void = { await AppState.shared.refreshWaiting() }
    ) {
        self.model = model
        self.drive = drive
        self.waiting = waiting
        self.refreshWaiting = refreshWaiting
    }

    public var body: some View {
        GeometryReader { proxy in
            let layout = LibraryPaneLayout.resolve(
                windowWidth: proxy.size.width,
                hasSelection: model.selectedCaptureId != nil,
                isReadingExpanded: isReadingExpanded
            )
            HStack(spacing: 0) {
                if layout.showsSidebar {
                    FolderSidebar(
                        rows: model.sidebarRows,
                        unfiledRow: model.unfiledRow,
                        state: model.folders,
                        selection: model.selection,
                        connection: connection,
                        onSelect: select,
                        onRetry: { Task { await model.reloadFolders() } },
                        exportFooter: drive.sidebarFooter,
                        onExportFooter: { drive.librarySheet = .progress },
                        onDriveFolder: { id in openFolderSheet(.pairing, id) },
                        onExportFolder: { id in openFolderSheet(.export, id) }
                    )
                }

                if model.selectedCaptureId == nil {
                    HomeGrid(
                        heading: model.listHeading,
                        folderTitle: model.selection == .all ? nil : model.listHeading.title,
                        folderSubject: selectedFolderSubject,
                        captures: model.captures,
                        // Recordings waiting on this Mac are not filed anywhere the window knows of,
                        // so they show in the whole library and under Unfiled, not inside a folder.
                        waiting: waitingHere,
                        folderName: { model.folderName(for: $0) },
                        folderTint: { model.folderTint(for: $0) },
                        onOpen: open,
                        onReadTranscript: openTranscript,
                        onRetry: { Task { await model.reloadCaptures() } },
                        onConnect: connect,
                        onShowAll: { select(.all) }
                    )
                } else {
                    if layout.showsCardColumn {
                        CardColumn(
                            heading: model.listHeading,
                            folderSubject: selectedFolderSubject,
                            captures: model.captures,
                            selectedCaptureId: model.selectedCaptureId,
                            folderName: { model.folderName(for: $0) },
                            folderTint: { model.folderTint(for: $0) },
                            onOpen: open,
                            onRetry: { Task { await model.reloadCaptures() } },
                            onConnect: connect
                        )
                    }
                    readingPane(layout: layout)
                }
            }
        }
        .frame(
            minWidth: LibraryPaneLayout.minimumSize.width,
            minHeight: LibraryPaneLayout.minimumSize.height
        )
        .background(LibraryPalette.charcoal)
        .ignoresSafeArea()
        .background(DarkWindowAppearance())
        .background(TitlebarAboveContent())
        .preferredColorScheme(.dark)
        // Picks up an export that was going when Murmur quit: exports advance only while the app
        // is open.
        .task { await drive.refresh() }
        .task { await refreshWaiting() }
        // The Mac's account or its Google Drive changed (in Settings, while this window stayed
        // open): a folder sheet or export popover opened for the one before goes with it, and so
        // do the open lecture's Drive locations. The model dismisses `librarySheet` itself.
        .onChange(of: drive.accountGeneration) {
            folderSheet = nil
            showsSingleExport = false
            model.driveAccountChanged()
        }
        .sheet(item: $drive.librarySheet) { which in
            DriveExportFlow(
                model: drive, lectureCount: nil, startsWithProgress: which == .progress,
                onClose: { drive.librarySheet = nil }
            )
        }
        .sheet(item: $folderSheet) { sheet in
            switch sheet.kind {
            case .pairing:
                FolderPairingSheet(model: drive, folder: sheet.folder) { folderSheet = nil }
            case .export:
                FolderExportSheet(model: drive, folder: sheet.folder) { folderSheet = nil }
            }
        }
    }

    // MARK: - Reading pane

    private func readingPane(layout: LibraryPaneLayout) -> some View {
        ReadingPane(
            detail: model.detail,
            folderName: model.folderName(for: openFolderId),
            folderSubject: folderSubject(for: openFolderId),
            tint: model.folderTint(for: openFolderId),
            isShowingTranscript: model.isShowingTranscript,
            transcript: model.transcript,
            canRegenerate: model.canRegenerate,
            isWritingNotes: model.isWritingNotes,
            regenerationNote: model.regeneration.note,
            fallbackTitle: model.captures.value?.first { $0.id == model.selectedCaptureId }?.title,
            paneToggleLabel: layout.toggleLabel,
            usesCompactToolbar: layout.usesCompactToolbar,
            clearsTrafficLights: !layout.showsSidebar && !layout.showsCardColumn,
            onToggleReadingExpanded: { isReadingExpanded.toggle() },
            onShowTranscript: { model.isShowingTranscript = $0 },
            onRegenerate: { Task { await model.regenerate() } },
            onRetry: { Task { await model.select(captureId: model.selectedCaptureId) } },
            onConnect: connect,
            onClose: {
                isReadingExpanded = false
                Task { await model.select(captureId: nil) }
            },
            exportControl: { exportControl(compact: layout.usesCompactToolbar) }
        )
    }

    /// The open lecture's folder: from the loaded note, or from its card while the note loads, so
    /// the pane is already in the right pastel before the fetch answers.
    private var openFolderId: String? {
        if let detail = model.detail.value { return detail.folderId }
        return model.captures.value?.first { $0.id == model.selectedCaptureId }?.folderId
    }

    private func folderSubject(for folderId: String?) -> FolderSubject? {
        guard let folderId else { return nil }
        return model.folders.value?.first { $0.id == folderId }?.subject
    }

    private var selectedFolderSubject: FolderSubject? {
        guard case .folder(let id) = model.selection else { return nil }
        return folderSubject(for: id)
    }

    /// Shown only with a lecture loaded: with none there is nothing for it to export, and
    /// exporting everything is the menu command's and Settings' job.
    @ViewBuilder
    private func exportControl(compact: Bool) -> some View {
        if let detail = model.detail.value {
            Group {
                if compact {
                    RoundedControl(
                        systemImage: "square.and.arrow.up",
                        label: DriveExportText.exportToolbarButton
                    ) { showsSingleExport = true }
                } else {
                    LibraryToolbarButton(
                        title: DriveExportText.exportToolbarButton, systemImage: "square.and.arrow.up"
                    ) { showsSingleExport = true }
                }
            }
            .help(DriveExportText.exportToDriveMenuItem)
            .popover(isPresented: $showsSingleExport, arrowEdge: .bottom) {
                SingleExportPopover(
                    drive: drive, library: model, captureId: detail.id, title: detail.title
                )
            }
        }
    }

    // MARK: - Actions

    private var waitingHere: [QueuedCapture] {
        switch model.selection {
        case .all, .unfiled: return waiting()
        case .folder: return []
        }
    }

    /// Choosing a slice of the library. Choosing the one already showing closes the open lecture,
    /// which is how a sidebar click gets back to Home.
    private func select(_ selection: LibrarySelection) {
        Task {
            if selection == model.selection {
                if model.selectedCaptureId != nil { await model.select(captureId: nil) }
            } else {
                await model.select(selection)
            }
        }
    }

    private func open(_ captureId: String) {
        guard captureId != model.selectedCaptureId else { return }
        Task { await model.select(captureId: captureId) }
    }

    /// A strip card's "Read transcript": the lecture, with its transcript showing. The toggle is
    /// set after the selection, which resets it, and only if that lecture is still the open one.
    private func openTranscript(_ captureId: String) {
        Task {
            await model.select(captureId: captureId)
            if model.selectedCaptureId == captureId, model.transcript.isAvailable {
                model.isShowingTranscript = true
            }
        }
    }

    /// What the sidebar's status card says is wrong, read from whichever list failed.
    private var connection: LibraryStateText.Failure.Kind? {
        let failure: String?
        if case .failed(let message) = model.captures {
            failure = message
        } else if case .failed(let message) = model.folders {
            failure = message
        } else {
            failure = nil
        }
        guard let failure else { return nil }
        return LibraryStateText.failure(
            message: failure, isNotConnected: LibraryModel.isNotConnected(failure)).kind
    }

    /// "Connect this Mac…" goes to Settings › Sync & Drive, where this Mac is registered.
    private func connect() {
        SettingsNavigation.shared.tab = .syncAndDrive
        WindowPresenter.settings.show()
    }

    private func openFolderSheet(_ kind: FolderSheet.Kind, _ folderId: String) {
        guard let folder = model.folders.value?.first(where: { $0.id == folderId }) else { return }
        folderSheet = FolderSheet(kind: kind, folder: folder)
    }
}

/// Which panes of the Library window are visible for a given window width and reading state.
struct LibraryPaneLayout: Equatable, Sendable {
    static let minimumSize = CGSize(width: 820, height: 600)
    /// Room needed for the full reading-pane toolbar (toggle, Note | Transcript, Export, the long
    /// writing-state Regenerate label, and Close) in Google Sans Flex without clipping.
    static let minReadingPaneWidthForFullToolbar: CGFloat = 620
    /// Below this width (`232 + 388 + 620 = 1240pt`), the card column collapses automatically so
    /// the reading pane keeps enough room for its toolbar and text.
    static let cardColumnAutoCollapseWidth: CGFloat =
        LibraryMetrics.sidebarWidth + LibraryMetrics.cardColumnWidth + minReadingPaneWidthForFullToolbar

    let showsSidebar: Bool
    let showsCardColumn: Bool
    let cardColumnAutoCollapsed: Bool
    let isReadingExpanded: Bool
    /// True when the reading pane is narrower than the full toolbar requires (e.g. 820pt with
    /// the sidebar visible), switching Export to an icon-only 40pt control.
    let usesCompactToolbar: Bool

    /// Names the panes that the leading toggle will actually hide or bring back.
    var toggleLabel: String {
        switch (cardColumnAutoCollapsed, isReadingExpanded) {
        case (false, false): return "Hide sidebar and lectures"
        case (false, true): return "Show sidebar and lectures"
        case (true, false): return "Hide sidebar"
        case (true, true): return "Show sidebar"
        }
    }

    static func resolve(
        windowWidth: CGFloat,
        hasSelection: Bool,
        isReadingExpanded: Bool
    ) -> LibraryPaneLayout {
        guard hasSelection else {
            return LibraryPaneLayout(
                showsSidebar: true,
                showsCardColumn: false,
                cardColumnAutoCollapsed: false,
                isReadingExpanded: false,
                usesCompactToolbar: false
            )
        }
        let autoCollapsed = windowWidth < cardColumnAutoCollapseWidth
        let showsSidebar = !isReadingExpanded
        let showsCardColumn = !isReadingExpanded && !autoCollapsed
        let readingWidth = windowWidth
            - (showsSidebar ? LibraryMetrics.sidebarWidth : 0)
            - (showsCardColumn ? LibraryMetrics.cardColumnWidth : 0)
        return LibraryPaneLayout(
            showsSidebar: showsSidebar,
            showsCardColumn: showsCardColumn,
            cardColumnAutoCollapsed: autoCollapsed,
            isReadingExpanded: isReadingExpanded,
            usesCompactToolbar: readingWidth < minReadingPaneWidthForFullToolbar
        )
    }
}

/// Keeps the window's own titlebar (the traffic lights) in front of the Library's content.
///
/// The Library draws under a transparent titlebar (`.fullSizeContentView`). With the content
/// installed through `contentViewController`, AppKit leaves the hosting view *after* the titlebar
/// container in the frame view's subviews, so the charcoal panes paint over the close, minimise
/// and zoom buttons: present, enabled, and invisible. Re-sorting the frame's subviews puts the
/// titlebar last, which is where a full-size content window normally has it. Sorting is public
/// API and moves nothing if the order is already right.
private struct TitlebarAboveContent: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { Probe() }
    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class Probe: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            // After this pass: the content view is still being installed while this runs.
            DispatchQueue.main.async { [weak self] in
                guard let frame = self?.window?.contentView?.superview else { return }
                frame.sortSubviews({ first, second, _ in
                    let firstIsTitlebar = first.className.contains("Titlebar")
                    let secondIsTitlebar = second.className.contains("Titlebar")
                    if firstIsTitlebar == secondIsTitlebar { return .orderedSame }
                    return firstIsTitlebar ? .orderedDescending : .orderedAscending
                }, context: nil)
            }
        }
    }
}
