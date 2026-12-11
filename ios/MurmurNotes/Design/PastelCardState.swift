import Foundation
import MurmurKit

// How a lecture card is drawn, decided once.
//
// **This belongs in MurmurKit** — it is the redesign plan's Phase 0 Tasks 3 and 4
// (`Sources/MurmurKit/Capture/StageStrip.swift`, `CardTreatment.swift`), shared with the Mac and
// covered by `swift test`. This pass may not change MurmurKit, so the same logic lives here, written
// to the plan's interface so that moving it is a cut-and-paste plus deleting this file. Words come
// from the vocabularies MurmurKit already speaks (`WaitingSectionText`, `CaptureBadge`), so a card
// and anything else in the app can never describe one state two ways.

/// The four named stages every lecture passes through, in order, on every surface.
enum PipelineStage: Int, CaseIterable, Sendable {
    case saved, transcribed, uploaded, notes

    var label: String {
        switch self {
        case .saved: return "Saved"
        case .transcribed: return "Transcribed"
        case .uploaded: return "Uploaded"
        case .notes: return "Notes"
        }
    }
}

enum StageProgress: Equatable, Sendable {
    case done, current, pending, failed
}

/// Where one lecture is. Named stages and words only: **no percentage**, by user decision.
struct StageStrip: Equatable, Sendable {

    /// Always four, in `PipelineStage` order.
    let stages: [StageProgress]
    let words: String
    /// True when nothing will move without a person.
    let needsAttention: Bool

    init(stages: [StageProgress], words: String, needsAttention: Bool) {
        precondition(stages.count == PipelineStage.allCases.count)
        self.stages = stages
        self.words = words
        self.needsAttention = needsAttention
    }

    /// The stage under way, or the one that failed.
    var activeStage: PipelineStage? {
        stages.firstIndex(where: { $0 == .current || $0 == .failed })
            .flatMap(PipelineStage.init(rawValue:))
    }

    /// "Step 4 of 4, Notes. Making notes…"
    var accessibilityLabel: String {
        guard let stage = activeStage else { return words }
        return "Step \(stage.rawValue + 1) of \(PipelineStage.allCases.count), \(stage.label). \(words)"
    }

    /// A recording still in this phone's outbox.
    ///
    /// `transcribingNow` is the one fact the outbox does not hold: that this phone is turning the
    /// recording into text at this moment. The library knows it; the queue does not.
    static func of(_ item: QueuedCapture, transcribingNow: Bool = false) -> StageStrip {
        let status = WaitingSectionText.status(for: item, on: .phone)
        if item.needsTranscription {
            return StageStrip(
                stages: [.done, .current, .pending, .pending],
                words: transcribingNow ? "Transcribing on this phone…" : status.label,
                needsAttention: transcribingNow ? false : status.needsAttention
            )
        }
        return StageStrip(
            stages: [.done, .done, .current, .pending],
            words: status.label,
            needsAttention: status.needsAttention
        )
    }

    /// A lecture the server has. Nil when the card should be filled: notes ready, or a new
    /// version on its way with the old notes still readable.
    static func of(
        _ capture: CaptureSummary,
        queueNote: String? = nil,
        subject: FolderSubject? = nil
    ) -> StageStrip? {
        let words = CaptureBadge.of(capture, queueNote: queueNote)?.label ?? capture.status
        if let failure = capture.noteFailure, !failure.isEmpty {
            return capture.hasNotes
                ? nil
                : StageStrip(stages: [.done, .done, .done, .failed], words: words, needsAttention: true)
        }
        if capture.hasNotes { return nil }
        switch capture.status {
        case "transcribing":
            return StageStrip(stages: [.done, .current, .pending, .pending], words: words, needsAttention: false)
        case "syncing":
            return StageStrip(stages: [.done, .done, .current, .pending], words: words, needsAttention: false)
        case "generating":
            let generatingWords: String = {
                if queueNote == nil, let subject {
                    return "Writing \(subject.displayName.lowercased()) notes…"
                }
                return words
            }()
            return StageStrip(
                stages: [.done, .done, .done, .current], words: generatingWords,
                needsAttention: queueNote != nil
            )
        case "transcript_only":
            return StageStrip(stages: [.done, .done, .done, .failed], words: words, needsAttention: false)
        case "failed":
            return StageStrip(stages: [.done, .done, .done, .failed], words: words, needsAttention: true)
        default:
            return nil
        }
    }
}

/// The card language: every state is a fill, a dashed outline or a rim, with words. No new hues.
enum CardTreatment: Equatable, Sendable {
    /// Pastel fill, ink title. A chip only when a new version failed and the old notes stand.
    case filled(chip: String?)
    /// 2pt dashed pastel outline on charcoal, white title, the stage bars and their words.
    case outline(StageStrip)
    /// `raised` card, 2pt solid pastel rim, dark chip. The transcript is inside.
    case rimmed(chip: String, showsAlertGlyph: Bool)

    static func of(
        _ capture: CaptureSummary,
        queueNote: String? = nil,
        subject: FolderSubject? = nil
    ) -> CardTreatment {
        if let failure = capture.noteFailure, !failure.isEmpty {
            return capture.hasNotes
                ? .filled(chip: "New version failed")
                : .rimmed(chip: "Notes did not generate", showsAlertGlyph: true)
        }
        if !capture.hasNotes {
            switch capture.status {
            case "transcript_only": return .rimmed(chip: "Transcript only", showsAlertGlyph: false)
            case "failed": return .rimmed(chip: "Did not finish", showsAlertGlyph: true)
            default: break
            }
        }
        if let strip = StageStrip.of(capture, queueNote: queueNote, subject: subject) {
            return .outline(strip)
        }
        return .filled(chip: nil)
    }

    static func of(_ item: QueuedCapture, transcribingNow: Bool = false) -> CardTreatment {
        .outline(StageStrip.of(item, transcribingNow: transcribingNow))
    }

    var isInProgress: Bool {
        if case .outline = self { return true }
        return false
    }

    /// The one card drawn wide in a grid: the first (newest) with readable notes and a summary.
    static func featuredIndex(in captures: [CaptureSummary]) -> Int? {
        captures.firstIndex { capture in
            capture.hasNotes
                && (capture.noteFailure ?? "").isEmpty
                && !(capture.noteSummary ?? "").isEmpty
        }
    }
}

/// The date line on a D card, in sentence case: "Today, 09:00", "Yesterday", "11 Nov".
///
/// `CaptureCardText.stamp` speaks the earlier design's small caps ("TODAY · 09:00"). D sets dates
/// in sentence case, so this re-cases the day and keeps the time exactly as the locale wrote it
/// ("9:00 AM" must not become "9:00 Am"). Belongs in MurmurKit as a third `StampStyle` once that
/// can change.
enum CardMetaText {

    /// Day and time wherever the day is one word ("Today, 09:00", "Yesterday, 14:00"). What
    /// Search and the lecture screen show.
    static func stamp(
        for date: Date,
        now: Date = Date(),
        calendar: Calendar = .autoupdatingCurrent
    ) -> String {
        sentenceCase(CaptureCardText.stamp(for: date, now: now, style: .full, calendar: calendar))
    }

    /// The Library card's shorter line: the time only for today ("Today, 09:00"), the day alone
    /// otherwise ("Yesterday", "11 Nov"), so a half-width card's date never wraps.
    static func libraryStamp(
        for date: Date,
        now: Date = Date(),
        calendar: Calendar = .autoupdatingCurrent
    ) -> String {
        let style: CaptureCardText.StampStyle = calendar.isDate(date, inSameDayAs: now)
            ? .full
            : .compact
        return sentenceCase(CaptureCardText.stamp(for: date, now: now, style: style, calendar: calendar))
    }

    private static func sentenceCase(_ raw: String) -> String {
        let parts = raw.components(separatedBy: " · ")
        let day = parts[0].lowercased().localizedCapitalized
        guard parts.count > 1 else { return day }
        return "\(day), \(parts.dropFirst().joined(separator: " · "))"
    }
}
