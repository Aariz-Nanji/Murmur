import MurmurKit
import SwiftUI

/// One section of a note, drawn in Design D: a bold white heading, body at 17/30 on charcoal.
///
/// Switches over `NoteSections.Section`, which is exhaustive, so a seventh typed section becomes
/// a compile error here rather than a section that silently stops being drawn. The order the
/// sections arrive in is `inReadingOrder`'s and is **not** this view's business, and neither is
/// the space between two sections: this draws one section from its heading down.
///
/// ### The layout rule
///
/// Within a section, repeated rows share a **marker lane** of a fixed width (the outline's
/// timestamp, the question's number, the action item's square, a record's field label), so every
/// row's text starts on one vertical line. A trailing value sits in a slot that **keeps its width
/// when it is empty**, so due dates form a column.
///
/// ### Everything here is untrusted text
///
/// `Text(verbatim:)` throughout. These strings are a model's output over a transcript of a
/// stranger's voice, and `Text(_:)` interprets markdown: a lecturer who says "open bracket, click
/// here" must not get a link.
struct NoteSectionView: View {

    let section: NoteSections.Section
    /// The folder's tint, for the key-result panel. The only colour a section may use.
    let tint: FolderTint

    init(_ section: NoteSections.Section, tint: FolderTint) {
        self.section = section
        self.tint = tint
    }

    var body: some View {
        switch section {
        case .summary(let text):
            shell("summary") {
                bodyText(text)
            }

        case .keyPoints(let points):
            shell("keyPoints") {
                ForEach(Array(points.enumerated()), id: \.offset) { _, point in
                    HStack(alignment: .top, spacing: 14) {
                        // A small rounded square, not a dot: D keeps circles for recording.
                        lane(width: 8) {
                            RoundedRectangle(cornerRadius: 2, style: .continuous)
                                .fill(LibraryPalette.textTertiary)
                                .frame(width: 6, height: 6)
                                .padding(.top, 12)
                        }
                        bodyText(point)
                    }
                }
            }

        case .outline(let items):
            shell("outline") {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .top, spacing: 16) {
                        // Reserved whether or not the server sent a `startMs`, which keeps the
                        // headings of a mixed outline on one line.
                        lane(width: 48, alignment: .leading) {
                            if let startMs = item.startMs {
                                Text(verbatim: CaptureCardText.timestamp(ms: startMs))
                                    .libraryText(LibraryType.outlineTime)
                                    .foregroundStyle(LibraryPalette.textFaint)
                            }
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: item.heading)
                                .libraryText(LibraryType.itemTitle)
                                .foregroundStyle(LibraryPalette.textPrimary)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.vertical, 2)
                            ForEach(Array(item.points.enumerated()), id: \.offset) { _, point in
                                bodyText(point)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }

        case .definitions(let definitions):
            shell("definitions") {
                ForEach(Array(definitions.enumerated()), id: \.offset) { index, definition in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: definition.term)
                            .libraryText(LibraryType.itemTitle)
                            .foregroundStyle(LibraryPalette.textPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                        bodyText(definition.definition)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    // A rule under every definition but the last: a trailing hairline above the
                    // next section's heading would read as that heading's.
                    .padding(.bottom, index == definitions.count - 1 ? 0 : 14)
                    .overlay(alignment: .bottom) {
                        if index != definitions.count - 1 {
                            Rectangle().fill(LibraryPalette.hairline).frame(height: 1)
                        }
                    }
                }
            }

        case .examQuestions(let questions):
            shell("examQuestions") {
                ForEach(Array(questions.enumerated()), id: \.offset) { index, question in
                    HStack(alignment: .top, spacing: 16) {
                        lane(width: 48, alignment: .leading) {
                            Text(verbatim: String(format: "%02d", index + 1))
                                .libraryText(LibraryType.outlineTime)
                                .foregroundStyle(LibraryPalette.textFaint)
                        }
                        VStack(alignment: .leading, spacing: 10) {
                            Text(verbatim: question.question)
                                .libraryText(LibraryType.itemTitle)
                                .foregroundStyle(LibraryPalette.textPrimary)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.vertical, 2)
                            Text(verbatim: question.answer)
                                .libraryText(LibraryType.cardSummary)
                                .foregroundStyle(LibraryPalette.textSecondary)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.vertical, 14)
                                .padding(.horizontal, 18)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(
                                    RoundedRectangle(cornerRadius: LibraryMetrics.radiusCard, style: .continuous)
                                        .fill(LibraryPalette.raised)
                                )
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }

        case .actionItems(let items):
            shell("actionItems") {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .top, spacing: 14) {
                        // A **static marker**, not a checkbox. Nothing on `ActionItem` records
                        // completion and this window writes nothing, so a square that could be
                        // clicked and would forget is worse than a square that is a bullet.
                        lane(width: 16) {
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .strokeBorder(LibraryPalette.textQuiet, lineWidth: 1.5)
                                .frame(width: 15, height: 15)
                                .padding(.top, 8)
                        }
                        VStack(alignment: .leading, spacing: 0) {
                            bodyText(item.text)
                            if let owner = item.owner, !owner.isEmpty {
                                Text(verbatim: owner)
                                    .libraryText(LibraryType.statusLine)
                                    .foregroundStyle(LibraryPalette.textQuiet)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        // Reserved whether or not there is a date. This is the column.
                        lane(width: 96, alignment: .trailing) {
                            if let dueDate = item.dueDate, !dueDate.isEmpty {
                                Text(verbatim: dueDate)
                                    .libraryText(LibraryType.outlineTime)
                                    .foregroundStyle(LibraryPalette.textFaint)
                                    .multilineTextAlignment(.trailing)
                            }
                        }
                    }
                }
            }

        case .subject(let subject):
            SubjectSectionView(subject, tint: tint)
        }
    }

    // MARK: - Pieces

    /// A section's heading and its rows.
    ///
    /// The heading is `SectionCatalogue.heading(for:)`, **not** a string written here, which is
    /// what makes the Mac and the phone agree. The key is a literal because
    /// `NoteSections.Section.key` is internal to MurmurKit; the spellings are the catalogue's own
    /// and `SectionCatalogueTests` pins the headings they read.
    @ViewBuilder
    private func shell<Content: View>(
        _ key: String, @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            NoteSectionHeading(key: key)
            content()
        }
    }

    private func bodyText(_ text: String) -> some View {
        NoteBodyText(text: text)
    }

    /// A fixed-width lane or trailing slot. **Applied whether or not it has content**, which is
    /// the whole mechanism: see the layout rule above.
    private func lane<Content: View>(
        width: CGFloat, alignment: Alignment = .center, @ViewBuilder content: () -> Content
    ) -> some View {
        content().frame(width: width, alignment: alignment)
    }
}

/// "Summary", "Outline", a subject's section: 17/22 bold, white.
private struct NoteSectionHeading: View {
    let key: String

    var body: some View {
        Text(verbatim: SectionCatalogue.heading(for: key))
            .libraryText(LibraryType.sectionHeading)
            .foregroundStyle(LibraryPalette.textPrimary)
            .accessibilityAddTraits(.isHeader)
    }
}

/// Note body at the reading size, 17/30.
private struct NoteBodyText: View {
    let text: String

    var body: some View {
        Text(verbatim: text)
            .libraryText(LibraryType.body)
            .foregroundStyle(LibraryPalette.textBody)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A section with no typed shape here: twenty keys from the six subject templates, plus whatever a
/// future subject adds.
///
/// One generic renderer rather than twenty views: twenty bespoke types would be twenty chances to
/// miss one, and a key this build has never heard of must still reach the reader. It arrives with
/// a derived heading and is drawn like any other.
private struct SubjectSectionView: View {

    let subject: SubjectSection
    let tint: FolderTint

    init(_ subject: SubjectSection, tint: FolderTint) {
        self.subject = subject
        self.tint = tint
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            NoteSectionHeading(key: subject.key)

            ForEach(Array(subject.items.enumerated()), id: \.offset) { _, item in
                switch item {
                case .text(let text):
                    // `themes` and `watchOut` arrive as lists of bare strings.
                    NoteBodyText(text: text)
                case .record(let fields) where subject.key == "results":
                    keyResult(fields)
                case .record(let fields):
                    record(fields)
                }
            }
        }
    }

    /// The key result: a panel in the folder's pastel, the label in the pastel's date ink, the
    /// statement at 26/34 in ink.
    ///
    /// `results` is a `SubjectSection` with the catalogue fields `name`, `statement`,
    /// `conditions`. All three survive: `name` is the label and falls back to "Key result";
    /// `statement` is the body, falling back to the first other field so a malformed record
    /// still shows something, and that field is then not repeated beneath; anything else is drawn
    /// under it in the secondary ink.
    private func keyResult(_ fields: [SubjectField]) -> some View {
        let name = value("name", in: fields)
        let statementField = fields.first { $0.label == "statement" }
            ?? fields.first { $0.label != "name" }
        let rest = fields.filter { $0.label != "name" && $0.label != statementField?.label }

        return VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: name ?? "Key result")
                .libraryText(LibraryType.label)
                .foregroundStyle(LibraryPalette.dateInk(tint))
            if let statement = statementField?.value {
                Text(verbatim: statement)
                    .libraryText(LibraryType.resultStatement)
                    .foregroundStyle(LibraryPalette.inkOnCard)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(Array(rest.enumerated()), id: \.offset) { _, field in
                Text(verbatim: field.value)
                    .libraryText(LibraryType.cardSummary)
                    .foregroundStyle(LibraryPalette.inkOnCardSecondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 20)
        .padding(.horizontal, 22)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: LibraryMetrics.radiusCard, style: .continuous)
                .fill(LibraryPalette.fill(tint))
        )
    }

    /// One labelled record, on a raised panel.
    ///
    /// The first field in catalogue order leads the panel and loses its label, because that field
    /// is what identifies the record (`title`, `name`, `term`, `problem`, `choice`, and equally
    /// `codeSnippets`' `language` or `chronology`' `date`). Every remaining field keeps its
    /// label, in a fixed lane. The fields arrive already in catalogue order from
    /// `NoteSections.sweep`, so this view does no sorting.
    ///
    /// **This is also the diagrams renderer.** The backend's `diagrams` emits title, axes, curves
    /// and shift as *words*, by design, so a diagram can be redrawn from the notes alone.
    private func record(_ fields: [SubjectField]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if let title = fields.first {
                Text(verbatim: title.value)
                    .libraryText(LibraryType.itemTitle)
                    .foregroundStyle(LibraryPalette.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            ForEach(Array(fields.dropFirst().enumerated()), id: \.offset) { _, field in
                HStack(alignment: .firstTextBaseline, spacing: 16) {
                    // `derivedHeading` reused for a *field* label: `appliesWhen` becomes
                    // "Applies when". Tertiary, because faint fails on the raised panel.
                    Text(verbatim: SectionCatalogue.derivedHeading(for: field.label))
                        .libraryText(LibraryType.label)
                        .foregroundStyle(LibraryPalette.textTertiary)
                        .frame(width: 96, alignment: .leading)
                    Text(verbatim: field.value)
                        .libraryText(LibraryType.cardSummary)
                        .foregroundStyle(LibraryPalette.textBody)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .padding(.vertical, 18)
        .padding(.horizontal, 22)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: LibraryMetrics.radiusCard, style: .continuous)
                .fill(LibraryPalette.raised)
        )
    }

    private func value(_ label: String, in fields: [SubjectField]) -> String? {
        fields.first { $0.label == label }?.value
    }
}
