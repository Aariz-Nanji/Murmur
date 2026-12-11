import SwiftUI
import MurmurKit

// The D · Pastel Cards components (DESIGN.md › Components), drawn only from `\.murmurTheme` and
// `PastelTokens`. Every state is a fill, a dashed outline or a rim, with words; nothing here adds
// a hue, and the red appears only in the recording pieces.

// MARK: - Stage bars

/// Four 18 × 4 pips: Saved → Transcribed → Uploaded → Notes. Never a percentage.
///
/// Done is the full pastel, current is the pastel half into charcoal, pending is `#4A4A4A`, and a
/// failed stage is pending with a 1pt pastel border. Hidden from VoiceOver on its own; the row
/// that carries the words reads the whole strip as one sentence.
struct StageBars: View {

    let strip: StageStrip
    let tint: FolderTint

    @Environment(\.murmurTheme) private var theme

    var body: some View {
        HStack(spacing: 4) {
            ForEach(Array(strip.stages.enumerated()), id: \.offset) { _, stage in
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(fill(for: stage))
                    .overlay {
                        if stage == .failed {
                            RoundedRectangle(cornerRadius: 2, style: .continuous)
                                .strokeBorder(theme.palette.fill(for: tint), lineWidth: 1)
                        }
                    }
                    .frame(width: PastelMetrics.stagePip.width, height: PastelMetrics.stagePip.height)
            }
        }
        .accessibilityHidden(true)
    }

    private func fill(for stage: StageProgress) -> Color {
        switch stage {
        case .done: return theme.palette.fill(for: tint)
        case .current: return theme.palette.stageCurrent(for: tint)
        case .pending, .failed: return theme.palette.stagePending
        }
    }
}

/// The bars and the step's words beside them, in the pastel, 15pt medium.
struct StageStripRow: View {

    let strip: StageStrip
    let tint: FolderTint

    @Environment(\.murmurTheme) private var theme

    var body: some View {
        // Bars beside the words while they fit; above them once Dynamic Type makes the words wrap.
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 10) {
                StageBars(strip: strip, tint: tint)
                words.lineLimit(1)
            }
            VStack(alignment: .leading, spacing: 8) {
                StageBars(strip: strip, tint: tint)
                words
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(strip.accessibilityLabel)
    }

    private var words: some View {
        Text(strip.words)
            .murmurText(.statusLine)
            .foregroundStyle(theme.palette.fill(for: tint))
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// The detail screen's version: four 72pt rounded squares with the stage named in each.
///
/// Done is a filled pastel with an ink check; current is a dashed pastel outline with three dots;
/// failed is charcoal with a pastel rim and a dark "!" chip; pending is `control`.
struct StageSquares: View {

    let strip: StageStrip
    let tint: FolderTint

    @Environment(\.murmurTheme) private var theme

    var body: some View {
        HStack(spacing: 8) {
            ForEach(PipelineStage.allCases, id: \.rawValue) { stage in
                square(stage, strip.stages[stage.rawValue])
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(strip.accessibilityLabel)
    }

    private func square(_ stage: PipelineStage, _ progress: StageProgress) -> some View {
        let palette = theme.palette
        let shape = RoundedRectangle(cornerRadius: PastelMetrics.cardRadius, style: .continuous)
        let onPastel = progress == .done

        return VStack(alignment: .leading, spacing: 0) {
            Group {
                switch progress {
                case .done:
                    Image(systemName: "checkmark").font(.system(size: 13, weight: .bold))
                case .current:
                    Image(systemName: "ellipsis").font(.system(size: 13, weight: .bold))
                case .failed:
                    Text("!")
                        .murmurText(.stateChip)
                        .frame(width: 20, height: 20)
                        .background(palette.chipFill, in: RoundedRectangle(cornerRadius: 6))
                case .pending:
                    Color.clear.frame(width: 13, height: 13)
                }
            }
            .foregroundStyle(onPastel ? palette.inkOnCard : palette.ink)
            Spacer(minLength: 6)
            Text(stage.label)
                .murmurText(.footnote)
                .foregroundStyle(onPastel ? palette.inkOnCard : palette.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .padding(10)
        .frame(maxWidth: .infinity, minHeight: PastelMetrics.stageSquare, alignment: .leading)
        .background {
            switch progress {
            case .done: shape.fill(palette.fill(for: tint))
            case .current: shape.fill(palette.ground)
            case .failed: shape.fill(palette.ground)
            case .pending: shape.fill(palette.control)
            }
        }
        .overlay {
            switch progress {
            case .current:
                shape.strokeBorder(
                    palette.fill(for: tint),
                    style: StrokeStyle(lineWidth: PastelMetrics.outlineWidth, dash: PastelMetrics.dash)
                )
            case .failed:
                shape.strokeBorder(palette.fill(for: tint), lineWidth: PastelMetrics.rimWidth)
            default:
                EmptyView()
            }
        }
    }
}

// MARK: - Chips

/// The dark state chip on a card: `#1C1C1C`, radius 8, white 13pt semibold.
///
/// "Notes did not generate" and "Did not finish" carry the alert-circle glyph; "Transcript only"
/// and "New version failed" carry none. The words are the state; the glyph only repeats it.
struct DarkChip: View {

    let text: String
    var showsAlertGlyph = false

    @Environment(\.murmurTheme) private var theme

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            if showsAlertGlyph {
                Image(systemName: "exclamationmark.circle")
                    .font(.system(size: 13, weight: .semibold))
                    .accessibilityHidden(true)
            }
            Text(text)
                .murmurText(.stateChip)
                .fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(theme.palette.ink)
        .padding(.vertical, 6)
        .padding(.horizontal, 10)
        .background(
            theme.palette.chipFill,
            in: RoundedRectangle(cornerRadius: PastelMetrics.chipRadius, style: .continuous)
        )
    }
}

/// The recording dot. `#FF6B5E`, and only ever for "recording now".
///
/// On a pastel or on white it measures 1.14–2.79:1, so there it always carries the 1.5pt ink ring.
/// On charcoal or the dark chip (5.49:1 / 6.10:1) it needs none. A paused or interrupted recording
/// shows a hollow white ring instead — it is not recording, so it is not red.
struct RecordingDot: View {

    var onLight = false
    var isLive = true
    var size: CGFloat = PastelMetrics.recordingDot

    @Environment(\.murmurTheme) private var theme

    var body: some View {
        Group {
            if isLive {
                Circle()
                    .fill(theme.palette.recording)
                    .overlay {
                        if onLight {
                            Circle().strokeBorder(theme.palette.recordingRing, lineWidth: PastelRecording.ringWidth)
                        }
                    }
            } else {
                Circle().strokeBorder(onLight ? theme.palette.inkOnCard : theme.palette.ink, lineWidth: 1.5)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// "● Recording" in the dark chip. Replaces the desktop's white chip (ruling 7): red on white is
/// 2.79:1, red on the dark chip is 6.10:1.
struct RecordingChip: View {

    var text = "Recording"
    var isLive = true

    @Environment(\.murmurTheme) private var theme

    var body: some View {
        HStack(spacing: 8) {
            RecordingDot(isLive: isLive, size: 10)
            Text(text)
                .murmurText(.filterChipSelected)
                .foregroundStyle(theme.palette.ink)
                .lineLimit(1)
        }
        .padding(.leading, 12)
        .padding(.trailing, 14)
        .frame(minHeight: PastelMetrics.filterChipHeight)
        .background(
            theme.palette.chipFill,
            in: RoundedRectangle(cornerRadius: PastelMetrics.filterChipRadius, style: .continuous)
        )
        .accessibilityElement(children: .combine)
    }
}

/// A folder filter in the library: 36pt, radius 12, `control` with a 10pt swatch; selected is white
/// with an ink label.
struct FilterChip: View {

    let title: String
    let tint: FolderTint?
    let isSelected: Bool
    let action: () -> Void

    @Environment(\.murmurTheme) private var theme

    var body: some View {
        let palette = theme.palette

        Button(action: action) {
            HStack(spacing: 8) {
                if let tint {
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(palette.fill(for: tint))
                        .frame(width: PastelMetrics.swatch, height: PastelMetrics.swatch)
                }
                Text(title)
                    .murmurText(isSelected ? .filterChipSelected : .filterChip)
                    .lineLimit(1)
            }
            .foregroundStyle(isSelected ? palette.onAccent : palette.ink)
            .padding(.leading, tint == nil ? 16 : 12)
            .padding(.trailing, tint == nil ? 16 : 14)
            .frame(minWidth: 44, minHeight: PastelMetrics.filterChipHeight)
            .background(
                isSelected ? palette.accent : palette.control,
                in: RoundedRectangle(cornerRadius: PastelMetrics.filterChipRadius, style: .continuous)
            )
            // 36pt drawn, 44pt to the finger.
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressedFill(dims: isSelected))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}

/// A mark during a recording: a pastel tag with a bookmark glyph and tabular time.
struct MarkTag: View {

    let time: String
    var word: String?
    let tint: FolderTint

    @Environment(\.murmurTheme) private var theme

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "bookmark.fill")
                .font(.system(size: 12, weight: .semibold))
                .accessibilityHidden(true)
            Text(word.map { "\(time) · \($0)" } ?? time)
                .murmurText(.markTag)
                .lineLimit(1)
        }
        .foregroundStyle(theme.palette.inkOnCard)
        .padding(.horizontal, 14)
        .frame(minHeight: PastelMetrics.filterChipHeight)
        .background(
            theme.palette.fill(for: tint),
            in: RoundedRectangle(cornerRadius: PastelMetrics.smallButtonRadius, style: .continuous)
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Mark at \(time)\(word.map { ", \($0)" } ?? "")")
    }
}

// MARK: - Controls

/// The D rounded-square control: 52 × 52, `control`, radius 14, white glyph.
///
/// A modifier on a label rather than a button type, so a `Menu` and a `Button` can both wear it.
struct PastelControlLabel: ViewModifier {

    var isEnabled = true

    @Environment(\.murmurTheme) private var theme

    func body(content: Content) -> some View {
        content
            .font(.system(size: 20, weight: .medium))
            .foregroundStyle(isEnabled ? theme.palette.ink : theme.palette.inkMuted)
            .frame(width: PastelMetrics.controlSize, height: PastelMetrics.controlSize)
            .background(
                theme.palette.control,
                in: RoundedRectangle(cornerRadius: PastelMetrics.controlRadius, style: .continuous)
            )
            .contentShape(RoundedRectangle(cornerRadius: PastelMetrics.controlRadius, style: .continuous))
    }
}

extension View {
    /// Draw this label as a D rounded-square control.
    func pastelControl(isEnabled: Bool = true) -> some View {
        modifier(PastelControlLabel(isEnabled: isEnabled))
    }
}

/// A round-cornered icon button: Search, Settings, Pause, Stop, back.
struct RoundIconControl: View {

    let systemImage: String
    let accessibilityLabel: String
    var isEnabled = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage).pastelControl(isEnabled: isEnabled)
        }
        .buttonStyle(PressedFill())
        .disabled(!isEnabled)
        .accessibilityLabel(accessibilityLabel)
    }
}

/// The Record pill: `#161616`, 60pt, microphone and "Record", the FAB shadow.
struct RecordFAB: View {

    var title = "Record"
    let accessibilityLabel: String
    var isDisabled = false
    let action: () -> Void

    @Environment(\.murmurTheme) private var theme

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: "mic")
                    .font(.system(size: 20, weight: .semibold))
                Text(title)
                    .murmurText(.fabLabel)
                    .lineLimit(1)
            }
            .foregroundStyle(isDisabled ? theme.palette.inkMuted : theme.palette.ink)
            .padding(.leading, 20)
            .padding(.trailing, 24)
            .frame(minHeight: PastelMetrics.fabHeight)
            .background(isDisabled ? theme.palette.control : theme.palette.fab, in: Capsule())
            .overlay(Capsule().strokeBorder(theme.palette.ink.opacity(0.06), lineWidth: 1))
            .shadow(color: theme.palette.shadow, radius: 12, x: 0, y: 8)
            .contentShape(Capsule())
        }
        .buttonStyle(PressedFill())
        .disabled(isDisabled)
        .accessibilityLabel(accessibilityLabel)
    }
}

/// A primary (white) or secondary (`control`) button at the small size used inside cards and
/// banners: radius 10.
struct PastelButton: View {

    enum Kind { case primary, secondary }

    let title: String
    var systemImage: String?
    var kind: Kind = .primary
    var fullWidth = false
    let action: () -> Void

    @Environment(\.murmurTheme) private var theme
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        let palette = theme.palette
        let foreground = isEnabled
            ? (kind == .primary ? palette.onAccent : palette.ink)
            : palette.inkMuted
        let background = isEnabled
            ? (kind == .primary ? palette.accent : palette.control)
            : palette.control

        Button(action: action) {
            HStack(spacing: 8) {
                if let systemImage {
                    Image(systemName: systemImage).font(.system(size: 15, weight: .semibold))
                }
                Text(title)
                    .murmurText(.button)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(foreground)
            .padding(.horizontal, 16)
            .padding(.vertical, 11)
            .frame(maxWidth: fullWidth ? .infinity : nil, minHeight: 44)
            .background(
                background,
                in: RoundedRectangle(cornerRadius: PastelMetrics.smallButtonRadius, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(PressedFill(dims: isEnabled && kind == .primary))
    }
}

// MARK: - Bars and banners

/// The single-line `control` bar under the title row: "You're offline. …"
struct OfflineBar: View {

    let message: String
    var systemImage = "wifi.slash"

    @Environment(\.murmurTheme) private var theme

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: systemImage)
                .font(.system(size: 16, weight: .medium))
                .accessibilityHidden(true)
            Text(message)
                .murmurText(.captionMuted)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .foregroundStyle(theme.palette.ink)
        .padding(.vertical, 12)
        .padding(.horizontal, 16)
        .background(
            theme.palette.control,
            in: RoundedRectangle(cornerRadius: PastelMetrics.cardRadius, style: .continuous)
        )
        .accessibilityElement(children: .combine)
    }
}

// MARK: - The lecture card

/// A lecture, as a card in its folder's pastel (DESIGN.md › Lecture card).
///
/// - **Filled** (notes ready): pastel fill, ink title, date-ink meta. A dark chip only when a new
///   version failed and the old notes stand.
/// - **Outline** (on its way): charcoal with a 2pt dashed pastel outline, white title, the stage
///   bars and the step's words in the pastel.
/// - **Rimmed** (failed, transcript only): `raised` with a 2pt solid pastel rim and a dark chip.
///
/// One VoiceOver element: "title, meta, state words".
struct LectureCard: View {

    enum Size { case grid, wide }

    let title: String
    let meta: [String]
    var summary: String?
    let tint: FolderTint
    let treatment: CardTreatment
    var size: Size = .grid
    /// Notes arrived or failed since this lecture was last opened.
    var isChanged = false
    /// When set, each meta line is held to this many lines and truncates rather than wraps. The
    /// Library sets 1 so a half-width card's date and folder stay one line each.
    var metaLineLimit: Int? = nil

    @Environment(\.murmurTheme) private var theme

    var body: some View {
        let palette = theme.palette
        let shape = RoundedRectangle(cornerRadius: PastelMetrics.cardRadius, style: .continuous)

        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .murmurText(size == .wide ? .cardTitleWide : .cardTitleGrid)
                    .foregroundStyle(titleColor)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.trailing, isChanged ? 14 : 0)

                if isOutline { metaBlock }
            }

            if let summary, !summary.isEmpty, size == .wide, case .filled = treatment {
                Text(summary)
                    .murmurText(.captionMuted)
                    .foregroundStyle(palette.inkOnCardSecondary)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !isOutline { metaBlock }

            switch treatment {
            case .filled(let chip):
                if let chip { DarkChip(text: chip) }
            case .outline(let strip):
                StageStripRow(strip: strip, tint: tint)
            case .rimmed(let chip, let glyph):
                DarkChip(text: chip, showsAlertGlyph: glyph)
            }
        }
        .padding(PastelMetrics.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            switch treatment {
            case .filled: shape.fill(palette.fill(for: tint))
            case .outline: shape.fill(palette.ground)
            case .rimmed: shape.fill(palette.groundRaised)
            }
        }
        .overlay {
            switch treatment {
            case .filled:
                EmptyView()
            case .outline:
                shape.strokeBorder(
                    palette.fill(for: tint),
                    style: StrokeStyle(lineWidth: PastelMetrics.outlineWidth, dash: PastelMetrics.dash)
                )
            case .rimmed:
                shape.strokeBorder(palette.fill(for: tint), lineWidth: PastelMetrics.rimWidth)
            }
        }
        .overlay(alignment: .topTrailing) {
            if isChanged {
                Circle()
                    .fill(isFilled ? palette.inkOnCard : palette.ink)
                    .frame(width: PastelMetrics.changedDot, height: PastelMetrics.changedDot)
                    .padding(12)
                    .accessibilityHidden(true)
            }
        }
        .contentShape(shape)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
    }

    private var isOutline: Bool { treatment.isInProgress }

    private var isFilled: Bool {
        if case .filled = treatment { return true }
        return false
    }

    private var titleColor: Color { isFilled ? theme.palette.inkOnCard : theme.palette.ink }

    @ViewBuilder
    private var metaBlock: some View {
        if !meta.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(Array(meta.enumerated()), id: \.offset) { _, line in
                    Text(line)
                        .murmurText(.cardMeta)
                        .foregroundStyle(metaColor)
                        .lineLimit(metaLineLimit)
                        .truncationMode(.tail)
                        .fixedSize(horizontal: false, vertical: metaLineLimit == nil)
                }
            }
        }
    }

    /// Date ink on a pastel; `faint` on charcoal (4.93:1); `quiet` on raised, because `faint`
    /// measures 4.30:1 there and fails.
    private var metaColor: Color {
        switch treatment {
        case .filled: return theme.palette.mutedInk(on: tint)
        case .outline: return theme.palette.inkFaint
        case .rimmed: return theme.palette.inkQuiet
        }
    }

    private var accessibilityText: String {
        var parts = [title] + meta
        if isChanged { parts.append("New") }
        switch treatment {
        case .filled(let chip):
            parts.append(chip ?? "notes ready")
        case .outline(let strip):
            parts.append(strip.accessibilityLabel)
        case .rimmed(let chip, _):
            parts.append(chip)
        }
        return parts.joined(separator: ", ")
    }
}

/// A dashed `#4A4A4A` slot: where a card will be, when there is none yet.
struct EmptyCardSlot<Content: View>: View {

    @ViewBuilder let content: () -> Content

    @Environment(\.murmurTheme) private var theme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: PastelMetrics.cardRadius, style: .continuous)
        VStack(alignment: .leading, spacing: 12) {
            content()
        }
        .padding(22)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(
            shape.strokeBorder(
                theme.palette.stagePending,
                style: StrokeStyle(lineWidth: PastelMetrics.outlineWidth, dash: PastelMetrics.dash)
            )
        )
    }
}
