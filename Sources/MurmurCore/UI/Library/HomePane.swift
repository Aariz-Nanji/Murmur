import MurmurKit
import SwiftUI

/// What fills the detail pane when no lecture is selected.
///
/// Drawn as "Home — detail pane" (`13J-0`) in the Paper file, which is **newer than the design
/// spec and is the authority for this surface**. Every word and every grouping rule is
/// `HomePaneText`'s, in MurmurKit, where a test can reach it; this file is the drawing.
///
/// Built from the lecture list the window already has, so it costs no extra call. Until that list
/// has loaded — while it is loading, after it failed, on a Mac that is not connected — `captures`
/// is nil and the pane draws only the date and the footer: no headline, no groups. The list pane
/// beside it is already saying which of those it is, and an empty-library greeting here would
/// contradict it. A list that loaded empty is the one case that says "No lectures yet."
struct HomePane: View {

    /// Nil until the lecture list has loaded. Not `[]`, which is an answer — an empty library.
    let captures: [CaptureSummary]?
    /// Resolved by the model from the folder list; nil for an unfiled lecture and nil while the
    /// folder list has not arrived.
    let folderName: (String?) -> String?
    let onSelect: (String) -> Void

    /// Not `private`, and that is a compiler requirement rather than a preference: the synthesised
    /// memberwise initialiser takes the lowest access level of any stored property, so a
    /// `private let palette` would make `init` private to this file and unreachable from
    /// `LibraryWindow.swift`. Defaulted, so no caller passes it.
    let palette = MurmurPalette.warm
    let now = Date()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 46) {
                greeting
                if !HomePaneText.working(known).isEmpty { stillWorking }
                if !HomePaneText.recent(known).isEmpty { recent }
                footer
            }
            .padding(.top, 72)
            .padding(.bottom, 56)
            .padding(.horizontal, 76)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(palette.paper)
    }

    /// The lectures, for the two groups, which are simply absent when nothing is known.
    private var known: [CaptureSummary] { captures ?? [] }

    // MARK: - Greeting

    private var greeting: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(verbatim: HomePaneText.eyebrow(for: now))
                .murmurText(MurmurType.homeEyebrow)
                .foregroundStyle(palette.inkDarkMuted)
            if let headline = HomePaneText.headline(captures) {
                Text(verbatim: headline)
                    .murmurText(MurmurType.homeHeadline)
                    .foregroundStyle(palette.inkDark)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 600, alignment: .leading)
            }
            if let subhead = HomePaneText.subhead(captures) {
                Text(verbatim: subhead)
                    .murmurText(MurmurType.homeSubhead)
                    .foregroundStyle(palette.bodyInkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 560, alignment: .leading)
            }
        }
    }

    // MARK: - Still working

    private var stillWorking: some View {
        VStack(alignment: .leading, spacing: 16) {
            groupEyebrow("STILL WORKING")
            VStack(spacing: 2) {
                ForEach(HomePaneText.working(known)) { capture in
                    workingRow(capture)
                }
            }
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous).fill(palette.paperRaised)
            )
        }
    }

    private func workingRow(_ capture: CaptureSummary) -> some View {
        Button {
            onSelect(capture.id)
        } label: {
            HStack(alignment: .top, spacing: 14) {
                dot(for: capture, transcribing: true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: capture.title)
                        .murmurText(MurmurType.homeWorkingTitle)
                        .foregroundStyle(palette.inkDark)
                        .lineLimit(1)
                    Text(verbatim: HomePaneText.workingLine(
                        for: capture, folderName: folderName(capture.folderId)
                    ))
                    .murmurText(MurmurType.homeWorkingDetail)
                    .foregroundStyle(palette.inkDarkMuted)
                    .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                // **Reserved and empty.** The artboard drew `62%` here and there is no progress
                // field on a `CaptureSummary`, so nothing goes in it — but the slot keeps its
                // width, which is what makes this a column rather than text that drifts. The
                // artboard's own second row draws it empty for the same reason.
                Color.clear.frame(width: 44, height: 1)
            }
            .padding(.vertical, 14)
            .padding(.horizontal, 22)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Recent

    private var recent: some View {
        VStack(alignment: .leading, spacing: 16) {
            groupEyebrow("RECENT")
            let rows = HomePaneText.recent(known)
            ForEach(Array(rows.enumerated()), id: \.element.id) { index, capture in
                recentRow(capture, isLast: index == rows.count - 1)
            }
        }
    }

    private func recentRow(_ capture: CaptureSummary, isLast: Bool) -> some View {
        Button {
            onSelect(capture.id)
        } label: {
            HStack(alignment: .top, spacing: 14) {
                dot(for: capture, transcribing: false)
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: capture.title)
                        .murmurText(MurmurType.homeRecentTitle)
                        .foregroundStyle(palette.inkDark)
                        .fixedSize(horizontal: false, vertical: true)
                    // The same one line the list draws, from the same function, so a lecture does
                    // not describe itself differently two panes apart.
                    Text(verbatim: CaptureCardText.subtitle(for: capture))
                        .murmurText(MurmurType.homeRecentSummary)
                        .foregroundStyle(palette.bodyInkSecondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                // `Today · 1h 32m`. The artboard wrote `Thu · 54m`; `CaptureCardText.stamp`
                // produces no weekday names and teaching it one would change what the phone draws
                // for a cosmetic difference on one pane.
                Text(verbatim: "\(CaptureCardText.stamp(for: capture.startedAt, now: now, style: .compact).capitalized) · \(CaptureCardText.duration(seconds: capture.durationSeconds))")
                    .murmurText(MurmurType.homeRecentTrailing)
                    .foregroundStyle(palette.inkDarkMuted)
                    .fixedSize()
            }
            .padding(.bottom, isLast ? 0 : 20)
            .overlay(alignment: .bottom) {
                if !isLast { Rectangle().fill(palette.hairlineLight).frame(height: 1) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Pieces

    private func groupEyebrow(_ text: String) -> some View {
        Text(verbatim: text)
            .murmurText(MurmurType.eyebrow)
            .foregroundStyle(palette.inkDarkMuted)
    }

    /// The 9pt dot, 8 down so it sits on the first line's cap height.
    ///
    /// `recording` for a lecture the server is still working on, and the folder's own tint for one
    /// that is finished. Two colours rather than one because "running" and "filed" are different
    /// facts, and `recording` is already this product's colour for the first.
    private func dot(for capture: CaptureSummary, transcribing: Bool) -> some View {
        Circle()
            .fill(transcribing ? palette.recording : palette.dot(for: FolderTint.forFolder(id: capture.folderId)))
            .frame(width: 9, height: 9)
            .padding(.top, 8)
    }

    private var footer: some View {
        HStack(alignment: .top, spacing: 12) {
            Circle().fill(palette.accent).frame(width: 7, height: 7).padding(.top, 8)
            Text(verbatim: HomePaneText.footer)
                .murmurText(MurmurType.homeFooter)
                .foregroundStyle(palette.inkDarkMuted)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 520, alignment: .leading)
        }
        .padding(.top, 26)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .top) { Rectangle().fill(palette.hairlineLight).frame(height: 1) }
    }
}
