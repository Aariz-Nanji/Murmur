import MurmurKit
import SwiftUI

/// A note section's title, drawn the one way every section on the note screen draws it, so the
/// typed sections in `CaptureDetailView` and the subject ones here cannot drift apart.
struct NoteSectionHeader: View {
    let title: String

    @Environment(\.murmurTheme) private var theme

    var body: some View {
        Text(title)
            .murmurText(.caption)
            .foregroundStyle(theme.palette.inkDarkMuted)
            .textCase(.uppercase)
    }
}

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
        SwiftUI.Section {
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
                            row(fields[field], isFirst: field == 0)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        } header: {
            NoteSectionHeader(title: SectionCatalogue.heading(for: section.key))
        }
        .listRowBackground(theme.palette.paperRaised)
    }

    /// The first field of a record is its name (the equation's name, the quotation itself), so it
    /// carries the weight and the rest read as detail under it.
    ///
    /// Every value is allowed to wrap onto as many lines as it has: a list of steps or evidence
    /// arrives joined with newlines, and a fixed one-line height would show only its first.
    @ViewBuilder
    private func row(_ field: SubjectField, isFirst: Bool) -> some View {
        if isFirst {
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
