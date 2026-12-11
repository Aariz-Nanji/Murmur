import SwiftUI
import MurmurKit

// The note screen's pieces, D · Pastel Cards (board 07 Lecture note, U5, F4): dark only, the
// lecture's folder pastel for section swatches, records and marks, ink on every pastel.

// MARK: - The lecture's colour, for everything inside its note

private struct NoteTintKey: EnvironmentKey {
    static let defaultValue: FolderTint = .none
}

extension EnvironmentValues {
    /// The folder tint of the lecture on screen. Set once by `CaptureDetailView`, so a section, a
    /// record card and a mark cannot disagree about which pastel they belong to.
    var noteTint: FolderTint {
        get { self[NoteTintKey.self] }
        set { self[NoteTintKey.self] = newValue }
    }
}

// MARK: - Sections

/// A note section's title: a 10pt swatch in the folder pastel and 20pt semibold white.
struct NoteSectionHeader: View {
    let title: String
    var trailing: String?

    @Environment(\.murmurTheme) private var theme
    @Environment(\.noteTint) private var tint

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .fill(theme.palette.fill(for: tint))
                .frame(width: PastelMetrics.swatch, height: PastelMetrics.swatch)
                .accessibilityHidden(true)
            Text(title)
                .murmurText(.noteHeading)
                .foregroundStyle(theme.palette.ink)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            if let trailing {
                Text(trailing)
                    .murmurText(.cardMeta)
                    .foregroundStyle(theme.palette.fill(for: tint))
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// A titled block of the note. The typed sections, the version block and `SubjectSectionView` all
/// go through this, so a section the app has a shape for and one it does not are drawn alike.
struct NoteSection<Content: View>: View {
    let title: String
    let content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            NoteSectionHeader(title: title)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Body text on charcoal: 17 / 27 in `body` (#F2F2F2).
struct NoteBodyText: View {
    let text: String

    @Environment(\.murmurTheme) private var theme

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .murmurText(.body)
            .foregroundStyle(theme.palette.inkBody)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A bulleted line: a small pastel square, then body text.
struct NoteBullet: View {
    let text: String

    @Environment(\.murmurTheme) private var theme
    @Environment(\.noteTint) private var tint

    init(_ text: String) { self.text = text }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                .fill(theme.palette.fill(for: tint))
                .frame(width: 6, height: 6)
                .alignmentGuide(.firstTextBaseline) { $0[.bottom] + 2 }
                .accessibilityHidden(true)
            NoteBodyText(text)
        }
    }
}

/// A record on a filled pastel card — a result, an equation, a worked example. Ink on the pastel;
/// a field's label in the pastel's own date ink (≥ 4.5:1 on its fill).
struct NoteRecordCard: View {

    struct Field: Hashable {
        var label: String?
        var value: String
        var isTitle = false
        var isQuiet = false
    }

    let fields: [Field]

    @Environment(\.murmurTheme) private var theme
    @Environment(\.noteTint) private var tint

    var body: some View {
        let palette = theme.palette
        VStack(alignment: .leading, spacing: 8) {
            ForEach(fields.indices, id: \.self) { index in
                let field = fields[index]
                VStack(alignment: .leading, spacing: 2) {
                    if let label = field.label {
                        Text(label)
                            .murmurText(.micro)
                            .foregroundStyle(palette.mutedInk(on: tint))
                    }
                    Text(field.value)
                        .murmurText(field.isTitle ? .noteRecordTitle : .noteRecordBody)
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
}

// MARK: - Marks

/// "You marked this · 27:41" over what was being said: a 2pt pastel rim on charcoal (board U5).
struct MarkQuoteCard: View {
    let time: String
    let word: String?
    let quote: String?

    @Environment(\.murmurTheme) private var theme
    @Environment(\.noteTint) private var tint
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let palette = theme.palette
        let pastel = palette.fill(for: tint)
        // Stacked at accessibility sizes, like `TranscriptLine`: side by side, the heading and the
        // word badge squeeze each other to a word per line.
        let header = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
            : AnyLayout(HStackLayout(alignment: .center, spacing: 8))

        VStack(alignment: .leading, spacing: 8) {
            header {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: "bookmark.fill")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(pastel)
                        .accessibilityHidden(true)
                    Text("You marked this · \(time)")
                        .murmurText(.markHeading)
                        .foregroundStyle(pastel)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let word, !word.isEmpty {
                    Text(word)
                        .murmurText(.stateChip)
                        .foregroundStyle(palette.ink)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(palette.control, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
            }
            if let quote, !quote.isEmpty {
                Text("“\(quote)”")
                    .murmurText(.body)
                    .foregroundStyle(palette.ink)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 14)
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(
            RoundedRectangle(cornerRadius: PastelMetrics.cardRadius, style: .continuous)
                .strokeBorder(pastel, lineWidth: PastelMetrics.rimWidth)
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Mark at \(time)\(word.map { ", \($0)" } ?? ""). \(quote ?? "")")
    }
}

// MARK: - Transcript

/// One timed passage. A marked one has its time in the pastel with a bookmark, and a 3pt pastel
/// rule beside the words (board F4). Time above the words at accessibility sizes.
struct TranscriptRow: View {
    let time: String
    let text: String
    var isMarked = false

    @Environment(\.murmurTheme) private var theme
    @Environment(\.noteTint) private var tint
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 14))

        layout {
            VStack(alignment: .leading, spacing: 6) {
                Text(time)
                    .murmurText(isMarked ? .markTimeMarked : .cardMeta)
                    .foregroundStyle(isMarked ? theme.palette.fill(for: tint) : theme.palette.inkQuiet)
                if isMarked && !typeSize.isAccessibilitySize {
                    Image(systemName: "bookmark.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(theme.palette.fill(for: tint))
                        .accessibilityHidden(true)
                }
            }
            .frame(minWidth: typeSize.isAccessibilitySize ? nil : 48, alignment: .leading)

            Text(text)
                .murmurText(.body)
                .foregroundStyle(theme.palette.inkBody)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, isMarked ? 14 : 0)
                .overlay(alignment: .leading) {
                    if isMarked {
                        RoundedRectangle(cornerRadius: 1.5)
                            .fill(theme.palette.fill(for: tint))
                            .frame(width: 3)
                    }
                }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(isMarked ? "Marked, \(time). \(text)" : "\(time). \(text)")
    }
}

// MARK: - Banners on the note screen

/// A dashed pastel banner: "New version coming · Your current notes stay until it arrives."
struct NoteBanner: View {
    let systemImage: String
    let title: String
    let message: String

    @Environment(\.murmurTheme) private var theme
    @Environment(\.noteTint) private var tint

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: PastelMetrics.cardRadius, style: .continuous)
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: systemImage)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(theme.palette.fill(for: tint))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .murmurText(.rowSelected)
                    .foregroundStyle(theme.palette.ink)
                Text(message)
                    .murmurText(.captionMuted)
                    .foregroundStyle(theme.palette.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 14)
        .padding(.horizontal, 16)
        .background(shape.fill(theme.palette.groundRaised))
        .overlay(
            shape.strokeBorder(
                theme.palette.fill(for: tint),
                style: StrokeStyle(lineWidth: PastelMetrics.outlineWidth, dash: PastelMetrics.dash)
            )
        )
        .accessibilityElement(children: .combine)
    }
}
