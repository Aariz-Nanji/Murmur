import MurmurKit
import SwiftUI

/// What a lecture card shows, resolved once from a server lecture or from a recording still on
/// this Mac. The card view below only draws it.
///
/// Every string is drawn with `Text(verbatim:)`: a title is whatever the server stored (on a Mac
/// recording, derived from the app that was in front) and must not be read as markdown.
struct LectureCardContent: Identifiable, Equatable {

    struct Chip: Equatable {
        enum Glyph: Equatable { case none, alert, working }
        let text: String
        let glyph: Glyph
    }

    let id: String
    /// The server id to open, or nil for a recording that has not reached the server.
    let captureId: String?
    let title: String
    /// "Today, 09:05"
    let stamp: String
    /// "Calculus · 52 min", or just the duration for an unfiled lecture.
    let detail: String
    /// The note's opening line. Drawn on the wide card only.
    let summary: String?
    /// The folder's name alone, or nil for an unfiled lecture.
    let folder: String?
    /// "52 min"
    let duration: String
    /// The dark chip on a card that is not simply ready: "New version coming", "Transcript only".
    let chip: Chip?
    /// A status this build has no word for, shown verbatim on a neutral card rather than hidden.
    let unknownStatus: String?
    /// Still on this Mac: nothing to open, and a neutral outline rather than a folder's.
    let isLocal: Bool
    let tint: FolderTint
    let treatment: CardTreatment
    let accessibilityLabel: String

    /// A lecture the server has.
    init(
        _ capture: CaptureSummary, folderName: String?, tint: FolderTint, now: Date
    ) {
        let treatment = CardTreatment.of(capture)
        let stamp = CardMetaText.stamp(for: capture.startedAt, now: now)
        let badge = CaptureBadge.of(capture)

        id = capture.id
        captureId = capture.id
        title = capture.title
        self.stamp = stamp
        detail = Self.detail(folderName: folderName, seconds: capture.durationSeconds)
        summary = (capture.noteSummary?.isEmpty == false) ? capture.noteSummary : nil
        folder = (folderName?.isEmpty == false) ? folderName : nil
        duration = CaptureCardText.duration(seconds: capture.durationSeconds)
        isLocal = false
        switch treatment {
        case .filled(let words?):
            chip = Chip(text: words, glyph: .none)
            unknownStatus = nil
        case .filled(nil):
            // A filled card says nothing about its state unless there is something to say: a
            // new version on its way keeps the card filled, so a chip has to carry it.
            if let badge, badge.mark == .working || badge.mark == .attention {
                chip = Chip(text: badge.label, glyph: badge.mark == .working ? .working : .none)
                unknownStatus = nil
            } else {
                chip = nil
                unknownStatus = (badge == nil && !capture.hasNotes) ? capture.status : nil
            }
        case .rimmed(let words, let alert):
            chip = Chip(text: words, glyph: alert ? .alert : .none)
            unknownStatus = nil
        case .outline:
            chip = nil
            unknownStatus = nil
        }
        self.tint = tint
        self.treatment = treatment
        accessibilityLabel = CardMetaText.accessibilityLabel(
            title: capture.title, folderName: folderName, stamp: stamp,
            durationSeconds: capture.durationSeconds, state: treatment.stateWords(for: capture)
        )
    }

    /// A recording still on this Mac: saved, and waiting to be transcribed or uploaded.
    init(waiting item: QueuedCapture, now: Date) {
        let treatment = CardTreatment.of(item, on: .mac)
        let stamp = CardMetaText.stamp(for: item.payload.startedAt, now: now)
        let words: String
        if case .outline(let strip) = treatment { words = strip.accessibilityLabel } else { words = "" }

        id = "waiting-\(item.payload.clientId.uuidString)"
        captureId = nil
        title = item.payload.title
        self.stamp = stamp
        detail = "\(CaptureCardText.duration(seconds: item.payload.durationSeconds)) · On this Mac"
        summary = nil
        folder = nil
        duration = CaptureCardText.duration(seconds: item.payload.durationSeconds)
        chip = nil
        unknownStatus = nil
        isLocal = true
        // Not filed yet as far as this window knows: the unfiled pastel, per ruling 8.
        tint = .none
        self.treatment = treatment
        accessibilityLabel = CardMetaText.accessibilityLabel(
            title: item.payload.title, folderName: nil, stamp: stamp,
            durationSeconds: item.payload.durationSeconds, state: "On this Mac. \(words)"
        )
    }

    private static func detail(folderName: String?, seconds: Int) -> String {
        let duration = CaptureCardText.duration(seconds: seconds)
        guard let folderName, !folderName.isEmpty else { return duration }
        return "\(folderName) · \(duration)"
    }
}

/// One lecture as a D card: filled when its notes are ready, a dashed outline while it is being
/// written up, a rimmed charcoal card when it needs a look. The folder owns the colour.
///
/// The anatomy is the boards': "Library: home", "Library: lecture note" and "Card states".
struct LectureCardView: View {

    enum Size {
        /// A Home grid card: 21/27 title, 20 / 20 / 18 padding.
        case grid
        /// The wide Home card: 27/34 title, a summary line, 22 / 24 / 20 padding.
        case wide
        /// The card column beside a note: 17/22 title, 16 / 16 / 14 padding, one meta line.
        case narrow
    }

    let content: LectureCardContent
    let size: Size
    var isSelected = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let status = content.unknownStatus {
                unknown(status)
            } else {
                switch content.treatment {
                case .filled: filled
                case .outline(let strip): outline(strip)
                case .rimmed: rimmed
                }
            }
        }
        .padding(.top, padding.top)
        .padding(.bottom, padding.bottom)
        .padding(.horizontal, padding.x)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(background)
        .overlay { border }
        .overlay { SelectionRing(radius: LibraryMetrics.radiusCard).opacity(isSelected ? 1 : 0) }
        .contentShape(RoundedRectangle(cornerRadius: LibraryMetrics.radiusCard))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(content.accessibilityLabel)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    // MARK: - Filled: notes ready

    @ViewBuilder
    private var filled: some View {
        let ink = LibraryPalette.dateInk(content.tint)
        title(LibraryPalette.inkOnCard)

        if size == .wide, let summary = content.summary {
            Text(verbatim: summary)
                .pastelText(PastelType.cardSummary)
                .foregroundStyle(LibraryPalette.inkOnCardSecondary)
                .lineLimit(2)
                .padding(.top, 18)
        }
        if let chip = content.chip {
            LectureStateChip(chip: chip, compact: size == .narrow).padding(.top, chipGap)
            Spacer().frame(height: chipGap)
        } else {
            Spacer().frame(height: titleToMeta)
        }

        switch size {
        case .wide:
            // The wide card puts the date at the trailing end of one meta line.
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                meta(content.detail, ink)
                Spacer(minLength: 0)
                meta(content.stamp, ink)
            }
        case .grid:
            VStack(alignment: .leading, spacing: 2) {
                meta(content.stamp, ink)
                meta(content.detail, ink)
            }
        case .narrow:
            meta(narrowMeta, ink, lines: 2)
        }
    }

    // MARK: - Outline: being written up

    @ViewBuilder
    private func outline(_ strip: StageStrip) -> some View {
        title(LibraryPalette.textPrimary)

        if size == .narrow {
            // The card column says the step in one line; the segments are in the reading pane.
            Text(verbatim: content.isLocal ? LibraryStateText.localStripLine(words: strip.words) : strip.words)
                .pastelText(PastelType.cardMetaNarrow)
                .foregroundStyle(outlineInk)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 16)
        } else {
            StageStripView(strip: strip, tint: content.tint).padding(.top, 14)
            Text(verbatim: strip.words)
                .pastelText(PastelType.cardMeta)
                .foregroundStyle(outlineInk)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 14)
            meta(joined([content.stamp, content.folder]), LibraryPalette.textTertiary, lines: 2)
        }
    }

    // MARK: - Rimmed: no notes, the transcript is inside

    @ViewBuilder
    private var rimmed: some View {
        title(LibraryPalette.textPrimary)
        if let chip = content.chip {
            LectureStateChip(chip: chip, compact: size == .narrow)
                .padding(.top, size == .narrow ? 12 : titleToMeta)
        }
        // Tertiary, not faint: faint fails on the card's fill.
        meta(size == .narrow ? narrowMeta : oneLineMeta, LibraryPalette.textTertiary, lines: 2)
            .padding(.top, size == .narrow ? 12 : 8)
    }

    // MARK: - A status this build has no word for

    @ViewBuilder
    private func unknown(_ status: String) -> some View {
        title(LibraryPalette.textPrimary)
        meta(status, LibraryPalette.textSecondary).padding(.top, size == .narrow ? 12 : 14)
        meta(size == .narrow ? narrowMeta : oneLineMeta, LibraryPalette.textSecondary, lines: 2)
            .padding(.top, size == .narrow ? 12 : 14)
    }

    // MARK: - Pieces

    private func title(_ colour: Color) -> some View {
        Text(verbatim: content.title)
            .pastelText(titleStyle)
            .foregroundStyle(colour)
            .lineLimit(size == .wide ? 2 : 4)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// One line, except where a date, a folder and a duration share it: that line wraps rather
    /// than lose the duration to an ellipsis.
    private func meta(_ text: String, _ colour: Color, lines: Int = 1) -> some View {
        Text(verbatim: text)
            .pastelText(size == .narrow ? PastelType.cardMetaNarrow : PastelType.cardMeta)
            .foregroundStyle(colour)
            .lineLimit(lines)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func joined(_ parts: [String?]) -> String {
        parts.compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// "29 Oct · Calculus · 47 min": the one meta line of a rimmed card.
    private var oneLineMeta: String { joined([content.stamp, content.folder, content.duration]) }

    /// "Today, 09:05 · 52 min": the column's cards leave the folder to the colour and the heading.
    private var narrowMeta: String { joined([content.stamp, content.duration]) }

    /// A recording still on this Mac has no folder's colour to speak in.
    private var outlineInk: Color {
        content.isLocal ? LibraryPalette.textTertiary : LibraryPalette.fill(content.tint)
    }

    private var titleStyle: PastelTextStyle {
        switch size {
        case .narrow: return PastelType.cardTitleNarrow
        case .wide: return PastelType.cardTitleWide
        case .grid: return PastelType.cardTitle
        }
    }

    private var titleToMeta: CGFloat {
        switch size {
        case .grid: return 22
        case .wide: return 18
        case .narrow: return 16
        }
    }

    /// Above and below a chip on a filled card.
    private var chipGap: CGFloat { size == .narrow ? 12 : 14 }

    private var padding: (top: CGFloat, bottom: CGFloat, x: CGFloat) {
        switch size {
        case .grid: return (20, 18, 20)
        case .wide: return (22, 20, 24)
        case .narrow: return (16, 14, 16)
        }
    }

    private var isUnknown: Bool { content.unknownStatus != nil }

    @ViewBuilder
    private var background: some View {
        let shape = RoundedRectangle(cornerRadius: LibraryMetrics.radiusCard, style: .continuous)
        if isUnknown {
            shape.fill(LibraryPalette.raised)
        } else {
            switch content.treatment {
            case .filled: shape.fill(LibraryPalette.fill(content.tint))
            case .outline: shape.fill(LibraryPalette.charcoal)
            case .rimmed: shape.fill(LibraryPalette.rimmedCard)
            }
        }
    }

    @ViewBuilder
    private var border: some View {
        let shape = RoundedRectangle(cornerRadius: LibraryMetrics.radiusCard, style: .continuous)
        if isUnknown {
            shape.strokeBorder(LibraryPalette.neutralRim, lineWidth: LibraryMetrics.rimWidth)
        } else {
            switch content.treatment {
            case .filled:
                EmptyView()
            case .outline:
                // Dashed: on its way. Local unfiled recordings use lilac (DESIGN.md Ruling 8).
                shape.strokeBorder(
                    content.isLocal ? LibraryPalette.fill(.none) : LibraryPalette.fill(content.tint),
                    style: StrokeStyle(lineWidth: LibraryMetrics.outlineWidth, dash: LibraryMetrics.dash)
                )
            case .rimmed(_, let needsALook):
                // Solid: the transcript is inside. Heavier when the notes failed.
                shape.strokeBorder(
                    LibraryPalette.fill(content.tint),
                    lineWidth: needsALook ? LibraryMetrics.outlineWidth : LibraryMetrics.rimWidth
                )
            }
        }
    }
}

/// A card that opens its lecture: a button, reachable by Tab, opened by Return or Space, with the
/// D selection ring while focused or selected. A recording that has not reached the server has
/// nothing to open and is drawn without the button.
struct LectureCardButton: View {
    let content: LectureCardContent
    let size: LectureCardView.Size
    let isSelected: Bool
    var focus: FocusState<String?>.Binding
    let onOpen: (String) -> Void

    var body: some View {
        if let captureId = content.captureId {
            Button { onOpen(captureId) } label: {
                LectureCardView(
                    content: content, size: size,
                    isSelected: isSelected || focus.wrappedValue == content.id
                )
            }
            .buttonStyle(.plain)
            .focusable()
            .focused(focus, equals: content.id)
            .focusEffectDisabled()
            .onKeyPress(.space) { onOpen(captureId); return .handled }
            .onKeyPress(.return) { onOpen(captureId); return .handled }
            .accessibilityLabel(content.accessibilityLabel)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
        } else {
            LectureCardView(content: content, size: size)
                .help("Saved on this Mac. It opens here once it has been uploaded.")
        }
    }
}
