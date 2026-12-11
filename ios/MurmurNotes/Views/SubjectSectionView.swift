import MurmurKit
import SwiftUI

/// Draws any note section the app has no typed shape for: all twenty the six subject templates
/// emit, and anything a future subject adds.
///
/// One view rather than twenty, because every one of them is the same shape underneath: a list
/// of entries, each either a bare string or a record of a few labelled strings. Twenty
/// hand-written views would be twenty places for a new section to be forgotten, and the
/// forgetting would be silent.
///
/// D · Pastel Cards (board 07): a bare string is a bulleted line on charcoal; a record is a filled
/// card in the lecture's folder pastel, ink on it.
struct SubjectSectionView: View {
    let section: SubjectSection
    var highlightQuery: String? = nil
    var sectionScrollPrefix: String? = nil

    @Environment(\.murmurTheme) private var theme
    @Environment(\.noteTint) private var tint
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.currentMatch) private var currentMatch

    /// Short pastel record sections drawn in Paper 07's 2-column grid (collapsing to 1 column at
    /// accessibility Dynamic Type or when an individual card is long).
    private static let twoColumnKeys: Set<String> = [
        "results", "equations", "figures", "chronology", "complexity",
    ]

    var body: some View {
        NoteSection(SectionCatalogue.heading(for: section.key)) {
            if usesTwoColumns {
                MasonryLayout(columns: 2, spacing: PastelMetrics.cardGap) {
                    ForEach(section.items.indices, id: \.self) { index in
                        itemView(at: index)
                            .masonrySpansAllColumns(isWideRecord(section.items[index]))
                    }
                }
            } else {
                // Position as identity, for the reason given above `notesView` in `CaptureDetailView`:
                // a model repeating an entry verbatim is ordinary output.
                ForEach(section.items.indices, id: \.self) { index in
                    itemView(at: index)
                }
            }
        }
    }

    private var usesTwoColumns: Bool {
        guard !typeSize.isAccessibilitySize,
              Self.twoColumnKeys.contains(section.key),
              section.items.count >= 2
        else { return false }
        return section.items.allSatisfy {
            if case .record = $0 { return true }
            return false
        }
    }

    private func isWideRecord(_ item: SubjectItem) -> Bool {
        guard case .record(let fields) = item else { return true }
        let totalLength = fields.reduce(0) { $0 + $1.value.count }
        return totalLength > 140 || fields.contains { $0.value.contains("\n") }
    }

    @ViewBuilder
    private func itemView(at index: Int) -> some View {
        let content: AnyView = {
            // `switch`, not an `if case`: a section of bare strings (`themes`, `watchOut`) and
            // a section of records are both normal, and the compiler should be what says so
            // when a third shape is added.
            switch section.items[index] {
            case .text(let line):
                if let query = activeQuery {
                    return AnyView(highlightedBullet(line, query: query, key: key(index, 0)))
                }
                return AnyView(NoteBullet(line))
            case .record(let fields):
                let cardFields = fields.indices.map { field in
                    card(fields[field], asTitle: field == 0 && titlesItsFirstField)
                }
                if let query = activeQuery {
                    return AnyView(highlightedRecordCard(fields: cardFields, query: query, itemIndex: index))
                }
                return AnyView(NoteRecordCard(fields: cardFields))
            }
        }()

        if let prefix = sectionScrollPrefix {
            content.modifier(MatchAnchor(anchor: CaptureDetailView.itemAnchor(prefix, index)))
        } else {
            content
        }
    }

    private var activeQuery: String? {
        guard let highlightQuery, highlightQuery.count >= 2 else { return nil }
        return highlightQuery
    }

    /// The search key of field `part` of item `index`, as `CaptureDetailView.searchFields` names it.
    private func key(_ index: Int, _ part: Int) -> String {
        CaptureDetailView.key(CaptureDetailView.itemAnchor(sectionScrollPrefix ?? "", index), part)
    }

    private func highlightedBullet(_ text: String, query: String, key: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                .fill(theme.palette.fill(for: tint))
                .frame(width: 6, height: 6)
                .alignmentGuide(.firstTextBaseline) { $0[.bottom] + 2 }
                .accessibilityHidden(true)
            Text(bulletText(text, query: query, key: key))
                .murmurText(.body)
                .modifier(OccurrenceMarker(
                    prefix: prefix(text, key: key).map { bulletText($0, query: query, key: key) }, style: .body
                ))
                .foregroundStyle(theme.palette.inkBody)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func bulletText(_ text: String, query: String, key: String) -> AttributedString {
        Self.attributed(
            text, query: query, style: .body, typeSize: typeSize, emphasis: theme.palette.fill(for: tint),
            current: Self.currentOccurrence(for: key, in: currentMatch),
            currentFill: theme.palette.fill(for: tint), currentInk: theme.palette.inkOnCard
        )
    }

    private func recordText(_ text: String, query: String, key: String, style: MurmurTextStyle) -> AttributedString {
        let palette = theme.palette
        return Self.attributed(
            text, query: query, style: style, typeSize: typeSize, emphasis: palette.inkOnCard, underline: true,
            current: Self.currentOccurrence(for: key, in: currentMatch),
            currentFill: palette.ground, currentInk: palette.ink
        )
    }

    /// The text up to the current occurrence, when `key` holds it (see `OccurrenceMarker`).
    private func prefix(_ text: String, key: String) -> String? {
        guard let currentMatch, currentMatch.hit.key == key else { return nil }
        return DetailSearch.prefix(through: currentMatch.hit, in: text)
    }

    private func highlightedRecordCard(fields: [NoteRecordCard.Field], query: String, itemIndex: Int) -> some View {
        let palette = theme.palette
        return VStack(alignment: .leading, spacing: 8) {
            ForEach(fields.indices, id: \.self) { index in
                let field = fields[index]
                let style: MurmurTextStyle = field.isTitle ? .noteRecordTitle : .noteRecordBody
                VStack(alignment: .leading, spacing: 2) {
                    if let label = field.label {
                        Text(label)
                            .murmurText(.micro)
                            .foregroundStyle(palette.mutedInk(on: tint))
                    }
                    let fieldKey = key(itemIndex, index)
                    Text(recordText(field.value, query: query, key: fieldKey, style: style))
                        .murmurText(style)
                        .modifier(OccurrenceMarker(
                            prefix: prefix(field.value, key: fieldKey).map { recordText($0, query: query, key: fieldKey, style: style) },
                            style: style
                        ))
                        .foregroundStyle(field.isQuiet ? palette.mutedInk(on: tint) : palette.inkOnCard)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            palette.fill(for: tint),
            in: RoundedRectangle(cornerRadius: PastelMetrics.cardRadius, style: .continuous)
        )
        .accessibilityElement(children: .combine)
    }

    static func attributed(
        _ text: String,
        query: String,
        style: MurmurTextStyle,
        typeSize: DynamicTypeSize,
        emphasis: Color,
        underline: Bool = false,
        current: Int? = nil,
        currentFill: Color? = nil,
        currentInk: Color? = nil
    ) -> AttributedString {
        var attributed = AttributedString(text)
        let size = style.scaledSize(for: typeSize)
        let bold = Font(MurmurFontFace.semibold.uiFont(fixedSize: size))
        // The same ranges the match bar counts, so "2 of 5" and the filled word agree.
        for (occurrence, range) in DetailSearch.ranges(of: query, in: text).enumerated() {
            guard let lower = AttributedString.Index(range.lowerBound, within: attributed),
                  let upper = AttributedString.Index(range.upperBound, within: attributed) else { continue }
            attributed[lower..<upper].font = bold
            if occurrence == current {
                // The current match: filled, not only coloured, so it is findable among the rest.
                attributed[lower..<upper].foregroundColor = currentInk ?? emphasis
                attributed[lower..<upper].backgroundColor = currentFill
                attributed[lower..<upper].underlineStyle = .single
            } else {
                attributed[lower..<upper].foregroundColor = emphasis
                if underline { attributed[lower..<upper].underlineStyle = .single }
            }
        }
        return attributed
    }

    /// Which occurrence in the text named `key` is the current match, if any.
    static func currentOccurrence(for key: String, in match: CurrentMatch?) -> Int? {
        guard let match, match.hit.key == key else { return nil }
        return match.hit.occurrence
    }

    /// Whether the first field of a record may stand as its unlabelled title.
    ///
    /// Only for a key the catalogue knows, and the distinction matters. A known key has a field
    /// order, so the field that comes first is the one chosen to be the name — the equation's
    /// name, the quotation itself — and labelling it "Name" would be noise.
    ///
    /// An unknown key has no field order at all, so its fields sort alphabetically and whichever
    /// happens to come first is arbitrary. Drawing *that* unlabelled would silently lose the one
    /// label a reader cannot guess: a `practicals` section the server adds tomorrow would show its
    /// apparatus as a bare heading with nothing saying it is the apparatus. Forward compatibility
    /// is the reason this view exists, so it keeps the label in exactly that case.
    private var titlesItsFirstField: Bool { SectionCatalogue.isKnown(section.key) }

    /// A record's title field carries the weight and the rest read as detail under it, each with
    /// its label. Every value wraps onto as many lines as it has: a list of steps arrives joined
    /// with newlines.
    private func card(_ field: SubjectField, asTitle: Bool) -> NoteRecordCard.Field {
        if asTitle {
            return NoteRecordCard.Field(label: nil, value: field.value, isTitle: true)
        }
        // `derivedHeading`, not `heading`: this is a field label, not a section key, and asking
        // the catalogue for a section it does not have would work only by accident.
        return NoteRecordCard.Field(label: SectionCatalogue.derivedHeading(for: field.label), value: field.value)
    }
}
