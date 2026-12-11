import MurmurKit
import SwiftUI

// The small pieces every Drive screen shares. Drawn entirely through `\.murmurTheme`, on top of
// `SheetChrome`'s groups and buttons; there is no colour literal here.

/// One tappable row inside a `GroupSurface`: a label, an optional value, and a chevron.
///
/// At least 44 pt tall at every text size, and one VoiceOver element whose label is the visible
/// text, so what is heard is what is read.
struct DriveRow: View {

    let title: String
    var value: String?
    var showsChevron = true
    /// A checkmark, for the current choice in a list of choices. Also spoken as "selected".
    var isSelected = false
    var hint: String?
    let action: () -> Void

    @Environment(\.murmurTheme) private var theme
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let contentLayout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(alignment: .center, spacing: 12))

        Button(action: action) {
            HStack(spacing: 12) {
                contentLayout {
                    Text(title)
                        .murmurText(.row)
                        .foregroundStyle(theme.palette.ink)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)

                    if !typeSize.isAccessibilitySize {
                        Spacer(minLength: 8)
                    }

                    if let value {
                        Text(value)
                            .murmurText(.rowSelected)
                            .foregroundStyle(theme.palette.inkMuted)
                            .multilineTextAlignment(typeSize.isAccessibilitySize ? .leading : .trailing)
                            .monospacedDigit()
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(theme.palette.accent)
                        .accessibilityHidden(true)
                }

                if showsChevron {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(theme.palette.inkMuted)
                        .accessibilityHidden(true)
                }
            }
            .padding(.vertical, 14)
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(RowPress())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityHint(hint ?? "")
    }
}

/// A line inside a `GroupSurface` that is read, not tapped.
struct DriveInfoRow: View {

    let text: String
    var style: MurmurTextStyle = .row

    @Environment(\.murmurTheme) private var theme

    var body: some View {
        Text(text)
            .murmurText(style)
            .foregroundStyle(theme.palette.ink)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .padding(.vertical, 8)
            .padding(.horizontal, 16)
    }
}

/// The hairline between rows of one group.
struct DriveRowDivider: View {
    @Environment(\.murmurTheme) private var theme

    var body: some View {
        Rectangle()
            .fill(theme.palette.hairline)
            .frame(height: 1)
            .padding(.leading, 16)
            .accessibilityHidden(true)
    }
}

/// The dark state chip: "Can't reach Drive", "Folder not found". Failure is said in words, never
/// in a hue (the spec's "No new hue").
struct DriveStateChip: View {

    let text: String

    @Environment(\.murmurTheme) private var theme

    var body: some View {
        // The D dark chip (`DarkChip`): #1C1C1C, radius 8, white 13pt semibold.
        DarkChip(text: text)
    }
}

/// A secondary action: the outlined, unaccented companion to `WideAccentButton`.
struct WideQuietButton: View {

    let title: String
    let systemImage: String
    var isDisabled = false
    let action: () -> Void

    @Environment(\.murmurTheme) private var theme

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: systemImage)
                    .font(.system(size: 15, weight: .semibold))
                Text(title)
                    .murmurText(.chip)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .minimumScaleFactor(0.7)
            }
            .foregroundStyle(isDisabled ? theme.palette.inkMuted : theme.palette.ink)
            .frame(maxWidth: .infinity, minHeight: 44)
            .padding(.vertical, 12)
            // The D secondary button: `control`, radius 14, white label (or `tertiary` when disabled).
            .background(
                theme.palette.control,
                in: RoundedRectangle(cornerRadius: PastelMetrics.controlRadius, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(PressedFill())
        .disabled(isDisabled)
    }
}

/// An error sentence under a group, in words. `attention` is the theme's only "look here" colour,
/// and the sentence carries the meaning without it.
struct DriveErrorNote: View {

    let text: String

    @Environment(\.murmurTheme) private var theme

    var body: some View {
        Label {
            Text(text)
                .murmurText(.captionMuted)
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "exclamationmark.triangle")
                .accessibilityHidden(true)
        }
        .foregroundStyle(theme.palette.attention)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, theme.metrics.gutter + 4)
    }
}

/// Shown when the server answered `503 not_configured`, wherever Drive would otherwise be.
struct DriveNotConfiguredNote: View {
    var body: some View {
        GroupSurface {
            DriveInfoRow(text: DriveExportText.message(for: .notConfigured))
        }
    }
}

/// The standard sheet body for the Drive screens: grab handle, heading with Done, then content.
struct DriveSheetBody<Content: View>: View {

    let title: String
    var subtitle: String?
    @ViewBuilder let content: () -> Content

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            SheetGrabHandle()
                .frame(maxWidth: .infinity)
            ScreenHeading(title: title, subtitle: subtitle) { dismiss() }
                .padding(.bottom, 14)

            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    content()
                    Color.clear.frame(height: 16)
                }
                .padding(.top, 12)
                .padding(.bottom, 16)
            }
            .scrollIndicators(.hidden)
        }
        // The sheet is always the dark ground, so the system's own controls (the segmented
        // picker, the switch's off track, menus) are told so whatever the phone's setting.
        .environment(\.colorScheme, .dark)
        .murmurSheet()
    }
}
