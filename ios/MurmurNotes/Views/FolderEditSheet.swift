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
            topBar

            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    heading
                    nameField
                    colourPicker
                    subjectPicker
                    shapePreview
                    GroupFootnote(isNew ? Self.duplicateNamesNote : Self.editNote)
                }
                .padding(.bottom, 24)
            }
            .scrollIndicators(.hidden)
        }
        .murmurSheet(detents: [.large])
        .onAppear { if isNew { isNaming = true } }
    }

    // MARK: - Pieces

    /// Cancel and Save at the top (board F2), where the keyboard cannot cover them.
    private var topBar: some View {
        HStack {
            Button {
                dismiss()
            } label: {
                Text("Cancel")
                    .murmurText(.button)
                    .foregroundStyle(theme.palette.ink)
                    .padding(.horizontal, 18)
                    .frame(minHeight: PastelMetrics.controlSize)
                    .background(
                        theme.palette.control,
                        in: RoundedRectangle(cornerRadius: PastelMetrics.controlRadius, style: .continuous)
                    )
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressedFill())

            Spacer(minLength: 8)

            Button(action: save) {
                Text("Save")
                    .murmurText(.button)
                    // Disabled is a `control` button with a `tertiary` label: readable, plainly
                    // not ready.
                    .foregroundStyle(canSave ? theme.palette.onAccent : theme.palette.inkMuted)
                    .padding(.horizontal, 22)
                    .frame(minHeight: PastelMetrics.controlSize)
                    .background(
                        canSave ? theme.palette.accent : theme.palette.control,
                        in: RoundedRectangle(cornerRadius: PastelMetrics.controlRadius, style: .continuous)
                    )
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressedFill(dims: canSave))
            .disabled(!canSave)
            .accessibilityLabel(isNew ? "Save new folder" : "Save folder")
        }
        .padding(.horizontal, theme.metrics.gutter)
        .padding(.top, 16)
        .padding(.bottom, 4)
    }

    private var heading: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(isNew ? "New folder" : "Edit folder")
                .murmurText(.onboardingTitle)
                .foregroundStyle(theme.palette.ink)
                .accessibilityAddTraits(.isHeader)

            // Says what this folder holds, so an edit cannot be about one folder while the user
            // reads another's count.
            if let folder {
                Text(Self.countText(folder.captureCount))
                    .murmurText(.captionMuted)
                    .foregroundStyle(theme.palette.inkFaint)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, theme.metrics.gutter + 4)
        .padding(.top, 10)
    }

    private var nameField: some View {
        VStack(alignment: .leading, spacing: 10) {
            GroupLabel("Name")

            TextField("", text: $name, prompt: namePrompt)
                .focused($isNaming)
                .murmurText(.row)
                .foregroundStyle(theme.palette.ink)
                // The caret and the selection highlight, drawn by UIKit.
                .tint(theme.palette.accent)
                .textInputAutocapitalization(.words)
                .autocorrectionDisabled()
                .submitLabel(.done)
                .onSubmit { if canSave { save() } }
                .padding(.vertical, 16)
                .padding(.horizontal, 18)
                .background {
                    RoundedRectangle(cornerRadius: PastelMetrics.controlRadius, style: .continuous)
                        .fill(theme.palette.control)
                    // White 2pt while typing, as on the board; nothing otherwise.
                    if isNaming {
                        RoundedRectangle(cornerRadius: PastelMetrics.controlRadius, style: .continuous)
                            .strokeBorder(theme.palette.ink, lineWidth: 2)
                    }
                }
                .padding(.horizontal, theme.metrics.gutter)
                .accessibilityLabel("Folder name")
        }
    }

    /// The placeholder, in `tertiary` — readable on `control` (5.46:1).
    private var namePrompt: Text {
        Text("Folder name")
            .foregroundColor(theme.palette.inkMuted)
    }

    /// Six colours, then "Automatic". Lilac is not offered: it means No folder.
    private var colourPicker: some View {
        VStack(alignment: .leading, spacing: 14) {
            GroupLabel("Colour")

            HStack(spacing: 0) {
                ForEach(FolderTint.assignable, id: \.self) { tint in
                    swatchButton(tint)
                }
            }
            .padding(.horizontal, theme.metrics.gutter - 4)

            automaticRow
        }
    }

    /// Subject chips: None and the six subjects. Below the colour, because it changes what the
    /// notes *say* rather than how the folder looks.
    private var subjectPicker: some View {
        VStack(alignment: .leading, spacing: 10) {
            GroupLabel("Subject")

            FlowLayout(spacing: 8) {
                subjectChip(nil)
                ForEach(FolderSubject.allCases, id: \.self) { subject in
                    subjectChip(subject)
                }
            }
            .padding(.horizontal, theme.metrics.gutter)
        }
    }

    private func subjectChip(_ value: FolderSubject?) -> some View {
        let isSelected = subject == value
        return Button {
            subject = value
        } label: {
            Text(value?.displayName ?? "None")
                .murmurText(isSelected ? .segmentSelected : .segment)
                .foregroundStyle(isSelected ? theme.palette.onAccent : theme.palette.ink)
                .padding(.horizontal, 16)
                .frame(minHeight: 44)
                .background(
                    isSelected ? theme.palette.accent : theme.palette.control,
                    in: RoundedRectangle(cornerRadius: PastelMetrics.filterChipRadius, style: .continuous)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(PressedFill(dims: isSelected))
        .accessibilityLabel(value.map { "Subject, \($0.displayName)" } ?? "No subject")
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    /// A card in the chosen colour naming the sections this subject produces (board F2), from
    /// `LectureNoteShape`, which mirrors the server's `noteSchemaFor`.
    private var shapePreview: some View {
        let tint = previewTint
        let palette = theme.palette
        let onPastel = tint != nil
        let ink = onPastel ? palette.inkOnCard : palette.ink
        let quiet = tint.map { palette.mutedInk(on: $0) } ?? palette.inkMuted
        let headings = { (keys: [String]) in
            keys.map(SectionCatalogue.heading(for:)).joined(separator: " · ")
        }

        return VStack(alignment: .leading, spacing: 8) {
            Text(subject.map { "Every lecture here gets \($0.displayName.lowercased()) notes" } ?? "Every lecture here gets general notes")
                .murmurText(.micro)
                .foregroundStyle(quiet)
                .fixedSize(horizontal: false, vertical: true)
            Text(headings(LectureNoteShape.spineKeys))
                .murmurText(.row)
                .foregroundStyle(ink)
            Text(headings(LectureNoteShape.subjectKeys(for: subject)))
                .murmurText(.noteRecordTitle)
                .foregroundStyle(ink)
                .fixedSize(horizontal: false, vertical: true)
            Text(SectionCatalogue.heading(for: LectureNoteShape.setWorkKey))
                .murmurText(.row)
                .foregroundStyle(ink)
            Text("Each section is filled only from what was said. An empty one is left out.")
                .murmurText(.footnote)
                .foregroundStyle(quiet)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            tint.map { palette.fill(for: $0) } ?? palette.groundRaised,
            in: RoundedRectangle(cornerRadius: PastelMetrics.cardRadius, style: .continuous)
        )
        .padding(.horizontal, theme.metrics.gutter)
        .accessibilityElement(children: .combine)
    }

    /// The colour the preview card wears: the one picked, or what automatic gives an existing
    /// folder. A new folder on automatic has no colour yet, so its card is drawn on `raised`.
    private var previewTint: FolderTint? {
        switch choice {
        case .tint(let tint): return tint
        case .automatic: return automaticPreview
        }
    }

    private func swatchButton(_ tint: FolderTint) -> some View {
        let isSelected = choice == .tint(tint)

        return Button {
            choice = .tint(tint)
        } label: {
            TintSwatch(tint: tint, isSelected: isSelected, size: 46)
                .frame(maxWidth: .infinity, minHeight: 56)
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
                AutomaticSwatch(preview: automaticPreview, isSelected: false, size: 28)
                    .frame(width: 28)

                VStack(alignment: .leading, spacing: 2) {
                    Text("Automatic")
                        .murmurText(isSelected ? .rowSelected : .row)
                        .foregroundStyle(theme.palette.ink)
                    Text(automaticNote)
                        .murmurText(.footnote)
                        .foregroundStyle(theme.palette.inkQuiet)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 8)

                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(theme.palette.ink)
                        .frame(width: 22)
                }
            }
            .padding(.vertical, 12)
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity, minHeight: 52)
            .background(
                theme.palette.groundRaised,
                in: RoundedRectangle(cornerRadius: PastelMetrics.controlRadius, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, theme.metrics.gutter)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Automatic colour")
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
            : "Murmur picks the colour. It doesn't change by itself."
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
