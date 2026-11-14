import SwiftUI
import MurmurKit

/// The furniture the presented screens are built from — Folders, Settings, and the folder editor.
///
/// These three are one screen repeated: a dark frosted surface, a 46pt title with a Done pill
/// opposite it, labelled groups, and rows laid out in fixed lanes. Written once here rather than
/// three times in three files, because the thing that makes them read as one app is that the
/// swatch lane is the same width and the Done pill is the same pill — and three copies of those
/// numbers drift the first time one screen is adjusted.
///
/// Every colour comes from `\.murmurTheme`. There is no colour literal in this file; see
/// `MurmurPalette`, which is the only place one may appear.

// MARK: - The surface

extension View {
    /// The frosted dark surface a presented screen sits on, with its sheet presentation settled.
    ///
    /// `FrostedBackdrop` behind and `frostedGrain()` over the top, in that order, which is the same
    /// sandwich the library uses and is what makes a sheet look like a piece of this app rather
    /// than a system card that happens to be dark. Both halves withdraw under
    /// `accessibilityReduceTransparency` — see those types — leaving a flat, opaque `ground`.
    ///
    /// `presentationBackground` is not optional decoration: a sheet is presented into its own
    /// hosting controller, and without it the system draws a light grey material *behind* this
    /// view's own background, which shows as a pale halo at the corner radius.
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
        .frostedGrain()
        .presentationBackground(theme.palette.ground)
        .presentationDetents(detents)
        // The system's indicator is drawn in a fixed system grey no theme can reach. Ours is
        // `SheetGrabHandle`, in `hairline`.
        .presentationDragIndicator(.hidden)
        .presentationCornerRadius(theme.metrics.sheetRadius)
    }
}

/// The little capsule at the top of a sheet, in a colour a theme can reach.
struct SheetGrabHandle: View {

    @Environment(\.murmurTheme) private var theme

    var body: some View {
        Capsule()
            .fill(theme.palette.hairline)
            .frame(width: 40, height: 5)
            .padding(.top, 10)
            .padding(.bottom, 18)
            // Decoration. VoiceOver reaching it would announce an unlabelled image between the
            // sheet opening and its heading.
            .accessibilityHidden(true)
    }
}

// MARK: - The heading

/// A presented screen's title, its one line of context, and the way out.
///
/// The Done pill sits beside the title rather than in a navigation bar, because these screens have
/// no navigation bar — a system bar above a 46pt title is a second, empty header. It is also the
/// only way out on a sheet for someone who cannot make the drag-to-dismiss gesture, which is why
/// it is a real 44pt target rather than a text button.
///
/// Laid out as title-and-subtitle on the left with the pill pinned top-right, and the pill is
/// `.top`-aligned deliberately: at accessibility text sizes the title wraps to two or three lines,
/// and a centred pill would drift down the screen away from the corner people reach for.
struct ScreenHeading: View {

    let title: String
    /// One line saying what this screen is holding — "4 folders · 28 recordings filed". Nil where
    /// there is nothing true to say, which is better than a line of filler.
    let subtitle: String?
    let onDone: () -> Void

    @Environment(\.murmurTheme) private var theme

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Text(title)
                    .murmurText(.screenTitle)
                    .foregroundStyle(theme.palette.ink)
                    // Wraps and then shrinks, the same pairing the library's title uses. The style
                    // caps at 72pt; `minimumScaleFactor` is what stops "Settings" at
                    // `accessibility5` pushing the first group off the bottom of the phone.
                    .lineLimit(2)
                    .minimumScaleFactor(0.55)
                    .fixedSize(horizontal: false, vertical: true)
                    // The one heading on the screen, so VoiceOver's rotor has something to land on
                    // now that there is no navigation bar title.
                    .accessibilityAddTraits(.isHeader)

                if let subtitle {
                    Text(subtitle)
                        .murmurText(.captionMuted)
                        // `inkMutedOverGlow` and not `inkMuted`, because this line lands in the
                        // brightest part of the backdrop's accent glow, where `inkMuted` measures
                        // 3.51:1 — under AA. See that token for the numbers.
                        .foregroundStyle(theme.palette.inkMutedOverGlow)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Spacer(minLength: 8)

            DonePill(action: onDone)
        }
        .padding(.horizontal, theme.metrics.gutter)
    }
}

/// The way off a presented screen.
///
/// `controlWash` rather than `groundRaised`, for the reason that token exists: a flat raised fill
/// punches a visible hole in the accent glow behind it, while a wash of ink takes the glow with it.
/// `ink` on that wash measures 10.52:1.
struct DonePill: View {

    let action: () -> Void

    @Environment(\.murmurTheme) private var theme

    var body: some View {
        Button(action: action) {
            Text("Done")
                .murmurText(.chip)
                .foregroundStyle(theme.palette.ink)
                .lineLimit(1)
                .padding(.vertical, 12)
                .padding(.horizontal, 20)
                .background {
                    Capsule().fill(theme.palette.controlWash)
                    Capsule().strokeBorder(theme.palette.hairline, lineWidth: 1)
                }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Groups

/// A group's label — "RECORDING", "ON THIS PHONE".
///
/// Set in capitals in `caption`, which is tracked *open* precisely for this: capitals at default
/// tracking read as one long word. `inkMuted` on `ground` measures 5.77:1.
struct GroupLabel: View {

    let text: String

    @Environment(\.murmurTheme) private var theme

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .murmurText(.caption)
            .foregroundStyle(theme.palette.inkMuted)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, theme.metrics.gutter)
            // A label, not a heading: VoiceOver reads it as part of the group it introduces, and
            // making three of these headers would put three stops in the rotor on a screen with
            // one real title.
            .accessibilityAddTraits(.isStaticText)
    }
}

/// The wash a group of rows sits on, so a row's edges are visible without a box around each one.
///
/// One rounded container per group rather than a hairline between rows: the rows carry their own
/// vertical rhythm, and a separator per row on a frosted surface reads as a table drawn in pencil.
struct GroupSurface<Content: View>: View {

    @ViewBuilder let content: () -> Content

    @Environment(\.murmurTheme) private var theme

    var body: some View {
        VStack(spacing: 0) {
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: theme.metrics.cardRadius, style: .continuous)
                .fill(theme.palette.controlWash)
            RoundedRectangle(cornerRadius: theme.metrics.cardRadius, style: .continuous)
                .strokeBorder(theme.palette.hairline, lineWidth: 1)
        }
        .padding(.horizontal, theme.metrics.gutter)
    }
}

/// The sentence under a group, explaining what the control above it actually does.
struct GroupFootnote: View {

    let text: String

    @Environment(\.murmurTheme) private var theme

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .murmurText(.microMuted)
            .foregroundStyle(theme.palette.inkMuted)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, theme.metrics.gutter + 4)
    }
}

// MARK: - A folder's colour, as a swatch

/// The rounded square that stands for a folder's tint.
///
/// **Never drawn for `FolderTint.none`.** That value is the unfiled neutral and measures 1.57:1
/// against the ground — correct as a card fill, invisible as a 38pt square on a dark screen. The
/// six assignable tints measure 7.28:1 (clay) through 8.56:1 (tan) there, so a swatch is not only
/// visible but clears the 3:1 a non-text element needs with room to spare. `Folder.displayTint`
/// cannot return `none`, which is what keeps this promise structural rather than a convention.
///
/// A tick, when selected, is drawn in `inkDark` *on the swatch* rather than in `accent` beside it:
/// measured at 8.57:1 (clay) through 10.09:1 (tan), against `accent`-on-`ground`'s 3.44:1. The
/// accent ring is still there — it is what the eye finds first — but it is the second signal
/// rather than the only one.
struct TintSwatch: View {

    let tint: FolderTint
    let isSelected: Bool
    /// Drawn with a dashed edge and no fill of its own conviction: this is the *derived* colour
    /// shown as a preview of what "Automatic" would give, not a colour the user picked.
    var isAutomatic: Bool = false
    var size: CGFloat?

    @Environment(\.murmurTheme) private var theme

    var body: some View {
        let palette = theme.palette
        let side = size ?? theme.metrics.swatch
        let shape = RoundedRectangle(cornerRadius: side * 0.32, style: .continuous)

        shape
            .fill(palette.fill(for: tint).opacity(isAutomatic ? 0.55 : 1))
            .frame(width: side, height: side)
            .overlay {
                if isAutomatic {
                    // Dashed, so "the app is choosing" is legible without a word — and the word is
                    // there too, on the row beside it. A dash pattern is a shape rather than a
                    // colour, which means it survives a theme and a colour-blind reader alike.
                    shape.strokeBorder(
                        palette.ink.opacity(0.55),
                        style: StrokeStyle(lineWidth: 1.5, dash: [4, 3])
                    )
                }
            }
            .overlay {
                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.system(size: side * 0.38, weight: .bold))
                        .foregroundStyle(palette.ink(on: tint))
                }
            }
            .overlay {
                if isSelected {
                    shape.inset(by: -3).strokeBorder(palette.accent, lineWidth: 2)
                }
            }
            .accessibilityHidden(true)
    }
}

/// The swatch for "let the app choose", which is a *kind* of answer rather than a seventh colour.
///
/// Drawn differently on purpose. "Automatic" sitting in a row of six coloured squares as a seventh
/// coloured square would read as a seventh colour — the same mistake the library refuses to make
/// with `folderNone`, and the same one `MoveToFolderSheet` avoids by putting "Remove from folder"
/// below a rule. So it is dashed, it is labelled in words beside it, and it lives under its own
/// rule rather than at the end of the row.
///
/// `preview` is the colour automatic would actually give — shown for a folder that already exists,
/// because the user can then see what they are choosing. It is nil when making a *new* folder, and
/// that nil is honest rather than lazy: the derivation is keyed on the folder's id, the id is
/// issued by the server on insert, and a preview drawn from the name would be a different colour
/// from the one that appears a second later.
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
            let shape = RoundedRectangle(cornerRadius: side * 0.32, style: .continuous)
            shape
                .fill(palette.controlWash)
                .frame(width: side, height: side)
                .overlay {
                    Image(systemName: "wand.and.stars")
                        .font(.system(size: side * 0.42, weight: .medium))
                        .foregroundStyle(palette.inkMuted)
                }
                .overlay {
                    shape.strokeBorder(
                        palette.ink.opacity(0.55),
                        style: StrokeStyle(lineWidth: 1.5, dash: [4, 3])
                    )
                }
                .overlay {
                    if isSelected {
                        shape.inset(by: -3).strokeBorder(palette.accent, lineWidth: 2)
                    }
                }
                .accessibilityHidden(true)
        }
    }
}

// MARK: - The two buttons these screens need

/// The full-width accent button at the foot of a screen — "New folder".
///
/// 15pt semibold, which is the weight `onAccent` requires: it measures 4.32:1 on `accent`, clear of
/// the 3:1 large text needs and a shade under the 4.5:1 body text does. The active folder chip is
/// set the same way for the same reason; see `FolderChip`.
struct WideAccentButton: View {

    let title: String
    let systemImage: String
    var isDisabled: Bool = false
    let action: () -> Void

    @Environment(\.murmurTheme) private var theme

    var body: some View {
        let palette = theme.palette

        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: systemImage)
                    .font(.system(size: 15, weight: .semibold))
                Text(title)
                    .murmurText(.chip)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .foregroundStyle(palette.onAccent)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 17)
            .background(Capsule().fill(palette.accent))
            .shadow(color: palette.shadow, radius: 14, x: 0, y: 10)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .opacity(isDisabled ? 0.5 : 1)
    }
}

/// An outlined destructive button — "Forget this device".
///
/// **Outlined rather than filled, and the fill is `groundSunken` rather than the ground.** That is
/// a contrast decision, measured rather than chosen: `attention` on `ground` is 4.21:1, which is
/// past the 3:1 a border needs and short of the 4.5:1 the words need. Pressed into `groundSunken`
/// the same red measures 4.70:1, which clears AA for body text at any size — so the label can
/// actually be red, which is what the design asks for, rather than red-bordered with grey words.
/// (`coldSlate` measures 7.87:1 for the same pair, so this is not a fix that only works for one
/// theme.)
///
/// Not filled with `attention`: a solid red bar is the loudest thing on a screen whose other
/// controls are washes, and this is a button the user should be able to find without being shouted
/// at on the way past.
struct OutlinedDestructiveButton: View {

    let title: String
    let systemImage: String
    let action: () -> Void

    @Environment(\.murmurTheme) private var theme

    var body: some View {
        let palette = theme.palette

        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: systemImage)
                    .font(.system(size: 15, weight: .semibold))
                Text(title)
                    .murmurText(.chip)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .foregroundStyle(palette.attention)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 16)
            .background {
                Capsule().fill(palette.groundSunken)
                Capsule().strokeBorder(palette.attention, lineWidth: 1.5)
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}
