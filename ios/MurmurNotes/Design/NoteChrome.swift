import SwiftUI

/// A note section's title, drawn the one way every section on the note screen draws it.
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

/// A titled group of rows in the note screen's own colours. The typed sections, the version block
/// and `SubjectSectionView` all go through this, so a header or row surface cannot differ between
/// a section the app has a shape for and one it does not.
struct NoteSection<Content: View>: View {
    let title: String
    let content: Content

    @Environment(\.murmurTheme) private var theme

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        SwiftUI.Section {
            content
        } header: {
            NoteSectionHeader(title: title)
        }
        .listRowBackground(theme.palette.paperRaised)
    }
}
