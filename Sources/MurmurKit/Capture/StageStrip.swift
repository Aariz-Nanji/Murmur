import Foundation

// How a lecture card is drawn, decided once for every surface.
//
// The words come from the vocabularies MurmurKit already speaks (`WaitingSectionText`,
// `CaptureBadge`), so a card and anything else in the app cannot describe one state two ways.
// The iPhone target carries an earlier copy of these types in `PastelCardState.swift`, written to
// the same interface while MurmurKit could not change; that copy shadows these there until it is
// deleted.

/// The four named stages every lecture passes through, in order, on every surface.
public enum PipelineStage: Int, CaseIterable, Sendable {
    case saved, transcribed, uploaded, notes

    public var label: String {
        switch self {
        case .saved: return "Saved"
        case .transcribed: return "Transcribed"
        case .uploaded: return "Uploaded"
        case .notes: return "Notes"
        }
    }
}

public enum StageProgress: Equatable, Sendable {
    case done, current, pending, failed
}

/// Where one lecture is. Named stages and words only: **no percentage**, by user decision, and
/// because no field carries progress.
public struct StageStrip: Equatable, Sendable {

    /// Always four, in `PipelineStage` order.
    public let stages: [StageProgress]
    public let words: String
    /// True when nothing will move without a person.
    public let needsAttention: Bool

    public init(stages: [StageProgress], words: String, needsAttention: Bool) {
        precondition(stages.count == PipelineStage.allCases.count)
        self.stages = stages
        self.words = words
        self.needsAttention = needsAttention
    }

    /// The stage under way, or the one that failed.
    public var activeStage: PipelineStage? {
        stages.firstIndex(where: { $0 == .current || $0 == .failed })
            .flatMap(PipelineStage.init(rawValue:))
    }

    /// "Step 4 of 4, Notes. Making notes…"
    public var accessibilityLabel: String {
        guard let stage = activeStage else { return words }
        return "Step \(stage.rawValue + 1) of \(PipelineStage.allCases.count), \(stage.label). \(words)"
    }

    /// A recording still in this device's outbox.
    ///
    /// `transcribingNow` is the one fact the outbox does not hold: that this device is turning the
    /// recording into text at this moment.
    public static func of(
        _ item: QueuedCapture, on device: WaitingSectionText.Device, transcribingNow: Bool = false
    ) -> StageStrip {
        let status = WaitingSectionText.status(for: item, on: device)
        if item.needsTranscription {
            let now: String
            switch device {
            case .mac: now = "Transcribing here…"
            case .phone: now = "Transcribing on this phone…"
            }
            return StageStrip(
                stages: [.done, .current, .pending, .pending],
                words: transcribingNow ? now : status.label,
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
    public static func of(_ capture: CaptureSummary, queueNote: String? = nil) -> StageStrip? {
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
            return StageStrip(
                stages: [.done, .done, .done, .current], words: words,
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
public enum CardTreatment: Equatable, Sendable {
    /// Pastel fill, ink title. A chip only when a new version failed and the old notes stand.
    case filled(chip: String?)
    /// 2pt dashed pastel outline on charcoal, white title, the stage segments and their words.
    case outline(StageStrip)
    /// `raised` card, 2pt solid pastel rim, dark chip. The transcript is inside.
    case rimmed(chip: String, showsAlertGlyph: Bool)

    public static func of(_ capture: CaptureSummary, queueNote: String? = nil) -> CardTreatment {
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
        if let strip = StageStrip.of(capture, queueNote: queueNote) { return .outline(strip) }
        return .filled(chip: nil)
    }

    public static func of(
        _ item: QueuedCapture, on device: WaitingSectionText.Device, transcribingNow: Bool = false
    ) -> CardTreatment {
        .outline(StageStrip.of(item, on: device, transcribingNow: transcribingNow))
    }

    public var isInProgress: Bool {
        if case .outline = self { return true }
        return false
    }

    /// The words that name this card's state, for VoiceOver and for a one-line status.
    public func stateWords(for capture: CaptureSummary) -> String {
        switch self {
        case .filled(let chip): return chip ?? CaptureBadge.of(capture)?.label ?? capture.status
        case .outline(let strip): return strip.accessibilityLabel
        case .rimmed(let chip, _): return chip
        }
    }

    /// The one card drawn wide in a grid: the first (newest) with readable notes and a summary.
    public static func featuredIndex(in captures: [CaptureSummary]) -> Int? {
        captures.firstIndex { capture in
            capture.hasNotes
                && (capture.noteFailure ?? "").isEmpty
                && !(capture.noteSummary ?? "").isEmpty
        }
    }
}

/// The lines on a D card that are not its title.
public enum CardMetaText {

    /// The date line in sentence case: "Today, 09:00", "Yesterday, 14:10", "11 Nov".
    ///
    /// `CaptureCardText.stamp` speaks the earlier design's small caps ("TODAY · 09:00"). D sets
    /// dates in sentence case, so this re-cases the day and keeps the time exactly as the locale
    /// wrote it: "9:00 AM" must not become "9:00 Am".
    public static func stamp(
        for date: Date,
        now: Date,
        calendar: Calendar = .autoupdatingCurrent,
        locale: Locale = .autoupdatingCurrent
    ) -> String {
        let raw = CaptureCardText.stamp(
            for: date, now: now, style: .full, calendar: calendar, locale: locale)
        let parts = raw.components(separatedBy: " · ")
        let day = parts[0].lowercased(with: locale).capitalized(with: locale)
        guard parts.count > 1 else { return day }
        return "\(day), \(parts.dropFirst().joined(separator: " · "))"
    }

    /// "52 minutes", "1 hour 1 minute": a duration as it is said aloud.
    public static func spokenDuration(seconds: Int) -> String {
        let total = max(0, seconds)
        if total < 60 { return "\(total) second\(total == 1 ? "" : "s")" }
        let minutes = total / 60
        let hours = minutes / 60
        let rest = minutes % 60
        var parts: [String] = []
        if hours > 0 { parts.append("\(hours) hour\(hours == 1 ? "" : "s")") }
        if rest > 0 || parts.isEmpty { parts.append("\(rest) minute\(rest == 1 ? "" : "s")") }
        return parts.joined(separator: " ")
    }

    /// One sentence per card: "Integration by parts, Calculus, Today, 09:05, 52 minutes, Notes ready".
    ///
    /// The folder is said even though the card's colour shows it: colour is never the only
    /// carrier.
    public static func accessibilityLabel(
        title: String, folderName: String?, stamp: String, durationSeconds: Int, state: String
    ) -> String {
        let folder = (folderName?.isEmpty == false) ? folderName! : "No folder"
        return [title, folder, stamp, spokenDuration(seconds: durationSeconds), state]
            .joined(separator: ", ")
    }
}
