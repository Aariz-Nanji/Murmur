import MurmurKit
import SwiftUI

/// Draws any note section the app has no typed shape for: all twenty the six subject templates
/// emit, and anything a future subject adds.
///
/// One view rather than twenty, because every one of them is the same shape underneath: a list
/// of entries, each either a bare string or a record of a few labelled strings. Twenty
/// hand-written views would be twenty places for a new section to be forgotten, and the
/// forgetting would be silent.
struct SubjectSectionView: View {
    let section: SubjectSection

    @Environment(\.murmurTheme) private var theme

    var body: some View {
        NoteSection(SectionCatalogue.heading(for: section.key)) {
            // Position as identity, for the reason given above `notesView` in `CaptureDetailView`:
            // a model repeating an entry verbatim is ordinary output.
            ForEach(section.items.indices, id: \.self) { index in
                // `switch`, not an `if case`: a section of bare strings (`themes`, `watchOut`) and
                // a section of records are both normal, and the compiler should be what says so
                // when a third shape is added.
                switch section.items[index] {
                case .text(let line):
                    Text(line)
                        .murmurText(.body)
                        .foregroundStyle(theme.palette.inkDark)
                        .fixedSize(horizontal: false, vertical: true)
                case .record(let fields):
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(fields.indices, id: \.self) { field in
                            row(fields[field], asTitle: field == 0 && titlesItsFirstField)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        }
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

    /// A record's title field carries the weight and the rest read as detail under it; see
    /// `titlesItsFirstField` for when a record is allowed one.
    ///
    /// Every value is allowed to wrap onto as many lines as it has: a list of steps or evidence
    /// arrives joined with newlines, and a fixed one-line height would show only its first.
    @ViewBuilder
    private func row(_ field: SubjectField, asTitle: Bool) -> some View {
        if asTitle {
            Text(field.value)
                .murmurText(.rowSelected)
                .foregroundStyle(theme.palette.inkDark)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            VStack(alignment: .leading, spacing: 2) {
                // `derivedHeading`, not `heading`: this is a field label, not a section key, and
                // asking the catalogue for a section it does not have would work only by accident.
                Text(SectionCatalogue.derivedHeading(for: field.label))
                    .murmurText(.micro)
                    .foregroundStyle(theme.palette.inkDarkMuted)
                Text(field.value)
                    .murmurText(.body)
                    .foregroundStyle(theme.palette.inkDark)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
