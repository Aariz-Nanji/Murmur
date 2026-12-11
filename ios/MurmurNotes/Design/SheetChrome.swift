import SwiftUI
import MurmurKit

/// The furniture every presented screen is built from — sheets, headings, grouped rows, buttons
/// and the tint swatches.
///
/// Shared so that Settings, Folders, the folder editor and the move sheet are one system, and so
/// that moving the app to D · Pastel Cards was a change to this file rather than to each of them:
/// several of those screens are drawn only through these pieces, and they took the new design from
/// here without being edited.
///
/// D values (DESIGN.md › Settings rows, Buttons, Shapes): groups on `raised` at radius 14 with no
/// border; group labels 15pt in `faint` on charcoal; a primary button is white with an ink label,
/// 56pt tall at radius 14; a secondary button is `control` with a white label; nothing casts a
/// shadow.

// MARK: - Sheets

extension View {
    /// Present this view as a Murmur sheet: charcoal ground, the D corner radius, no system grabber.
    func murmurSheet(detents: Set<PresentationDetent> = [.large]) -> some View {
        modifier(MurmurSheet(detents: detents))
    }
}

private struct MurmurSheet: ViewModifier {

    let detents: Set<PresentationDetent>

    @Environment(\.murmurTheme) private var theme

    func body(content: Content) -> some View {
        ZStack {
            FrostedBackdrop()
            content
        }
        .presentationBackground(theme.palette.ground)
        .presentationDetents(detents)
        .presentationDragIndicator(.hidden)
        .presentationCornerRadius(theme.metrics.sheetRadius)
    }
}

/// The handle at the top of a sheet.
struct SheetGrabHandle: View {

    @Environment(\.murmurTheme) private var theme

    var body: some View {
        Capsule()
            .fill(theme.palette.stagePending)
            .frame(width: 40, height: 5)
            .padding(.top, 10)
            .padding(.bottom, 18)
            .accessibilityHidden(true)
    }
}

// MARK: - Headings

/// A presented screen's title, with Done beside it.
struct ScreenHeading: View {

    let title: String
    let subtitle: String?
    let onDone: () -> Void

    @Environment(\.murmurTheme) private var theme

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Text(title)
                    .murmurText(.screenTitle)
                    .foregroundStyle(theme.palette.ink)
                    .lineLimit(2)
                    .minimumScaleFactor(0.55)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)

                if let subtitle {
                    Text(subtitle)
                        .murmurText(.subtitle)
                        .foregroundStyle(theme.palette.inkFaint)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Spacer(minLength: 8)

            DonePill(action: onDone)
        }
        .padding(.horizontal, theme.metrics.gutter)
    }
}

/// "Done": a `control` rounded rectangle with a white label, as on the D sheet boards.
struct DonePill: View {

    let action: () -> Void

    @Environment(\.murmurTheme) private var theme

    var body: some View {
        Button(action: action) {
            Text("Done")
                .murmurText(.button)
                .foregroundStyle(theme.palette.ink)
                .lineLimit(1)
                .padding(.horizontal, 18)
                .frame(minHeight: 44)
                .background(
                    RoundedRectangle(cornerRadius: PastelMetrics.controlRadius, style: .continuous)
                        .fill(theme.palette.control)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(PressedFill())
    }
}

// MARK: - Pushed pages (boards S1–S3, F1)

/// "‹ Lectures", "‹ Settings": a `control` pill, 52pt, radius 14 — the D back control on a page
/// pushed onto the library's stack.
struct BackPill: View {

    let title: String
    let action: () -> Void

    @Environment(\.murmurTheme) private var theme

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: "chevron.left")
                    .font(.system(size: 17, weight: .semibold))
                Text(title)
                    .murmurText(.button)
                    .lineLimit(1)
            }
            .foregroundStyle(theme.palette.ink)
            .padding(.leading, 16)
            .padding(.trailing, 20)
            .frame(minHeight: PastelMetrics.controlSize)
            .background(
                theme.palette.control,
                in: RoundedRectangle(cornerRadius: PastelMetrics.controlRadius, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(PressedFill())
        .accessibilityLabel("Back to \(title)")
    }
}

/// A pushed page's top: the back pill (and an optional control opposite), then the title — 38pt
/// regular for a top-level page ("Settings", "Folders"), 30pt bold for a detail page.
struct PageHeading<Trailing: View>: View {

    let back: String
    let title: String
    var isTopLevel = true
    let onBack: () -> Void
    @ViewBuilder var trailing: () -> Trailing

    @Environment(\.murmurTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                BackPill(title: back, action: onBack)
                Spacer(minLength: 8)
                trailing()
            }
            .padding(.horizontal, theme.metrics.gutter)

            Text(title)
                .murmurText(isTopLevel ? .libraryTitle : .detailTitle)
                .foregroundStyle(theme.palette.ink)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, theme.metrics.gutter + 4)
                .accessibilityAddTraits(.isHeader)
        }
        .padding(.top, 6)
    }
}

extension PageHeading where Trailing == EmptyView {
    init(back: String, title: String, isTopLevel: Bool = true, onBack: @escaping () -> Void) {
        self.init(back: back, title: title, isTopLevel: isTopLevel, onBack: onBack) { EmptyView() }
    }
}

/// A settings row: the title, a muted value, and a chevron when it opens a page. 52pt minimum.
///
/// The value and chevron use `tertiary` (`inkMuted`, #B5B5B5), which holds 6.53:1 on `raised` and
/// 5.46:1 on `control` when pressed — `quiet` (#A3A3A3) fails AA on `control` (4.44:1).
struct SettingsRow: View {

    let title: String
    var value: String?
    var showsChevron = true
    let action: () -> Void

    @Environment(\.murmurTheme) private var theme
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Button(action: action) {
            label
                .padding(.vertical, 14)
                .padding(.horizontal, 16)
                .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(RowPress())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(value ?? "")
        .accessibilityAddTraits(.isButton)
    }

    @ViewBuilder
    private var label: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(alignment: .center, spacing: 12))
        HStack(spacing: 12) {
            layout {
                Text(title)
                    .murmurText(.row)
                    .foregroundStyle(theme.palette.ink)
                    .fixedSize(horizontal: false, vertical: true)
                if !typeSize.isAccessibilitySize { Spacer(minLength: 8) }
                if let value {
                    Text(value)
                        .murmurText(.row)
                        .foregroundStyle(theme.palette.inkMuted)
                        .monospacedDigit()
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if showsChevron {
                Image(systemName: "chevron.right")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(theme.palette.inkMuted)
                    .accessibilityHidden(true)
            }
        }
    }
}

/// The hairline between two rows in a group, inset to the text.
struct RowDivider: View {

    @Environment(\.murmurTheme) private var theme

    var body: some View {
        Rectangle()
            .fill(theme.palette.hairline)
            .frame(height: 1)
            .padding(.leading, 16)
            .accessibilityHidden(true)
    }
}

/// A row pressed: the row lightens a step rather than fading.
struct RowPress: ButtonStyle {

    @Environment(\.murmurTheme) private var theme

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(configuration.isPressed ? theme.palette.control : Color.clear)
    }
}

// MARK: - Grouped rows

/// The label above a group: 15pt in `faint` on charcoal.
struct GroupLabel: View {

    let text: String

    @Environment(\.murmurTheme) private var theme

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .murmurText(.filterChip)
            .foregroundStyle(theme.palette.inkFaint)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, theme.metrics.gutter + 4)
            .accessibilityAddTraits(.isHeader)
    }
}

/// A group of rows on `raised`, radius 14, no border.
struct GroupSurface<Content: View>: View {

    @ViewBuilder let content: () -> Content

    @Environment(\.murmurTheme) private var theme

    var body: some View {
        VStack(spacing: 0) {
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: PastelMetrics.controlRadius, style: .continuous)
                .fill(theme.palette.groundRaised)
        )
        // So a pressed row's wash keeps the group's corners.
        .clipShape(RoundedRectangle(cornerRadius: PastelMetrics.controlRadius, style: .continuous))
        .padding(.horizontal, theme.metrics.gutter)
    }
}

/// The sentence under a group. 13 / 18 in `quiet` (≥ 6.08:1 on charcoal).
struct GroupFootnote: View {

    let text: String

    @Environment(\.murmurTheme) private var theme

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .murmurText(.footnote)
            .foregroundStyle(theme.palette.inkQuiet)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, theme.metrics.gutter + 4)
    }
}

// MARK: - Tint swatches

/// A folder colour, as a rounded square.
///
/// Selected draws an ink check on the pastel and a white ring outside a 3pt charcoal gap — the D
/// selection ring. Automatic (a derived colour the user did not pick) is drawn with a dashed ink
/// border so it does not read as a choice.
struct TintSwatch: View {

    let tint: FolderTint
    let isSelected: Bool
    var isAutomatic: Bool = false
    var size: CGFloat?

    @Environment(\.murmurTheme) private var theme

    var body: some View {
        let palette = theme.palette
        let side = size ?? theme.metrics.swatch
        let radius = side * 0.26
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)

        shape
            .fill(palette.fill(for: tint))
            .frame(width: side, height: side)
            .overlay {
                if isAutomatic {
                    shape.inset(by: 3).strokeBorder(
                        palette.inkOnCard.opacity(0.6),
                        style: StrokeStyle(lineWidth: 1.5, dash: [4, 3])
                    )
                }
            }
            .overlay {
                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.system(size: side * 0.36, weight: .bold))
                        .foregroundStyle(palette.ink(on: tint))
                }
            }
            .overlay {
                if isSelected {
                    SelectionRing(cornerRadius: radius)
                }
            }
            .accessibilityHidden(true)
    }
}

/// "Pick a colour for me", previewing what the derivation would give.
struct AutomaticSwatch: View {

    let preview: FolderTint?
    let isSelected: Bool
    var size: CGFloat?

    @Environment(\.murmurTheme) private var theme

    var body: some View {
        let palette = theme.palette
        let side = size ?? theme.metrics.swatch

        if let preview {
            TintSwatch(tint: preview, isSelected: isSelected, isAutomatic: true, size: side)
        } else {
            let radius = side * 0.26
            let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
            shape
                .fill(palette.control)
                .frame(width: side, height: side)
                .overlay {
                    Image(systemName: "wand.and.stars")
                        .font(.system(size: side * 0.42, weight: .medium))
                        .foregroundStyle(palette.ink)
                }
                .overlay {
                    if isSelected { SelectionRing(cornerRadius: radius) }
                }
                .accessibilityHidden(true)
        }
    }
}

/// The D selection ring: a 2pt white ring outside a 3pt gap in the ground colour.
struct SelectionRing: View {

    let cornerRadius: CGFloat

    @Environment(\.murmurTheme) private var theme

    var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius + 3, style: .continuous)
            .inset(by: -3)
            .strokeBorder(theme.palette.ground, lineWidth: 3)
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius + 5, style: .continuous)
                    .inset(by: -5)
                    .strokeBorder(theme.palette.ink, lineWidth: 2)
            }
            .allowsHitTesting(false)
    }
}

// MARK: - Buttons

/// The primary action: full width, 56pt, white with an ink label, radius 14.
struct WideAccentButton: View {

    let title: String
    let systemImage: String
    var isDisabled: Bool = false
    let action: () -> Void

    @Environment(\.murmurTheme) private var theme
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        let disabled = isDisabled || !isEnabled
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: systemImage)
                    .font(.system(size: 16, weight: .semibold))
                Text(title)
                    .murmurText(.button)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            // Disabled is a `control` button with a `tertiary` label (5.46:1) rather than a faded
            // white one: still readable, plainly not the thing to press yet.
            .foregroundStyle(disabled ? theme.palette.inkMuted : theme.palette.onAccent)
            .frame(maxWidth: .infinity)
            .frame(minHeight: PastelMetrics.primaryButtonHeight)
            .background(
                RoundedRectangle(cornerRadius: PastelMetrics.controlRadius, style: .continuous)
                    .fill(disabled ? theme.palette.control : theme.palette.accent)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(PressedFill(dims: !disabled))
        .disabled(isDisabled)
    }
}

/// A destructive action that is not the primary one ("Forget this device").
///
/// D has no destructive hue — red means recording and nothing else — so this is the secondary
/// button: `control` with a white label and its glyph. What it does is said in its words, and the
/// confirmation it opens is a system dialog, which draws its own destructive red.
struct OutlinedDestructiveButton: View {

    let title: String
    let systemImage: String
    let action: () -> Void

    @Environment(\.murmurTheme) private var theme

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: systemImage)
                    .font(.system(size: 16, weight: .semibold))
                Text(title)
                    .murmurText(.button)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .foregroundStyle(theme.palette.ink)
            .frame(maxWidth: .infinity)
            .frame(minHeight: PastelMetrics.primaryButtonHeight)
            .background(
                RoundedRectangle(cornerRadius: PastelMetrics.controlRadius, style: .continuous)
                    .fill(theme.palette.control)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(PressedFill())
    }
}

/// Pressed as a step lighter (control) or a step dimmer (white), not as the default 30% fade,
/// which on a dark ground makes a button look like it is disappearing.
struct PressedFill: ButtonStyle {

    /// White buttons dim; dark ones lighten.
    var dims = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .brightness(configuration.isPressed ? (dims ? -0.12 : 0.06) : 0)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.98 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: configuration.isPressed)
    }
}
