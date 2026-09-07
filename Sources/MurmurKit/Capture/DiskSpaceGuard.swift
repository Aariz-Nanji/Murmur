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

    /// AAC at 32 kbps mono, the format §4 specifies.
    public static let aacBytesPerSecond: Int64 = 4000

    public let bytesPerSecond: Int64
    /// Never consumed by a recording. A phone with literally zero free bytes misbehaves in ways
    /// far worse than a truncated lecture.
    public let reserveBytes: Int64

    private let provider: @Sendable () -> Int64

    public init(
        bytesPerSecond: Int64 = DiskSpaceGuard.aacBytesPerSecond,
        reserveBytes: Int64 = 200_000_000,
        provider: @escaping @Sendable () -> Int64
    ) {
        self.bytesPerSecond = bytesPerSecond
        self.reserveBytes = reserveBytes
        self.provider = provider
    }

    /// Reads the volume the recordings directory lives on.
    public init(directory: URL, bytesPerSecond: Int64 = DiskSpaceGuard.aacBytesPerSecond) {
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
