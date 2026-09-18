import Foundation

/// Decides whether there is room to record, and warns while there is still time to do something
/// about it (§4).
///
/// Free space arrives through an injected closure rather than being read directly, so the
/// interesting cases — nearly full, filling up mid-lecture, freed up again — are testable
/// without a real disk.
public struct DiskSpaceGuard: Sendable {

    public enum Warning: Equatable, Sendable {
        case none
        /// Under ten minutes of headroom.
        case low(remainingSeconds: Int)
        /// Under two minutes. The UI should be impossible to miss by this point.
        case critical(remainingSeconds: Int)
    }

    /// Uncompressed 16-bit LPCM, 16 kHz, mono: 16000 × 2 bytes.
    ///
    /// **Eight times what AAC at 32 kbps cost, and the number had to move in the same change that
    /// moved the recorder.** A 90-minute lecture goes from ~21.6 MB to ~172.8 MB. Left at 4000
    /// this guard would have gone on promising eighty minutes of headroom to a phone with ten
    /// minutes left — a wrong number under the timer for the whole lecture, which is worse than
    /// the blank space there would be with no guard at all, because the user acts on it.
    ///
    /// The format is uncompressed because that is what makes a killed recording survive: an AAC
    /// `.m4a` has no index until `stop()` writes one, so a crash mid-lecture leaves a file that
    /// decodes to nothing. Disk is the price of that, and it is the cheap side of the trade —
    /// 172 MB is recoverable, a lost lecture is not. See `AudioRecorderService.start`.
    public static let lpcmBytesPerSecond: Int64 = 32_000

    public let bytesPerSecond: Int64
    /// Never consumed by a recording. A phone with literally zero free bytes misbehaves in ways
    /// far worse than a truncated lecture.
    public let reserveBytes: Int64

    private let provider: @Sendable () -> Int64

    public init(
        bytesPerSecond: Int64 = DiskSpaceGuard.lpcmBytesPerSecond,
        reserveBytes: Int64 = 200_000_000,
        provider: @escaping @Sendable () -> Int64
    ) {
        self.bytesPerSecond = bytesPerSecond
        self.reserveBytes = reserveBytes
        self.provider = provider
    }

    /// Reads the volume the recordings directory lives on.
    public init(directory: URL, bytesPerSecond: Int64 = DiskSpaceGuard.lpcmBytesPerSecond) {
        self.init(bytesPerSecond: bytesPerSecond, provider: {
            let values = try? directory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            return Int64(values?.volumeAvailableCapacityForImportantUsage ?? 0)
        })
    }

    public var maximumRecordableSeconds: Int {
        let usable = provider() - reserveBytes
        guard usable > 0, bytesPerSecond > 0 else { return 0 }
        return Int(usable / bytesPerSecond)
    }

    public func canRecord(forSeconds seconds: Int) -> Bool {
        maximumRecordableSeconds >= seconds
    }

    /// What to tell the user, given how long they have already been recording.
    public func warning(afterSeconds elapsed: Int) -> Warning {
        let remaining = maximumRecordableSeconds - elapsed
        switch remaining {
        case ..<0: return .critical(remainingSeconds: 0)
        case 0..<120: return .critical(remainingSeconds: remaining)
        case 120...600: return .low(remainingSeconds: remaining)
        default: return .none
        }
    }
}
