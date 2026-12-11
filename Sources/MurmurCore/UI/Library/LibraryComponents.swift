import MurmurKit
import SwiftUI

// The small D pieces the Library is assembled from. Buttons are onboarding's `PastelButton`; the
// stage strip and the 40pt rounded control are `StageStripView` and `RoundedControl` in
// `PastelChrome.swift`, shared with the menu-bar popover.

// MARK: - State chip

/// A dark chip that names a state in words: "New version failed", "Transcript only".
struct LectureStateChip: View {
    let chip: LectureCardContent.Chip
    /// The card column's size: 12/16 with 8 of side padding.
    var compact = false

    /// 12/16 medium: the chip on a narrow card. The tokens name only the 13/17 chip.
    private static let compactStyle = PastelTextStyle(12, 16, weight: 500)

    var body: some View {
        HStack(spacing: 6) {
            switch chip.glyph {
            case .none:
                EmptyView()
            case .alert:
                Image(systemName: "exclamationmark.circle")
                    .font(.system(size: compact ? 12 : 13, weight: .medium))
                    .accessibilityHidden(true)
            case .working:
                Image(systemName: "ellipsis")
                    .font(.system(size: compact ? 11 : 12, weight: .bold))
                    .accessibilityHidden(true)
            }
            Text(verbatim: chip.text).pastelText(compact ? Self.compactStyle : PastelType.chip)
        }
        .foregroundStyle(LibraryPalette.textPrimary)
        .padding(.horizontal, compact ? 8 : 9)
        .padding(.vertical, 3)
        .background(
            RoundedRectangle(cornerRadius: LibraryMetrics.radiusChip, style: .continuous)
                .fill(LibraryPalette.sidebar)
        )
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Selection ring

/// The D selection ring: 2pt white outside a 3pt charcoal gap. Drawn outside the bounds of
/// whatever it overlays, and never hit-tested.
struct SelectionRing: View {
    let radius: CGFloat

    var body: some View {
        let outset = LibraryMetrics.selectionGap + LibraryMetrics.selectionRing
        RoundedRectangle(cornerRadius: radius + outset, style: .continuous)
            .strokeBorder(LibraryPalette.textPrimary, lineWidth: LibraryMetrics.selectionRing)
            .padding(-outset)
            .allowsHitTesting(false)
    }
}

// MARK: - Segmented control

/// Note | Transcript. A `#3B3B3B` trough with a white thumb under the chosen side.
///
/// Each side is a button, so both are reachable by Tab and read by VoiceOver with their selected
/// state. A side that cannot be chosen is disabled and says why in its help.
struct LibrarySegmentedControl: View {
    struct Segment: Identifiable {
        let id: Int
        let title: String
        var isEnabled = true
        var help: String?
    }

    /// 34pt segment inside 3pt trough padding = 40pt outer height, matching the toolbar buttons.
    static let segmentHeight: CGFloat = 34
    static let troughPadding: CGFloat = 3
    static var outerHeight: CGFloat { segmentHeight + troughPadding * 2 }

    let segments: [Segment]
    let selection: Int
    let onSelect: (Int) -> Void

    @FocusState private var focusedSegment: Int?

    var body: some View {
        HStack(spacing: 2) {
            ForEach(segments) { segment in
                let isSelected = segment.id == selection
                Button { onSelect(segment.id) } label: {
                    Text(verbatim: segment.title)
                        .pastelText(PastelType.buttonSmall)
                }
                .buttonStyle(LibrarySegmentButtonStyle(
                    isSelected: isSelected,
                    isSegmentEnabled: segment.isEnabled,
                    isFocused: focusedSegment == segment.id
                ))
                .disabled(!segment.isEnabled)
                .focusable(segment.isEnabled)
                .focused($focusedSegment, equals: segment.id)
                .focusEffectDisabled()
                .onKeyPress(.space) {
                    guard segment.isEnabled else { return .ignored }
                    onSelect(segment.id)
                    return .handled
                }
                .onKeyPress(.return) {
                    guard segment.isEnabled else { return .ignored }
                    onSelect(segment.id)
                    return .handled
                }
                .help(segment.help ?? segment.title)
                .accessibilityLabel(segment.title)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(Self.troughPadding)
        .background(
            RoundedRectangle(cornerRadius: LibraryMetrics.radiusControl, style: .continuous)
                .fill(LibraryPalette.control)
        )
    }
}

/// Custom non-dimming style for `LibrarySegmentedControl` segments so disabled labels keep their
/// exact AA contrast (`#B5B5B5` on `#3B3B3B`) and focus rings stay inset inside each segment.
private struct LibrarySegmentButtonStyle: ButtonStyle {
    let isSelected: Bool
    let isSegmentEnabled: Bool
    let isFocused: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(foreground)
            .padding(.horizontal, 14)
            .frame(height: LibrarySegmentedControl.segmentHeight)
            .background(
                RoundedRectangle(cornerRadius: LibraryMetrics.radiusSegmentInner, style: .continuous)
                    .fill(fill)
            )
            .overlay {
                if isFocused {
                    // Inset inside the segment so the ring never crosses the 2pt gap onto the
                    // neighbouring thumb. Dark ink on the white thumb, white on `#3B3B3B`.
                    RoundedRectangle(
                        cornerRadius: isSelected
                            ? max(0, LibraryMetrics.radiusSegmentInner - 2)
                            : LibraryMetrics.radiusSegmentInner,
                        style: .continuous
                    )
                    .strokeBorder(
                        isSelected ? LibraryPalette.inkOnCard : LibraryPalette.textPrimary,
                        lineWidth: 2
                    )
                    .padding(isSelected ? 2 : 0)
                    .allowsHitTesting(false)
                }
            }
            .contentShape(Rectangle())
    }

    private var fill: Color {
        guard isSelected else { return .clear }
        return isSegmentEnabled ? LibraryPalette.textPrimary : LibraryPalette.textQuiet
    }

    private var foreground: Color {
        if isSelected { return LibraryPalette.inkOnCard }
        return isSegmentEnabled ? LibraryPalette.textPrimary : LibraryPalette.textTertiary
    }
}

// MARK: - Toolbar button

/// A reading-pane toolbar button: 40pt tall at radius 12 on `#3B3B3B`, 14/18 medium, with an
/// optional line glyph. Uses a custom non-dimming `ButtonStyle` with solid AA disabled colours
/// (`PastelButtonFace.secondary`) rather than letting macOS fade `.plain` buttons.
///
/// The Library's own, so the onboarding `PastelButton` (32pt, radius 10) is left as it is.
struct LibraryToolbarButton: View {
    let title: String
    var systemImage: String?
    let action: () -> Void

    @Environment(\.isEnabled) private var isEnabled
    @FocusState private var isFocused: Bool

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: 13, weight: .semibold))
                        .accessibilityHidden(true)
                }
                Text(verbatim: title).pastelText(PastelType.button).lineLimit(1)
            }
        }
        .buttonStyle(LibraryToolbarButtonStyle(hasIcon: systemImage != nil))
        .focusable(isEnabled)
        .focused($isFocused)
        .focusEffectDisabled()
        .onKeyPress(.space) {
            guard isEnabled else { return .ignored }
            action()
            return .handled
        }
        .overlay { SelectionRing(radius: LibraryMetrics.radiusControl).opacity(isFocused ? 1 : 0) }
        .accessibilityLabel(title)
    }
}

private struct LibraryToolbarButtonStyle: ButtonStyle {
    let hasIcon: Bool

    func makeBody(configuration: Configuration) -> some View {
        LibraryToolbarButtonBody(configuration: configuration, hasIcon: hasIcon)
    }
}

private struct LibraryToolbarButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let hasIcon: Bool
    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovering = false

    var body: some View {
        configuration.label
            .foregroundStyle(isEnabled ? LibraryPalette.textPrimary : LibraryPalette.textTertiary)
            .padding(.horizontal, hasIcon ? 14 : 16)
            .frame(height: 40)
            .background(
                RoundedRectangle(cornerRadius: LibraryMetrics.radiusControl, style: .continuous)
                    .fill(
                        isEnabled && (configuration.isPressed || isHovering)
                            ? LibraryPalette.controlHover : LibraryPalette.control
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: LibraryMetrics.radiusControl))
            .onHover { isHovering = $0 }
    }
}

// MARK: - Banner

/// A `#3B3B3B` banner: a line glyph, a bold title, a body, then up to two buttons. The words say
/// what happened; nothing about it is a colour.
struct LibraryBanner: View {
    struct Action {
        let title: String
        let perform: () -> Void
    }

    var systemImage = "exclamationmark.triangle"
    let title: String
    let message: String
    var primary: Action?
    var secondary: Action?
    /// The Home banner puts its one button at the trailing end instead of under the words.
    var actionsTrailing = false

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: systemImage)
                .font(.system(size: 18, weight: .regular))
                .foregroundStyle(LibraryPalette.textPrimary)
                .frame(width: 20, height: 20)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: title)
                    .pastelText(PastelType.bannerTitle)
                    .foregroundStyle(LibraryPalette.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                if !message.isEmpty {
                    Text(verbatim: message)
                        .pastelText(PastelType.bannerBody)
                        .foregroundStyle(LibraryPalette.textSecondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !actionsTrailing, primary != nil || secondary != nil {
                    HStack(spacing: 8) {
                        if let primary {
                            PastelButton(primary.title, action: primary.perform).pastelButton(.primary)
                        }
                        if let secondary {
                            Button(secondary.title, action: secondary.perform)
                                .buttonStyle(BannerSecondaryButtonStyle())
                        }
                    }
                    .padding(.top, 8)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if actionsTrailing, let primary {
                PastelButton(primary.title, action: primary.perform).pastelButton(.primary).fixedSize()
            }
        }
        .padding(.vertical, 18)
        .padding(.horizontal, 20)
        .background(
            RoundedRectangle(cornerRadius: LibraryMetrics.radiusCard, style: .continuous)
                .fill(LibraryPalette.control)
        )
        .accessibilityElement(children: .contain)
    }
}

/// The secondary button inside a banner: charcoal, because the usual `#3B3B3B` secondary would
/// vanish into the banner's own fill.
private struct BannerSecondaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        BannerSecondaryButtonBody(configuration: configuration)
    }
}

private struct BannerSecondaryButtonBody: View {
    let configuration: ButtonStyleConfiguration
    @Environment(\.isEnabled) private var isEnabled
    @FocusState private var isFocused: Bool

    var body: some View {
        configuration.label
            .font(PastelCards.button)
            .foregroundStyle(isEnabled ? LibraryPalette.textPrimary : LibraryPalette.textTertiary)
            .padding(.horizontal, 14)
            .frame(minHeight: PastelCards.controlHeight)
            .background(
                RoundedRectangle(cornerRadius: LibraryMetrics.radiusSmallButton, style: .continuous)
                    .fill(isEnabled && configuration.isPressed ? LibraryPalette.sidebar : LibraryPalette.charcoal)
            )
            .contentShape(RoundedRectangle(cornerRadius: LibraryMetrics.radiusSmallButton))
            .focusable(isEnabled)
            .focused($isFocused)
            .focusEffectDisabled()
            .overlay {
                SelectionRing(radius: LibraryMetrics.radiusSmallButton).opacity(isFocused ? 1 : 0)
            }
    }
}

// MARK: - Loading and empty

/// A card-shaped `#2F2F2F` block standing in for a card that is loading. No shimmer: D has no
/// looping motion.
struct SkeletonCard: View {
    let height: CGFloat
    /// Widths, as fractions of the card, of the `#3B3B3B` bars standing in for a title.
    var bars: [CGFloat] = []

    var body: some View {
        RoundedRectangle(cornerRadius: LibraryMetrics.radiusCard, style: .continuous)
            .fill(LibraryPalette.raised)
            .frame(height: height)
            .overlay(alignment: .topLeading) {
                GeometryReader { proxy in
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(Array(bars.enumerated()), id: \.offset) { _, fraction in
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .fill(LibraryPalette.control)
                                .frame(width: max(0, (proxy.size.width - 40) * fraction), height: 16)
                        }
                    }
                    .padding(20)
                }
            }
            .accessibilityHidden(true)
    }
}

/// The dashed grey slot where the first card will go, with the words for an empty library or
/// folder.
struct EmptyCardSlot: View {
    let title: String
    let message: String
    var compact = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: title)
                .pastelText(compact ? PastelType.cardTitleNarrow : PastelType.cardTitle)
                .foregroundStyle(LibraryPalette.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            Text(verbatim: message)
                .pastelText(PastelType.statusLine)
                .foregroundStyle(LibraryPalette.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.top, compact ? 16 : 20)
        .padding(.bottom, compact ? 14 : 18)
        .padding(.horizontal, compact ? 16 : 20)
        .frame(maxWidth: .infinity, minHeight: compact ? 120 : 150, alignment: .topLeading)
        .overlay(
            RoundedRectangle(cornerRadius: LibraryMetrics.radiusCard, style: .continuous)
                .strokeBorder(
                    LibraryPalette.stagePending,
                    style: StrokeStyle(lineWidth: LibraryMetrics.outlineWidth, dash: LibraryMetrics.dash)
                )
        )
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Masonry

/// Cards in columns, each under the shortest column, in the order given. The arithmetic is
/// `MasonryPacking` in MurmurKit; this measures the cards and places them.
struct MasonryLayout: Layout {
    var columns: Int
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.replacingUnspecifiedDimensions().width
        return CGSize(width: width, height: pack(subviews, width: width).height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let result = pack(subviews, width: bounds.width)
        for (subview, frame) in zip(subviews, result.frames) {
            subview.place(
                at: CGPoint(x: bounds.minX + frame.x, y: bounds.minY + frame.y),
                proposal: ProposedViewSize(width: frame.width, height: frame.height)
            )
        }
    }

    // Recomputed on every pass: a card's height changes with its state and its column's width,
    // and a stale frame is a card drawn over its neighbour.
    private func pack(_ subviews: Subviews, width: CGFloat) -> MasonryPacking.Result {
        let count = max(1, columns)
        let column = MasonryPacking.columnWidth(columns: count, width: width, spacing: spacing)
        let items = subviews.map { subview -> MasonryPacking.Item in
            let span = min(max(1, subview[MasonrySpan.self]), count)
            let itemWidth = MasonryPacking.itemWidth(span: span, columnWidth: column, spacing: spacing)
            let size = subview.sizeThatFits(ProposedViewSize(width: itemWidth, height: nil))
            return MasonryPacking.Item(height: size.height, span: span)
        }
        return MasonryPacking.place(items, columns: count, width: width, spacing: spacing)
    }
}

private struct MasonrySpan: LayoutValueKey {
    static let defaultValue = 1
}

extension View {
    /// How many masonry columns this card covers. The wide card covers two.
    func masonrySpan(_ span: Int) -> some View {
        layoutValue(key: MasonrySpan.self, value: span)
    }
}
