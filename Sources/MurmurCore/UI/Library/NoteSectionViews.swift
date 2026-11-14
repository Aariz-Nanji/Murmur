import MurmurKit
import SwiftUI

/// One section of a note, drawn.
///
/// Switches over `NoteSections.Section`, which is exhaustive — a seventh typed section becomes a
/// compile error here rather than a section that silently stops being drawn. The order the
/// sections arrive in is `inReadingOrder`'s and is **not** this view's business, and neither is
/// the space between two sections or the pane's own insets: this draws one section from its
/// heading down.
///
/// Drawn from the Paper artboard "Note sections — Desktop" (`11G-0`), which is newer than the
/// design spec and is the authority for every number below. The spec describes the detail pane's
/// header and its summary; it does not describe this.
///
/// ### The layout rule, which is deliberate
///
/// Within a section, repeated rows share a **marker lane** of a fixed width — the outline's
/// timestamp, the question's number, the action item's square, the generic record's field label —
/// so every row's body text starts on one vertical line. Any trailing value sits in a slot that
/// **keeps its width when it is empty**, so the due dates form a column. Both are
/// `.frame(width:alignment:)` applied unconditionally with the content inside being what is
/// conditional; a `Spacer()` and a gap would let the column drift with the length of the text
/// beside it. The artboard draws an empty trailing slot on purpose, on its third action item.
///
/// ### Everything here is untrusted text
///
/// `Text(verbatim:)` throughout. These strings are a model's output over a transcript of a
/// stranger's voice, and `Text(_:)`'s `LocalizedStringKey` initialiser interprets markdown: a
/// lecturer who says "open bracket, click here" must not get a link.
struct NoteSectionView: View {

    let section: NoteSections.Section

    private let palette = MurmurPalette.warm

    init(_ section: NoteSections.Section) {
        self.section = section
    }

    var body: some View {
        switch section {
        case .summary(let text):
            // No heading. The summary is the note's opening paragraph and `UC-0` draws it as one —
            // an eyebrow reading `SUMMARY` above the first thing on the page says nothing. Every
            // other section gets its catalogue heading.
            Text(verbatim: text)
                .murmurText(MurmurType.noteBody)
                .foregroundStyle(palette.bodyInk)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)

        case .keyPoints(let points):
            // The one section with no drawn treatment on any artboard. Built from the same lane
            // rule as the rest: a 7pt accent dot in a fixed lane, body text beside it — the mark
            // the home pane's footer uses, at the size it uses.
            shell("keyPoints") {
                ForEach(Array(points.enumerated()), id: \.offset) { _, point in
                    HStack(alignment: .top, spacing: 14) {
                        lane(width: 9) {
                            Circle().fill(palette.accent).frame(width: 7, height: 7)
                                .padding(.top, 9)
                        }
                        bodyText(point)
                    }
                }
            }

        case .outline(let items):
            shell("outline") {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .top, spacing: 12) {
                        // The lane is reserved whether or not the server sent a `startMs`, which
                        // is what keeps the headings of a mixed outline on one line.
                        lane(width: 46, alignment: .leading) {
                            if let startMs = item.startMs {
                                Text(verbatim: CaptureCardText.timestamp(ms: startMs))
                                    .murmurText(MurmurType.marker)
                                    .foregroundStyle(palette.inkDarkMuted)
                            }
                        }
                        VStack(alignment: .leading, spacing: 7) {
                            Text(verbatim: item.heading)
                                .murmurText(MurmurType.itemTitle)
                                .foregroundStyle(palette.inkDark)
                                .fixedSize(horizontal: false, vertical: true)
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
                    VStack(alignment: .leading, spacing: 6) {
                        Text(verbatim: definition.term)
                            .murmurText(MurmurType.itemTitle)
                            .foregroundStyle(palette.inkDark)
                            .fixedSize(horizontal: false, vertical: true)
                        bodyText(definition.definition)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    // The rule goes under every definition but the last, as drawn: a trailing
                    // hairline above the next section's heading would read as that heading's.
                    .padding(.bottom, index == definitions.count - 1 ? 0 : 18)
                    .overlay(alignment: .bottom) {
                        if index != definitions.count - 1 {
                            Rectangle().fill(palette.hairlineLight).frame(height: 1)
                        }
                    }
                }
            }

        case .examQuestions(let questions):
            shell("examQuestions") {
                ForEach(Array(questions.enumerated()), id: \.offset) { index, question in
                    HStack(alignment: .top, spacing: 18) {
                        lane(width: 26, alignment: .leading) {
                            Text(verbatim: String(format: "%02d", index + 1))
                                .murmurText(MurmurType.markerNumber)
                                .foregroundStyle(palette.accent)
                        }
                        VStack(alignment: .leading, spacing: 10) {
                            Text(verbatim: question.question)
                                .murmurText(MurmurType.questionText)
                                .foregroundStyle(palette.inkDark)
                                .fixedSize(horizontal: false, vertical: true)
                            Text(verbatim: question.answer)
                                .murmurText(MurmurType.itemBody)
                                .foregroundStyle(palette.bodyInkSecondary)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.vertical, 14)
                                .padding(.horizontal, 18)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .fill(palette.paperRaised)
                                )
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }

        case .actionItems(let items):
            shell("actionItems") {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .top, spacing: 29) {
                        // A **static marker**, not a checkbox. Nothing on `ActionItem` records
                        // completion and this window writes nothing, so a square that could be
                        // clicked and would forget is worse than a square that is a bullet.
                        lane(width: 15) {
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .strokeBorder(palette.hairlineLight, lineWidth: 1.5)
                                .frame(width: 15, height: 15)
                                .padding(.top, 6)
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            bodyText(item.text)
                            // The artboard has no slot for an owner, and the field carries content.
                            // Degradation over discarding: a muted second line rather than a drop.
                            if let owner = item.owner, !owner.isEmpty {
                                Text(verbatim: owner)
                                    .murmurText(MurmurType.homeWorkingDetail)
                                    .foregroundStyle(palette.inkDarkMuted)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        // Reserved whether or not there is a date. This is the column.
                        lane(width: 88, alignment: .trailing) {
                            if let dueDate = item.dueDate, !dueDate.isEmpty {
                                Text(verbatim: dueDate)
                                    .murmurText(MurmurType.trailingValue)
                                    .foregroundStyle(palette.inkDarkMuted)
                                    .multilineTextAlignment(.trailing)
                            }
                        }
                    }
                }
            }

        case .subject(let subject):
            SubjectSectionView(subject)
        }
    }

    // MARK: - Pieces

    /// A section's heading and its rows.
    ///
    /// The heading is `SectionCatalogue.heading(for:)`, upper-cased — **not** a string written
    /// here. That is what makes the Mac and the phone agree, and it is why `actionItems` draws
    /// `ACTION ITEMS` where the artboard wrote `TO DO`: two platforms disagreeing about a heading
    /// is a worse outcome than one wrong word, and the catalogue is the single place to change it.
    /// The key is a literal because `NoteSections.Section.key` is internal to MurmurKit; the five
    /// spellings are the catalogue's own, and `SectionCatalogueTests` pins the headings they read.
    @ViewBuilder
    private func shell<Content: View>(
        _ key: String, @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(verbatim: SectionCatalogue.heading(for: key).uppercased())
                .murmurText(MurmurType.eyebrow)
                .foregroundStyle(palette.inkDarkMuted)
            content()
        }
    }

    /// Body text at the section's reading size.
    ///
    /// Not named `body`: `View`'s requirement is a property of that name, and a method beside it
    /// is a needless question for the next reader even where the compiler allows it.
    private func bodyText(_ text: String) -> some View {
        Text(verbatim: text)
            .murmurText(MurmurType.itemBody)
            .foregroundStyle(palette.bodyInk)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// A fixed-width lane or trailing slot. **Applied whether or not it has content**, which is
    /// the whole mechanism — see the layout rule above.
    private func lane<Content: View>(
        width: CGFloat, alignment: Alignment = .center, @ViewBuilder content: () -> Content
    ) -> some View {
        content().frame(width: width, alignment: alignment)
    }
}

/// A section with no typed shape here: twenty keys from the six subject templates, plus whatever a
/// future subject adds.
///
/// One generic renderer rather than twenty views, for `SubjectSection`'s own reason: twenty bespoke
/// types would be twenty chances to miss one, and a key this build has never heard of must still
/// reach the reader — it arrives with a derived heading and is drawn like any other.
private struct SubjectSectionView: View {

    let subject: SubjectSection

    private let palette = MurmurPalette.warm

    init(_ subject: SubjectSection) {
        self.subject = subject
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(verbatim: SectionCatalogue.heading(for: subject.key).uppercased())
                .murmurText(MurmurType.eyebrow)
                .foregroundStyle(palette.inkDarkMuted)

            ForEach(Array(subject.items.enumerated()), id: \.offset) { _, item in
                switch item {
                case .text(let text):
                    // `themes` and `watchOut` arrive as lists of bare strings. The enum is why
                    // this case cannot be forgotten.
                    Text(verbatim: text)
                        .murmurText(MurmurType.itemBody)
                        .foregroundStyle(palette.bodyInk)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                case .record(let fields) where subject.key == "results":
                    keyResult(fields)
                case .record(let fields):
                    record(fields)
                }
            }
        }
    }

    /// The accent-bordered callout `UC-0` draws.
    ///
    /// **This is the resolution of a contradiction in the spec**, which calls the key result one of
    /// "the six typed cases". It is not: `results` is a `SubjectSection` with the catalogue fields
    /// `name`, `statement`, `conditions`, so the drawn treatment has to live on this side of the
    /// switch. Keyed on `subject.key == "results"` and nothing else, so the twenty other keys are
    /// unaffected.
    ///
    /// All three fields survive. `name` becomes the eyebrow and falls back to `KEY RESULT` — the
    /// artboard's own words — when the record has no name; `statement` is the body, falling back to
    /// the first field that is not the name so a malformed record still shows something; anything
    /// else, `conditions` included, is drawn beneath as a muted line rather than dropped.
    private func keyResult(_ fields: [SubjectField]) -> some View {
        let name = value("name", in: fields)
        let statement = value("statement", in: fields)
            ?? fields.first { $0.label != "name" }?.value
        let rest = fields.filter { $0.label != "name" && $0.label != "statement" }

        return VStack(alignment: .leading, spacing: 9) {
            Text(verbatim: (name ?? "Key result").uppercased())
                .murmurText(MurmurType.eyebrow)
                .foregroundStyle(palette.accent)
            if let statement {
                Text(verbatim: statement)
                    .murmurText(MurmurType.calloutStatement)
                    .foregroundStyle(palette.inkDark)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(Array(rest.enumerated()), id: \.offset) { _, field in
                Text(verbatim: field.value)
                    .murmurText(MurmurType.fieldValue)
                    .foregroundStyle(palette.bodyInkSecondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 22)
        .padding(.horizontal, 26)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous).fill(palette.paperRaised)
        )
        .overlay(alignment: .leading) {
            // 3px, as drawn. `clipShape` so the border follows the card's radius rather than
            // sticking out past its corners.
            Rectangle().fill(palette.accent).frame(width: 3)
        }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    /// One labelled record, drawn as `11G-0`'s Diagrams card.
    ///
    /// The first field in catalogue order leads the card and loses its label, because that field is
    /// what identifies the record — `title`, `name`, `term`, `problem`, `choice`, and equally
    /// `codeSnippets`' `language` or `chronology`' `date`, all of which read as the card's heading
    /// rather than as one of its values. Every remaining field keeps its label, in the 62pt lane,
    /// upper-cased. The fields arrive already in catalogue order from `NoteSections.sweep`, so this
    /// view does no sorting; it is also why a record whose fields were all unrenderable never
    /// reaches here at all — `sweep` skips it, which is the spec's "a section with a malformed item
    /// shape is skipped".
    ///
    /// **This is also the diagrams renderer.** The backend's `diagrams` emits title, axes, curves
    /// and shift as *words*, by design, so a diagram can be redrawn from the notes alone. It emits
    /// no geometry, and the artboard's hand-drawn radian circle has no data behind it.
    private func record(_ fields: [SubjectField]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            if let title = fields.first {
                Text(verbatim: title.value)
                    .murmurText(MurmurType.itemTitle)
                    .foregroundStyle(palette.inkDark)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            ForEach(Array(fields.dropFirst().enumerated()), id: \.offset) { _, field in
                HStack(alignment: .top, spacing: 18) {
                    // `derivedHeading` reused for a *field* label — `appliesWhen` becomes
                    // `APPLIES WHEN`. It is the same camel-case-to-words problem the catalogue
                    // already solved, and a second copy of that rule here would be one to drift.
                    Text(verbatim: SectionCatalogue.derivedHeading(for: field.label).uppercased())
                        .murmurText(MurmurType.fieldLabel)
                        .foregroundStyle(palette.inkDarkMuted)
                        .frame(width: 62, alignment: .leading)
                    Text(verbatim: field.value)
                        .murmurText(MurmurType.fieldValue)
                        .foregroundStyle(palette.bodyInk)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .padding(.vertical, 22)
        .padding(.horizontal, 26)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous).fill(palette.paperRaised)
        )
    }

    private func value(_ label: String, in fields: [SubjectField]) -> String? {
        fields.first { $0.label == label }?.value
    }
}
