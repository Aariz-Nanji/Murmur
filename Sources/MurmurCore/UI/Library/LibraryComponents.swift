import MurmurKit
import SwiftUI

// The small D pieces the Library is assembled from. Buttons are onboarding's `PastelButton`;
// these are the ones onboarding had no use for.

// MARK: - Stage strip

/// Four equal segments, 5pt tall: done in the pastel, the current one in the pastel mixed into
/// charcoal, pending grey. Named stages only; no percentage exists to draw.
struct LectureStageStrip: View {
    let strip: StageStrip
    let tint: FolderTint

    var body: some View {
        HStack(spacing: LibraryMetrics.stageGap) {
            ForEach(Array(strip.stages.enumerated()), id: \.offset) { _, progress in
                RoundedRectangle(cornerRadius: LibraryMetrics.radiusStage, style: .continuous)
                    .fill(fill(for: progress))
                    .overlay {
                        // A failed stage is told apart by a rim as well as by the words.
                        if progress == .failed {
                            RoundedRectangle(cornerRadius: LibraryMetrics.radiusStage, style: .continuous)
                                .strokeBorder(LibraryPalette.fill(tint), lineWidth: 1)
                        }
                    }
                    .frame(height: LibraryMetrics.stageHeight)
            }
        }
        .accessibilityElement()
        .accessibilityLabel(strip.accessibilityLabel)
    }

    private func fill(for progress: StageProgress) -> Color {
        switch progress {
        case .done: return LibraryPalette.fill(tint)
        case .current: return LibraryPalette.stageCurrent(tint)
        case .pending, .failed: return LibraryPalette.stagePending
        }
    }
}

// MARK: - State chip

/// A dark chip that names a state in words: "New version failed", "Transcript only".
struct LectureStateChip: View {
    let text: String
    var showsAlertGlyph = false

    var body: some View {
        HStack(spacing: 6) {
            if showsAlertGlyph {
                Image(systemName: "exclamationmark.circle")
                    .font(.system(size: 13, weight: .medium))
                    .accessibilityHidden(true)
            }
            Text(verbatim: text).libraryText(LibraryType.chip)
        }
        .foregroundStyle(LibraryPalette.textPrimary)
        .padding(.horizontal, 9)
        .padding(.vertical, 3)
        .background(
            RoundedRectangle(cornerRadius: LibraryMetrics.radiusChip, style: .continuous)
                .fill(LibraryPalette.sidebar)
        )
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Rounded control

/// The 40pt rounded-square control with a white glyph. Always carries a help string, which is
/// also what VoiceOver reads.
struct LibraryIconButton: View {
    let systemImage: String
    let help: String
    let action: () -> Void

    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovering = false
    @FocusState private var isFocused: Bool

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(isEnabled ? LibraryPalette.textPrimary : LibraryPalette.textQuiet)
                .frame(width: LibraryMetrics.control, height: LibraryMetrics.control)
                .background(
                    RoundedRectangle(cornerRadius: LibraryMetrics.radiusControl, style: .continuous)
                        .fill(isHovering && isEnabled ? LibraryPalette.controlHover : LibraryPalette.control)
                )
                .contentShape(RoundedRectangle(cornerRadius: LibraryMetrics.radiusControl))
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .focusable()
        .focused($isFocused)
        .focusEffectDisabled()
        .overlay { SelectionRing(radius: LibraryMetrics.radiusControl).opacity(isFocused ? 1 : 0) }
        .help(help)
        .accessibilityLabel(help)
    }
}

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

    let segments: [Segment]
    let selection: Int
    let onSelect: (Int) -> Void

    var body: some View {
        HStack(spacing: 2) {
            ForEach(segments) { segment in
                let isSelected = segment.id == selection
                Button { onSelect(segment.id) } label: {
                    Text(verbatim: segment.title)
                        .libraryText(LibraryType.buttonSmall)
                        .foregroundStyle(foreground(isSelected: isSelected, isEnabled: segment.isEnabled))
                        .padding(.horizontal, 14)
                        .frame(height: 32)
                        .background(
                            RoundedRectangle(cornerRadius: LibraryMetrics.radiusSegmentInner, style: .continuous)
                                .fill(isSelected ? LibraryPalette.textPrimary : .clear)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!segment.isEnabled)
                .help(segment.help ?? segment.title)
                .accessibilityLabel(segment.title)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(4)
        .background(
            RoundedRectangle(cornerRadius: LibraryMetrics.radiusControl, style: .continuous)
                .fill(LibraryPalette.control)
        )
    }

    private func foreground(isSelected: Bool, isEnabled: Bool) -> Color {
        if isSelected { return LibraryPalette.inkOnCard }
        // Tertiary, not quiet: quiet measures 4.44:1 on a control.
        return isEnabled ? LibraryPalette.textPrimary : LibraryPalette.textTertiary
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

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: systemImage)
                .font(.system(size: 18, weight: .regular))
                .foregroundStyle(LibraryPalette.textPrimary)
                .frame(width: 20, height: 20)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: title)
                    .libraryText(LibraryType.bannerTitle)
                    .foregroundStyle(LibraryPalette.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                if !message.isEmpty {
                    Text(verbatim: message)
                        .libraryText(LibraryType.bannerBody)
                        .foregroundStyle(LibraryPalette.textSecondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if primary != nil || secondary != nil {
                    HStack(spacing: 8) {
                        if let primary {
                            PastelButton(primary.title, action: primary.perform).pastelButton(.primary)
                        }
                        if let secondary {
                            Button(secondary.title, action: secondary.perform)
                                .buttonStyle(BannerSecondaryButtonStyle())
                        }
                    }
                    .padding(.top, 10)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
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
        configuration.label
            .font(PastelCards.button)
            .foregroundStyle(LibraryPalette.textPrimary)
            .padding(.horizontal, 14)
            .frame(minHeight: PastelCards.controlHeight)
            .background(
                RoundedRectangle(cornerRadius: LibraryMetrics.radiusSmallButton, style: .continuous)
                    .fill(configuration.isPressed ? LibraryPalette.sidebar : LibraryPalette.charcoal)
            )
            .contentShape(RoundedRectangle(cornerRadius: LibraryMetrics.radiusSmallButton))
    }
}

// MARK: - Loading and empty

/// A card-shaped `#2F2F2F` block standing in for a card that is loading. No shimmer: D has no
/// looping motion.
struct SkeletonCard: View {
    let height: CGFloat

    var body: some View {
        RoundedRectangle(cornerRadius: LibraryMetrics.radiusCard, style: .continuous)
            .fill(LibraryPalette.raised)
            .frame(height: height)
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
                .libraryText(compact ? LibraryType.cardTitleNarrow : LibraryType.cardTitle)
                .foregroundStyle(LibraryPalette.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            Text(verbatim: message)
                .libraryText(LibraryType.statusLine)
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
