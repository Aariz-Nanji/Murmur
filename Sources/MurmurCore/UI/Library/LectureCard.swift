import MurmurKit
import SwiftUI

/// What a lecture card shows, resolved once from a server lecture or from a recording still on
/// this Mac. The card view below only draws it.
///
/// Every string is drawn with `Text(verbatim:)`: a title is whatever the server stored (on a Mac
/// recording, derived from the app that was in front) and must not be read as markdown.
struct LectureCardContent: Identifiable, Equatable {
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
    /// Words for a filled card that is not simply ready: "New version coming".
    let statusNote: String?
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
        // A filled card says nothing about its state unless there is something to say: a new
        // version on its way keeps the card filled, so the words have to carry it.
        if case .filled(chip: nil) = treatment, badge?.mark == .working || badge?.mark == .attention {
            statusNote = badge?.label
        } else if case .filled(chip: nil) = treatment, badge == nil {
            // A status this build has no word for is shown verbatim rather than hidden.
            statusNote = capture.hasNotes ? nil : capture.status
        } else {
            statusNote = nil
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
        statusNote = nil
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
struct LectureCardView: View {

    enum Size {
        /// A Home grid card: 21/27 title, 20 / 20 / 18 padding.
        case grid
        /// The wide Home card: 27/34 title, a summary line, 22 / 24 / 20 padding.
        case wide
        /// The card column beside a note: 17/22 title, 16 / 16 / 14 padding.
        case narrow
    }

    let content: LectureCardContent
    let size: Size
    var isSelected = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            switch content.treatment {
            case .filled(let chip): filled(chip: chip)
            case .outline(let strip): outline(strip)
            case .rimmed(let chip, let glyph): rimmed(chip: chip, showsAlertGlyph: glyph)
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
    private func filled(chip: String?) -> some View {
        title(LibraryPalette.inkOnCard)

        if size == .wide, let summary = content.summary {
            Text(verbatim: summary)
                .libraryText(LibraryType.cardSummary)
                .foregroundStyle(LibraryPalette.inkOnCardSecondary)
                .lineLimit(2)
                .padding(.top, 8)
        }
        if let chip {
            LectureStateChip(text: chip).padding(.top, 12)
        }

        Spacer().frame(height: titleToMeta)
        if size == .wide {
            // The wide card puts the date at the trailing end of one meta line.
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                meta(content.detail, LibraryPalette.dateInk(content.tint))
                Spacer(minLength: 0)
                meta(content.stamp, LibraryPalette.dateInk(content.tint))
            }
        } else {
            meta(content.stamp, LibraryPalette.dateInk(content.tint))
            meta(content.detail, LibraryPalette.dateInk(content.tint))
        }
        if let note = content.statusNote {
            meta(note, LibraryPalette.inkOnCard).padding(.top, 2)
        }
    }

    // MARK: - Outline: being written up

    @ViewBuilder
    private func outline(_ strip: StageStrip) -> some View {
        title(LibraryPalette.textPrimary)

        // The step in words, in the folder's pastel. The segments repeat it.
        Text(verbatim: strip.words)
            .libraryText(size == .narrow ? LibraryType.cardMetaNarrow : LibraryType.statusLine)
            .foregroundStyle(LibraryPalette.fill(content.tint))
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, size == .narrow ? 6 : 8)

        LectureStageStrip(strip: strip, tint: content.tint)
            .padding(.top, size == .narrow ? 10 : 14)

        // Two lines, as on a filled card: one line truncates the folder at card width.
        meta(content.stamp, LibraryPalette.textTertiary)
            .padding(.top, size == .narrow ? 10 : 12)
        meta(content.detail, LibraryPalette.textTertiary)
    }

    // MARK: - Rimmed: no notes, the transcript is inside

    @ViewBuilder
    private func rimmed(chip: String, showsAlertGlyph: Bool) -> some View {
        title(LibraryPalette.textPrimary)
        LectureStateChip(text: chip, showsAlertGlyph: showsAlertGlyph).padding(.top, 12)
        Spacer().frame(height: titleToMeta)
        // Tertiary, not faint: faint fails on the raised fill.
        meta(content.stamp, LibraryPalette.textTertiary)
        meta(content.detail, LibraryPalette.textTertiary)
    }

    // MARK: - Pieces

    private func title(_ colour: Color) -> some View {
        Text(verbatim: content.title)
            .libraryText(titleStyle)
            .foregroundStyle(colour)
            .lineLimit(size == .wide ? 2 : 4)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func meta(_ text: String, _ colour: Color) -> some View {
        Text(verbatim: text)
            .libraryText(size == .narrow ? LibraryType.cardMetaNarrow : LibraryType.cardMeta)
            .foregroundStyle(colour)
            .lineLimit(1)
    }

    private var titleStyle: LibraryTextStyle {
        switch (size, content.treatment) {
        case (.narrow, _): return LibraryType.cardTitleNarrow
        case (_, .outline): return LibraryType.progressTitle
        case (.wide, _): return LibraryType.cardTitleWide
        case (.grid, _): return LibraryType.cardTitle
        }
    }

    private var titleToMeta: CGFloat { size == .narrow ? 14 : 22 }

    private var padding: (top: CGFloat, bottom: CGFloat, x: CGFloat) {
        switch size {
        case .grid: return (20, 18, 20)
        case .wide: return (22, 20, 24)
        case .narrow: return (16, 14, 16)
        }
    }

    @ViewBuilder
    private var background: some View {
        let shape = RoundedRectangle(cornerRadius: LibraryMetrics.radiusCard, style: .continuous)
        switch content.treatment {
        case .filled: shape.fill(LibraryPalette.fill(content.tint))
        case .outline: shape.fill(LibraryPalette.charcoal)
        case .rimmed: shape.fill(LibraryPalette.raised)
        }
    }

    @ViewBuilder
    private var border: some View {
        let shape = RoundedRectangle(cornerRadius: LibraryMetrics.radiusCard, style: .continuous)
        switch content.treatment {
        case .filled:
            EmptyView()
        case .outline:
            // Dashed: on its way.
            shape.strokeBorder(
                LibraryPalette.fill(content.tint),
                style: StrokeStyle(lineWidth: LibraryMetrics.outlineWidth, dash: LibraryMetrics.dash)
            )
        case .rimmed:
            // Solid: needs a look.
            shape.strokeBorder(LibraryPalette.fill(content.tint), lineWidth: LibraryMetrics.outlineWidth)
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
