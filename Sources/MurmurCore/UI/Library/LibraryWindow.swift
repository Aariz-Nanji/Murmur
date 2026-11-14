import MurmurKit
import SwiftUI

/// The Library window: folders, that folder's lectures, the selected lecture's note.
///
/// A `NavigationSplitView` and not a hand-built `HSplitView`, which is piece 4 of the design: it
/// gives the native sidebar material, draggable and remembered column widths, keyboard navigation
/// between panes and VoiceOver behaviour, none of it written. An `HSplitView` of three hand-styled
/// columns would match the artboard's flat `paperRaised` sidebar slightly better and would cost every
/// one of those things.
///
/// `public` because `WindowPresenter` builds it, and the presenter is `public` so the app target
/// can reach it.
public struct LibraryWindow: View {

    private let model: LibraryModel
    private let palette = MurmurPalette.warm

    public init(model: LibraryModel) {
        self.model = model
    }

    public var body: some View {
        NavigationSplitView {
            FolderSidebar(
                rows: model.sidebarRows,
                state: model.folders,
                selection: sidebarSelection,
                onRetry: { Task { await model.reloadFolders() } }
            )
            .navigationSplitViewColumnWidth(min: 200, ideal: 248, max: 320)
        } content: {
            LectureList(
                heading: model.listHeading,
                captures: model.captures,
                selectedCaptureId: captureSelection,
                onRetry: { Task { await model.reloadCaptures() } }
            )
            .navigationSplitViewColumnWidth(min: 300, ideal: 368, max: 460)
        } detail: {
            detailPane
                // 560 so a 42pt title never wraps to three lines, which is what makes the note
                // header read as a header rather than as a paragraph.
                .navigationSplitViewColumnWidth(min: 560, ideal: 824)
        }
        .navigationSplitViewStyle(.balanced)
        .toolbar { toolbar }
    }

    @ViewBuilder
    private var detailPane: some View {
        switch model.detail {
        case .idle:
            // Nothing selected. The home pane, drawn from the lecture list the window already has
            // — so it costs no call and says something true the moment the list arrives. Nil, not
            // `[]`, until it has: a list that is loading or failed is not an empty library.
            HomePane(
                captures: model.captures.value,
                folderName: { model.folderName(for: $0) },
                onSelect: { id in Task { await model.select(captureId: id) } }
            )
        case .loading:
            centred { ProgressView().controlSize(.small) }
        case .failed(let failure):
            centred {
                VStack(spacing: 12) {
                    Text(verbatim: failure)
                        .foregroundStyle(palette.inkDarkMuted)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 420)
                    // Retries the one pane that failed. The sidebar and the list keep whatever
                    // they have, which is the point of three load states: a window that blanks on
                    // a dropped connection throws away a note the user was mid-way through.
                    Button("Retry") {
                        Task { await model.select(captureId: model.selectedCaptureId) }
                    }
                    .buttonStyle(.plain)
                    // The drawn accent pill rather than a stock bordered style. It was made
                    // explicit when the window still followed the system appearance, and a
                    // stock button drew a near-white label on a near-white pill in Dark Mode;
                    // the window now pins the light appearance (`WindowPresenter`'s
                    // `pinsLightAppearance`), and this style reads on the paper either way.
                    .foregroundStyle(palette.accentInk)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(palette.accent))
                }
            }
        case .loaded(let detail):
            NoteDetailPane(
                detail: detail,
                folderName: model.folderName(for: detail.folderId),
                isShowingTranscript: model.isShowingTranscript,
                regenerationNote: model.regeneration.note
            )
        }
    }

    /// The two controls the artboard drew 20 from the top of the detail pane — which is the
    /// titlebar band, so they belong to the toolbar rather than to the pane's body.
    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            // **Disabled with a reason, never hidden.** A control that disappears says nothing
            // about why, and "still syncing" and "there isn't one" are different answers to the
            // same click — which is what `LibraryModel.transcript` carries.
            Button(model.isShowingTranscript ? "Note" : "Transcript") {
                model.isShowingTranscript.toggle()
            }
            .disabled(!model.transcript.isAvailable)
            .help(model.transcript.reason ?? "Read the transcript instead of the note")

            Button("Regenerate") {
                Task { await model.regenerate() }
            }
            .disabled(!model.canRegenerate)
            .help(model.regeneration.note ?? "Ask for a new set of notes")
        }
    }

    // MARK: - Bindings into an async model

    /// `List(selection:)` wants a `Binding`; the model's setters are `async`. Built by hand rather
    /// than with `@Bindable` because each set has to start a task, and because the optional a
    /// sidebar hands back on deselection must be ignored: there is always a selected slice of the
    /// library, and `All lectures` is it.
    private var sidebarSelection: Binding<LibrarySelection?> {
        Binding(
            get: { model.selection },
            set: { newValue in
                guard let newValue else { return }
                Task { await model.select(newValue) }
            }
        )
    }

    /// Here the nil **is** meaningful: deselecting a lecture closes it and shows the home pane.
    private var captureSelection: Binding<String?> {
        Binding(
            get: { model.selectedCaptureId },
            set: { newValue in Task { await model.select(captureId: newValue) } }
        )
    }

    private func centred<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack { Spacer(); content(); Spacer() }
            .frame(maxWidth: .infinity)
            .background(palette.paper)
    }
}
