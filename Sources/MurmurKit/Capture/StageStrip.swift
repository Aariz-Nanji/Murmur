import Foundation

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

/// Where one lecture is. Named stages and words only: **no percentage**, by user decision.
///
/// The words come from the vocabularies the library already speaks (`WaitingSectionText` for
/// what is still on this device, `CaptureBadge` for what the server reports), so the strip and
/// a card's chip can never say two different things.
///
/// The iPhone app carries its own copy of this type (`ios/MurmurNotes/Design/PastelCardState.swift`),
/// written to the same interface before MurmurKit had one. Its module-level declarations shadow
/// these, so both build; moving the iPhone onto this file is deleting that one.
public struct StageStrip: Equatable, Sendable {

    /// Always four, in `PipelineStage` order.
    public let stages: [StageProgress]
    public let words: String
    /// True when nothing will move without a person: draw the one action beside it.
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
            return StageStrip(
                stages: [.done, .current, .pending, .pending],
                words: transcribingNow ? transcribingWords(on: device) : status.label,
                needsAttention: transcribingNow ? false : status.needsAttention
            )
        }
        return StageStrip(
            stages: [.done, .done, .current, .pending],
            words: status.label,
            needsAttention: status.needsAttention
        )
    }

    private static func transcribingWords(on device: WaitingSectionText.Device) -> String {
        switch device {
        case .mac: return "Transcribing here…"
        case .phone: return "Transcribing on this phone…"
        }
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
                stages: [.done, .done, .done, .current], words: words, needsAttention: queueNote != nil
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
