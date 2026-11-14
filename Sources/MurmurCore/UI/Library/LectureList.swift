import MurmurKit
import SwiftUI

/// The middle pane: one card per lecture in the selected folder.
///
/// Every server string is `Text(verbatim:)`; the only `LocalizedStringKey` here is the app's own
/// "Retry". A lecture's title is whatever the server stored, which on a Mac recording is derived
/// from the app that was in front — untrusted enough that markdown interpretation is not something
/// to leave switched on.
struct LectureList: View {

    let heading: ListHeading
    let captures: Load<[CaptureSummary]>
    @Binding var selectedCaptureId: String?
    let onRetry: () -> Void

    /// Not `private`, and that is a compiler requirement rather than a preference: the synthesised
    /// memberwise initialiser takes the lowest access level of any stored property, so a
    /// `private let palette` would make `init` private to this file and unreachable from
    /// `LibraryWindow.swift`. Defaulted, so no caller passes it.
    let palette = MurmurPalette.warm

    /// Read once per rebuild rather than per row, so every stamp in one pass of the list is
    /// relative to the same instant — otherwise a list drawn across midnight could say `TODAY` on
    /// one card and `YESTERDAY` on the one above it for the same lecture.
    let now = Date()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            headingRow
            content
        }
        .background(palette.paper)
        // The drawn 1px right edge. Decoration only: nothing here depends on it being seen.
        .overlay(alignment: .trailing) {
            Rectangle().fill(palette.hairlineLight).frame(width: 1)
        }
    }

    /// 74 above, which is the drawn inset from the window's top edge — the titlebar is transparent
    /// and the content runs under it, so the number is literal rather than measured from below the
    /// chrome.
    private var headingRow: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(verbatim: heading.title)
                .murmurText(MurmurType.listHeading)
                .foregroundStyle(palette.inkDark)
            Spacer(minLength: 8)
            // Only when there honestly is one: a folder's count is the server's `captureCount`,
            // and `All lectures` has none.
            if let count = heading.count {
                Text(verbatim: count == 1 ? "1 lecture" : "\(count) lectures")
                    .murmurText(MurmurType.rowCount)
                    .foregroundStyle(palette.inkDarkMuted)
            }
        }
        .padding(.top, 74)
        .padding(.bottom, 20)
        .padding(.horizontal, 24)
    }

    @ViewBuilder
    private var content: some View {
        switch captures {
        case .idle, .loading:
            centred { ProgressView().controlSize(.small) }
        case .failed(let failure):
            centred {
                VStack(spacing: 10) {
                    Text(verbatim: failure)
                        .murmurText(MurmurType.homeWorkingDetail)
                        .foregroundStyle(palette.inkDarkMuted)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Retry", action: onRetry)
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
                .padding(.horizontal, 24)
            }
        case .loaded(let items) where items.isEmpty:
            // Loaded and empty. **Not a spinner and not an error** — "this folder is empty" is a
            // screen of its own, and the model's `.loaded([])` is what keeps it distinguishable.
            centred {
                Text(verbatim: "No lectures in here yet.")
                    .murmurText(MurmurType.homeWorkingDetail)
                    .foregroundStyle(palette.inkDarkMuted)
            }
        case .loaded(let items):
            List(selection: $selectedCaptureId) {
                ForEach(items) { capture in
                    card(capture)
                        .tag(capture.id)
                        .listRowInsets(EdgeInsets(top: 1, leading: 12, bottom: 1, trailing: 12))
                        .listRowSeparator(.hidden)
                        // The drawn selected fill, on the drawn radius, rather than the system's
                        // rectangle. A `List` is still what draws the rows, for the keyboard
                        // navigation and VoiceOver that piece 4 is unwilling to rewrite.
                        .listRowBackground(
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .fill(capture.id == selectedCaptureId ? palette.paperRaised : .clear)
                                .padding(.horizontal, 12)
                        )
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
        }
    }

    /// The tint dot is 6 wide and its lane is exactly that, applied whether or not a folder gives
    /// it a colour, so the stamps start on one vertical line down the list.
    private static let dotLane: CGFloat = 6
    /// Sized for `10h 32m` at the `cardDuration` size (12pt, tabular) with room to spare, so a
    /// long lecture does not push its own stamp sideways and the durations form one right-hand
    /// column.
    private static let durationLane: CGFloat = 64

    private func card(_ capture: CaptureSummary) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                // `forFolder(id:)` and not `derived(from:)`: a capture may genuinely be unfiled,
                // and `.none` is the answer for that — which is the distinction `Folder`'s own
                // `displayTint` deliberately does not have.
                Circle()
                    .fill(palette.dot(for: FolderTint.forFolder(id: capture.folderId)))
                    .frame(width: 6, height: 6)
                    .frame(width: Self.dotLane, alignment: .leading)

                Text(verbatim: CaptureCardText.stamp(for: capture.startedAt, now: now, style: .full))
                    .murmurText(MurmurType.stamp)
                    .foregroundStyle(palette.inkDarkMuted)
                    .frame(maxWidth: .infinity, alignment: .leading)

                Text(verbatim: CaptureCardText.duration(seconds: capture.durationSeconds))
                    .murmurText(MurmurType.cardDuration)
                    .foregroundStyle(palette.inkDarkMuted)
                    .lineLimit(1)
                    .frame(width: Self.durationLane, alignment: .trailing)
            }

            Text(verbatim: capture.title)
                .murmurText(MurmurType.lectureTitle)
                .foregroundStyle(palette.inkDark)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)

            // The note's opening line where there is one, and what is happening to the lecture
            // where there is not. Two lines at 368 points wide, so the truncation a reader sees is
            // this view's own tail rather than the server's clip.
            Text(verbatim: CaptureCardText.subtitle(for: capture))
                .murmurText(MurmurType.cardSubtitle)
                .foregroundStyle(palette.inkDarkMuted)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 14)
        .padding(.top, 14)
        .padding(.bottom, 15)
    }

    private func centred<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack { Spacer(); content(); Spacer() }
            .frame(maxWidth: .infinity)
    }
}
