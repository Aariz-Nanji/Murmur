import SwiftUI
import MurmurKit

/// Which colour the user has picked in the editor, as one value with two cases.
///
/// **Two cases and not a `FolderTint?`**, even though the two look identical in memory. The moment
/// this is an optional, "automatic" is spelled `nil` — and `nil` is also what a view uses for
/// "nothing is selected yet", so the picker ends up unable to distinguish a deliberate choice of
/// automatic from a state it has not read yet. It also makes the answer read correctly at the call
/// site: `.automatic` is a thing the user chose, not an absence.
enum TintChoice: Equatable, Hashable, Sendable {

    /// Let `FolderTint.derived(from:)` pick — which is what every folder does today. On the wire
    /// this is `tint: null` if the folder had a colour, and *nothing at all* if it did not; see
    /// `FolderEditSheet.tinting(for:)`.
    case automatic
    /// One of the six the user picked. Never `.none`, which is not a colour a folder may wear.
    case tint(FolderTint)

    init(_ folder: Folder) {
        self = folder.tint.map(TintChoice.tint) ?? .automatic
    }

    /// The colour for a *create*, where absent and null mean the same thing and an optional is
    /// therefore the right shape. See `FolderCreation`.
    var tint: FolderTint? {
        if case .tint(let tint) = self { return tint }
        return nil
    }
}

/// What the sheet hands back when Save is tapped. The sheet decides nothing about the network.
///
/// The pieces rather than a built `FolderUpdate`, and deliberately: turning "name, colour and subject" into
/// a request means choosing between rename, edit and the rest (`FolderUpdate.forEdit`), which throw, and a
/// view body is the wrong place to be catching a blank-name error that the disabled Save button has
/// already prevented. `FoldersView` owns the client, the error alert and that decision — see
/// `FoldersView.commit(_:)`.
struct FolderEditIntent: Equatable, Sendable {
    /// The folder being edited, or nil when this is a new one.
    let folder: Folder?
    let name: String
    let tint: TintChoice
    /// The subject picked; nil is "No subject". Sent on a create as well as an edit.
    let subject: FolderSubject?
}

/// Rename a folder and change its colour and subject, or make a new one — the same sheet either way.
///
/// One sheet for both because the fields are the same three fields (name, colour, subject), and because the alternative the
/// app shipped with was an `.alert` with a `TextField` in it: a system dialog that cannot show a
/// colour, cannot show a count, and cannot be themed. Built to the approved design (Paper file
/// `Murmur-UI`, page "Main ui") and drawn entirely through `\.murmurTheme`; there is no colour
/// literal in this file.
///
/// ### One request, not two
///
/// Save sends a single `PATCH` carrying whatever actually changed. That is the backend's design
/// too — see `updateFolder` — and the reason is that two requests invent a state where the rename
/// landed and the recolour did not, which the user then has to discover and repair.
///
/// ### The absent-versus-null trap, on this screen
///
/// This is the screen the trap is *for*. It holds a name, a colour and a subject, all bound to controls, and
/// the natural ending is to send what it is holding. But the colour it is holding, for a folder
/// nobody has recoloured, is "automatic" — and sending that as `tint: null` is an instruction that
/// wipes a chosen colour. Worse in the other direction: a user renaming a folder they *had*
/// coloured would have that colour reset by the rename, silently. So `tinting(for:)` below compares
/// against what the folder came in with and answers `.unchanged` when the user did not touch the
/// colour, which writes no `tint` key at all. See `FolderUpdate`.
struct FolderEditSheet: View {

    /// The folder being edited. Nil makes this the new-folder sheet.
    let folder: Folder?
    /// Called with the user's answer, after this sheet has gone. Never called on a dismissal.
    let onCommit: (FolderEditIntent) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.murmurTheme) private var theme

    @State private var name: String
    @State private var choice: TintChoice
    @State private var subject: FolderSubject?
    /// Focused on appearing for a *new* folder only. Taking the keyboard on an edit would cover
    /// the colour picker — which is the reason most people open this sheet a second time.
    @FocusState private var isNaming: Bool

    init(folder: Folder?, onCommit: @escaping (FolderEditIntent) -> Void) {
        self.folder = folder
        self.onCommit = onCommit
        _name = State(initialValue: folder?.name ?? "")
        _choice = State(initialValue: folder.map(TintChoice.init) ?? .automatic)
        _subject = State(initialValue: folder?.subject)
    }

    private var isNew: Bool { folder == nil }

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// A courtesy, not the check. `FolderUpdate.rename(to:)` refuses a blank name whatever this
    /// button does, and the server refuses it after that.
    private var canSave: Bool { !trimmedName.isEmpty }

    var body: some View {
        VStack(spacing: 0) {
            SheetGrabHandle()

            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    heading
                    nameField
                    colourPicker
                    subjectPicker
                    GroupFootnote(isNew ? Self.duplicateNamesNote : Self.editNote)
                }
                .padding(.bottom, 24)
            }
            .scrollIndicators(.hidden)

            saveBar
        }
        .murmurSheet(detents: [.large])
        .onAppear { if isNew { isNaming = true } }
    }

    // MARK: - Pieces

    private var heading: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(isNew ? "New folder" : "Edit folder")
                .murmurText(.sheetTitle)
                .foregroundStyle(theme.palette.ink)
                .accessibilityAddTraits(.isHeader)

            // Says what this folder holds, so a rename cannot be about one folder while the user
            // reads another's count — the same reason the move sheet names the recording.
            if let folder {
                Text(Self.countText(folder.captureCount))
                    .murmurText(.captionMuted)
                    .foregroundStyle(theme.palette.inkMuted)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, theme.metrics.gutter)
    }

    private var nameField: some View {
        VStack(alignment: .leading, spacing: 10) {
            GroupLabel("NAME")

            TextField("", text: $name, prompt: namePrompt)
                .focused($isNaming)
                .murmurText(.row)
                .foregroundStyle(theme.palette.ink)
                // The caret and the selection highlight, which are drawn by UIKit and are the one
                // pair of colours a `foregroundStyle` does not reach.
                .tint(theme.palette.accent)
                .textInputAutocapitalization(.words)
                .autocorrectionDisabled()
                .submitLabel(.done)
                .onSubmit { if canSave { save() } }
                .padding(.vertical, 15)
                .padding(.horizontal, 16)
                .background {
                    RoundedRectangle(cornerRadius: theme.metrics.rowRadius, style: .continuous)
                        .fill(theme.palette.controlWash)
                    RoundedRectangle(cornerRadius: theme.metrics.rowRadius, style: .continuous)
                        .strokeBorder(theme.palette.hairline, lineWidth: 1)
                }
                .padding(.horizontal, theme.metrics.gutter)
        }
    }

    /// The placeholder, themed. SwiftUI draws a bare `TextField("New folder", …)` title in a fixed
    /// system grey; a `Text` prompt takes the style it is given.
    private var namePrompt: Text {
        Text("Folder name")
            .foregroundColor(theme.palette.inkMuted)
    }

    /// Six colours above a rule, and "Automatic" below it.
    ///
    /// The rule is the point rather than the spacing: everything above it answers "which colour?",
    /// and the row below answers "don't pick one", which is a different kind of answer. Laid out
    /// the way `MoveToFolderSheet` separates "Remove from folder" from the folders, for the same
    /// reason.
    private var colourPicker: some View {
        VStack(alignment: .leading, spacing: 14) {
            GroupLabel("COLOUR")

            HStack(spacing: 0) {
                ForEach(FolderTint.assignable, id: \.self) { tint in
                    swatchButton(tint)
                }
            }
            .padding(.horizontal, theme.metrics.gutter)

            Rectangle()
                .fill(theme.palette.hairline)
                .frame(height: 1)
                .padding(.horizontal, theme.metrics.gutter)
                .padding(.vertical, 2)

            automaticRow
        }
    }

    /// Below the colour, because it changes what the notes *say* rather than how the folder looks,
    /// and that is the heavier of the two decisions.
    private var subjectPicker: some View {
        VStack(alignment: .leading, spacing: 10) {
            GroupLabel("SUBJECT")

            Picker("Subject", selection: $subject) {
                // First, and a real choice rather than an empty state: this is how a subject
                // picked by mistake gets undone.
                Text("No subject").tag(FolderSubject?.none)
                ForEach(FolderSubject.allCases, id: \.self) { subject in
                    Text(subject.displayName).tag(FolderSubject?.some(subject))
                }
            }
            .pickerStyle(.menu)
            .tint(theme.palette.accent)
            .padding(.horizontal, theme.metrics.gutter)

            // Said because the effect is invisible until the next lecture, and without it the
            // picker looks like it does nothing.
            GroupFootnote("Notes written from now on for lectures in this folder use this subject. Notes already written don't change.")
        }
    }

    private func swatchButton(_ tint: FolderTint) -> some View {
        let isSelected = choice == .tint(tint)

        return Button {
            choice = .tint(tint)
        } label: {
            TintSwatch(tint: tint, isSelected: isSelected)
                // The swatch is 38pt and a 38pt target is under the 44pt minimum, so the frame is
                // the tap area and `contentShape` is what makes its empty part count.
                .frame(maxWidth: .infinity, minHeight: 46)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Self.name(of: tint))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    private var automaticRow: some View {
        let isSelected = choice == .automatic

        return Button {
            choice = .automatic
        } label: {
            HStack(spacing: 14) {
                AutomaticSwatch(preview: automaticPreview, isSelected: isSelected)
                    .frame(width: theme.metrics.swatch)

                VStack(alignment: .leading, spacing: 2) {
                    Text("Automatic")
                        .murmurText(isSelected ? .rowSelected : .row)
                        .foregroundStyle(theme.palette.ink)
                    Text(automaticNote)
                        .murmurText(.microMuted)
                        .foregroundStyle(theme.palette.inkMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 8)

                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(theme.palette.accent)
                        .frame(width: 22)
                }
            }
            .padding(.vertical, 12)
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity)
            .background {
                if isSelected {
                    RoundedRectangle(cornerRadius: theme.metrics.rowRadius, style: .continuous)
                        .fill(theme.palette.controlWash)
                    RoundedRectangle(cornerRadius: theme.metrics.rowRadius, style: .continuous)
                        .strokeBorder(theme.palette.accent, lineWidth: 1.5)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, theme.metrics.gutter - 14)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Automatic")
        .accessibilityValue(automaticNote)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    /// What automatic would give this folder. Nil for a new one — see `AutomaticSwatch`.
    private var automaticPreview: FolderTint? {
        folder.map { FolderTint.derived(from: $0.id) }
    }

    private var automaticNote: String {
        isNew
            ? "Murmur picks a colour once the folder exists."
            : "Murmur picks the colour. It never changes on its own."
    }

    /// Save and Cancel, on a bar that does not scroll away.
    ///
    /// Pinned rather than at the foot of the scroll because the keyboard is up for most of this
    /// sheet's life, and a Save button under a keyboard is a button that is not there.
    private var saveBar: some View {
        HStack(spacing: 12) {
            Button {
                dismiss()
            } label: {
                Text("Cancel")
                    .murmurText(.chip)
                    .foregroundStyle(theme.palette.inkMuted)
                    .padding(.vertical, 17)
                    .padding(.horizontal, 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            WideAccentButton(
                title: isNew ? "Create folder" : "Save",
                systemImage: isNew ? "folder.badge.plus" : "checkmark",
                isDisabled: !canSave,
                action: save
            )
        }
        .padding(.horizontal, theme.metrics.gutter)
        .padding(.top, 10)
        .padding(.bottom, 8)
        .background(alignment: .top) {
            // A hairline rather than a fade: the bar is over a scroll that may have nothing left
            // in it, and a 132pt fade over a short sheet is most of the sheet.
            Rectangle()
                .fill(theme.palette.hairline)
                .frame(height: 1)
                .frame(maxHeight: .infinity, alignment: .top)
        }
    }

    // MARK: - Saving

    /// Dismiss first, then report — the order `MoveToFolderSheet` uses and for the same reasons.
    /// The commit triggers a `PATCH` and then one reload, and a sheet still on screen while its
    /// parent's rows change is a presentation fighting an update. It also means the sheet goes the
    /// instant the user taps rather than after a network round trip.
    private func save() {
        guard canSave else { return }
        let intent = FolderEditIntent(folder: folder, name: trimmedName, tint: choice, subject: subject)
        dismiss()
        onCommit(intent)
    }

    // MARK: - Wording

    private static func countText(_ count: Int) -> String {
        count == 1 ? "1 recording" : "\(count) recordings"
    }

    /// The colour names, for VoiceOver. A swatch is a coloured square with nothing in it to read,
    /// so without this the picker is six identical unlabelled buttons.
    static func name(of tint: FolderTint) -> String {
        switch tint {
        case .sage: return "Sage"
        case .tan: return "Tan"
        case .clay: return "Clay"
        case .slate: return "Slate"
        case .moss: return "Moss"
        case .rose: return "Rose"
        // Not offered by the picker and not settable on the server. Named rather than
        // force-unwrapped away, because a `switch` that has to stay exhaustive is what makes a
        // seventh tint a compile error here instead of an unlabelled button.
        case .none: return "No colour"
        }
    }

    /// Said out loud because the server allows duplicates deliberately, and a user who expected a
    /// merge should find out here rather than by ending up with two "Week 3"s and no idea which one
    /// the next recording went into.
    private static let duplicateNamesNote =
        "Two folders may share a name. They stay separate folders."

    /// Worth saying for the same reason the old rename alert said it: an edit here looks like it
    /// might rewrite everything inside the folder, and it does not — the name, the colour and the
    /// subject live on the folder row alone. The colour half is new and needs saying too, because a recording's
    /// card *is* drawn in its folder's colour, so the cards do change appearance even though
    /// nothing about the recordings does.
    private static let editNote = """
    The recordings in it are not changed. A new colour repaints their cards; \
    nothing is moved or renamed.
    """
}

// MARK: - Turning a choice into a request

extension FolderEditIntent {

    /// What to send for `tint`, given what the folder came in with — **the absent/null decision.**
    ///
    /// Three answers, and the first is the one that matters:
    ///
    ///  * The user did not touch the colour → `.unchanged`, which writes **no `tint` key at all**.
    ///    Every rename lands here, and this is what stops a rename resetting a chosen colour.
    ///  * The user chose automatic, having had a colour → `.derived`, which writes `tint: null`.
    ///    That is a real edit: it is the only way to undo a colour.
    ///  * The user chose one of the six → `.tint`, which writes its name.
    ///
    /// The comparison is against `folder.tint` — the *stored* value, nil included — rather than
    /// against `displayTint`. Using the displayed colour would make "the folder already looks sage,
    /// and sage is what you tapped" into "no change", when what the user actually did was pin a
    /// colour that had until then been derived and could have drifted.
    func tinting(was folder: Folder) -> FolderUpdate.Tinting {
        guard tint != TintChoice(folder) else { return .unchanged }
        switch tint {
        case .automatic: return .derived
        case .tint(let tint): return .tint(tint)
        }
    }
}

extension FolderEditIntent {

    /// What to send for `subject`. The comparison is against the stored `folder.subject`; see
    /// `FolderUpdate.Subjecting.choosing(_:was:)`, which holds the rule so it can be tested.
    func subjecting(was folder: Folder) -> FolderUpdate.Subjecting {
        .choosing(subject, was: folder.subject)
    }
}

#Preview("Edit a folder") {
    Color.clear.sheet(isPresented: .constant(true)) {
        FolderEditSheet(
            folder: Folder(
                id: "3f1c0b7e-5c2a-4f9d-9a3b-1d2e3f4a5b6c",
                name: "Fluid Mechanics",
                tint: .rose,
                captureCount: 12,
                createdAt: .now,
                updatedAt: .now
            ),
            onCommit: { _ in }
        )
    }
}

#Preview("New folder") {
    Color.clear.sheet(isPresented: .constant(true)) {
        FolderEditSheet(folder: nil, onCommit: { _ in })
    }
}
