import MurmurKit
import SwiftUI

/// The right pane with a lecture open: its eyebrow, its title, and either its note or its
/// transcript.
///
/// Everything drawn here is server text and uses `Text(verbatim:)`. The transcript especially: it
/// is the one string in this product that a stranger's voice can reach, and `Text(_:)` runs its
/// argument through `LocalizedStringKey`, which interprets markdown.
struct NoteDetailPane: View {

    let detail: CaptureDetail
    /// Nil for an unfiled lecture, and nil while the folder list has not arrived — both draw one
    /// eyebrow component fewer rather than a placeholder.
    let folderName: String?
    let isShowingTranscript: Bool
    /// What the Regenerate button has to say, if anything. Drawn under the title rather than in
    /// the toolbar, because it is a sentence and a toolbar is not where sentences go.
    let regenerationNote: String?

    /// Not `private`, and that is a compiler requirement rather than a preference: the synthesised
    /// memberwise initialiser takes the lowest access level of any stored property, so a
    /// `private let palette` would make `init` private to this file and unreachable from
    /// `LibraryWindow.swift`. Defaulted, so no caller passes it.
    let palette = MurmurPalette.warm
    let now = Date()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                header
                if let failure = detail.noteFailure, !failure.isEmpty {
                    failureBanner(failure).padding(.top, 26).padding(.horizontal, 76)
                }
                noteOrTranscript(for: detail).padding(.top, 34).padding(.horizontal, 76)
            }
            .padding(.bottom, 56)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(palette.paper)
    }

    // MARK: - Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 9) {
                Circle()
                    .fill(palette.dot(for: FolderTint.forFolder(id: detail.folderId)))
                    .frame(width: 7, height: 7)
                // Folder, day, length. **No `RECORDED ON THIS MAC`** — `CaptureDetail` has `type`
                // and no `source`, and the clause is dropped rather than guessed. See
                // `CaptureCardText.eyebrow`, which is where that stays dropped.
                Text(verbatim: CaptureCardText.eyebrow(
                    folderName: folderName,
                    stamp: CaptureCardText.stamp(for: detail.startedAt, now: now, style: .compact),
                    durationSeconds: detail.durationSeconds
                ))
                .murmurText(MurmurType.eyebrow)
                .foregroundStyle(palette.inkDarkMuted)
            }

            Text(verbatim: detail.title)
                .murmurText(MurmurType.noteTitle)
                .foregroundStyle(palette.inkDark)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)

            if let regenerationNote {
                Text(verbatim: regenerationNote)
                    .murmurText(MurmurType.homeWorkingDetail)
                    .foregroundStyle(palette.accent)
            }
        }
        .padding(.top, 34)
        .padding(.horizontal, 76)
    }

    /// Why the last attempt to write notes gave up, above whatever notes are already there.
    ///
    /// No artboard draws this, so it is built from the key-result callout's construction — the same
    /// radius, padding and 3px left border — in `recording`, which is this product's one warm
    /// alarm colour. Building it as a new shape would have made the one unplanned state on the
    /// screen the one that looks like it came from somewhere else.
    ///
    /// The sentence is safe to render: the server derives it from a closed set in
    /// `notes/failure.ts` and it is never `note_jobs.last_error`, which is operator-facing text
    /// assembled from provider SDK messages.
    private func failureBanner(_ failure: String) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(verbatim: detail.hasNotes ? "NEW VERSION FAILED" : "NOTES DID NOT GENERATE")
                .murmurText(MurmurType.eyebrow)
                .foregroundStyle(palette.recording)
            Text(verbatim: failure)
                .murmurText(MurmurType.itemBody)
                .foregroundStyle(palette.bodyInk)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 22)
        .padding(.horizontal, 26)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous).fill(palette.paperRaised)
        )
        .overlay(alignment: .leading) { Rectangle().fill(palette.recording).frame(width: 3) }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    // MARK: - Body

    /// Not named `body`, for `NoteSectionViews`' reason: `View`'s requirement is the property of
    /// that name.
    @ViewBuilder
    private func noteOrTranscript(for detail: CaptureDetail) -> some View {
        if isShowingTranscript {
            // Same column, same header, same toolbar. The toggle is owned by the model so the
            // toolbar button and this view cannot disagree about which is showing.
            Text(verbatim: detail.transcript?.fullText ?? "")
                .murmurText(MurmurType.noteBody)
                .foregroundStyle(palette.bodyInk)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else if let sections = detail.latestNotes?.sections, !sections.isEmpty {
            VStack(alignment: .leading, spacing: 26) {
                // `inReadingOrder` interleaves the typed and the generic sections through
                // `SectionCatalogue`, which is why a maths note's practice questions come after
                // the worked examples they test. The order is **not** this view's business, and
                // `NoteSectionOrderTests` is where it is pinned — for both platforms at once,
                // since the type is platform-neutral.
                ForEach(Array(sections.inReadingOrder.enumerated()), id: \.offset) { _, section in
                    NoteSectionView(section)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            // The normal state for a lecture recorded four minutes ago. Not an error, and this
            // branch is also what a note whose every section was malformed falls into — which is
            // correct: `NoteSections` skips a bad item rather than failing the note, so "nothing
            // to show" and "nothing yet" are the same screen.
            Text(verbatim: "The notes for this lecture haven't been written yet.")
                .murmurText(MurmurType.itemBody)
                .foregroundStyle(palette.inkDarkMuted)
        }
    }
}
