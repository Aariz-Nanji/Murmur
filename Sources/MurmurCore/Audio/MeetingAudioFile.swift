import AVFoundation
import Foundation
import MurmurKit

/// Where a meeting's audio lives, and how it is written.
///
/// **LPCM in a CAF, written as it arrives.** Measured on 2026-09-22: killing a process recording
/// AAC into an `.m4a` leaves a file that cannot be opened at all, because the `moov` atom is
/// written on close. The same test against LPCM/CAF recovered 7.19 of 8 seconds. CAF was built
/// for this — its spec makes "length unknown, still recording" a first-class state.
///
/// It costs 16× the disk of AAC at 32 kbps: the file below is 32-bit float, 16 kHz, mono —
/// 64,000 bytes a second, so a 92-minute lecture is ~353 MB. (An earlier version of this comment
/// said ~176 MB, which is the 16-bit arithmetic the iPhone's `DiskSpaceGuard.lpcmBytesPerSecond`
/// describes; the Mac writes `AVLinearPCMBitDepthKey: 32` with `AVLinearPCMIsFloatKey: true`, so
/// it is twice that. See `DiskSpaceGuard.meetingBytesPerSecond`.) That is the price of a lecture
/// surviving a crash, and it is worth it.
public struct MeetingAudioFile {

    public enum WriterError: LocalizedError {
        case formatUnavailable
        case closed

        public var errorDescription: String? {
            switch self {
            case .formatUnavailable:
                return "Could not describe the 16 kHz mono format the recording is written in."
            case .closed:
                return "The recording file has already been closed."
            }
        }
    }

    /// The installed app's recordings folder, created if it is not there.
    ///
    /// **Never from a test.** This is the folder orphan adoption reads at launch, so a fixture
    /// left in it by a test that crashed or hung becomes an empty class in the user's library, and
    /// a test that tidies up after itself here is deleting beside real recordings. Tests write to
    /// a temporary directory through `url(for:in:)` and give the recorder one to use; resolving
    /// this under XCTest stops the run before anything is created.
    public static func directory() -> URL {
        precondition(
            !isRunningUnderXCTest,
            "A test resolved the installed app's recordings folder. Use MeetingAudioFile.url(for:in:) with a temporary directory."
        )
        let base = productionDirectory
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }

    /// Where `directory()` is, without creating it.
    static var productionDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Murmur/Meetings", isDirectory: true)
    }

    /// Whether this process is a test run, under either runner.
    ///
    /// The bundled harness (`Scripts/run-tests.sh`) says so when it compiles, with
    /// `-D MURMUR_TEST_HARNESS`: its `XCTestCase` is a Swift class in the test binary's own
    /// module, which no lookup by the name "XCTestCase" finds, so detection alone left this false
    /// there and the guard above disarmed. Under SwiftPM the sources are built once for the app
    /// and the tests alike, so there it is detection: the real XCTest is loaded only into a test
    /// run.
    static let isRunningUnderXCTest: Bool = {
        #if MURMUR_TEST_HARNESS
        return true
        #else
        return NSClassFromString("XCTestCase") != nil
        #endif
    }()

    /// Through `RecordingFile`, and not `"\(id.uuidString).caf"` as this used to be.
    ///
    /// The name is not decoration: it is how a recording left behind by a crash is matched back to
    /// a capture, both by `MeetingSync.finish` and by orphan adoption, and both of those read it
    /// through `RecordingFile`. Two spellings of the same rule — one upper-case here, one
    /// lower-case there — agree only because the Mac's disk is case-insensitive, which is a
    /// property of the volume and not of the code. One rule, stated once.
    public static func url(for id: UUID) -> URL {
        url(for: id, in: directory())
    }

    /// The same naming rule in a directory of the caller's choosing.
    public static func url(for id: UUID, in directory: URL) -> URL {
        RecordingFile.url(for: id, in: directory)
    }

    public static func open(at url: URL) throws -> Writer {
        try Writer(url: url)
    }

    /// One open file, appended to as audio arrives.
    ///
    /// **Not thread-safe.** `MeetingMixer` owns the only instance in the recording path and
    /// confines every call to its serial queue; the `@unchecked Sendable` below is that promise
    /// and nothing wider. Handing a `Writer` to two queues would interleave `AVAudioFile.write`
    /// calls on one file handle.
    public final class Writer: @unchecked Sendable {
        /// Optional so `close()` can release it deterministically. See `close()`.
        private var file: AVAudioFile?
        private let format: AVAudioFormat

        init(url: URL) throws {
            guard let format = AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: AudioFormat.sampleRate,
                channels: AVAudioChannelCount(AudioFormat.channelCount),
                interleaved: false
            ) else { throw WriterError.formatUnavailable }
            self.format = format
            self.file = try AVAudioFile(
                forWriting: url,
                settings: [
                    AVFormatIDKey: kAudioFormatLinearPCM,
                    AVSampleRateKey: AudioFormat.sampleRate,
                    AVNumberOfChannelsKey: AudioFormat.channelCount,
                    AVLinearPCMBitDepthKey: 32,
                    AVLinearPCMIsFloatKey: true,
                    AVLinearPCMIsNonInterleaved: true,
                ],
                commonFormat: .pcmFormatFloat32,
                interleaved: false
            )
        }

        /// Frames handed to the file so far. Not re-read from disk — this is what was written.
        public private(set) var framesWritten: Int = 0

        public func append(_ samples: [Float]) throws {
            guard !samples.isEmpty else { return }
            guard let file else { throw WriterError.closed }
            guard let buffer = AVAudioPCMBuffer(
                      pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)
                  ), let channel = buffer.floatChannelData?[0]
            else { throw WriterError.formatUnavailable }
            samples.withUnsafeBufferPointer { channel.update(from: $0.baseAddress!, count: samples.count) }
            buffer.frameLength = AVAudioFrameCount(samples.count)
            try file.write(from: buffer)
            framesWritten += samples.count
        }

        /// Release the file.
        ///
        /// This was drafted as `{}` with the note "AVAudioFile finalises on deinit". The note is
        /// true, and the durability argument it implies is *not* the one that matters here:
        /// `testWritesToDiskAsItGoesRatherThanAccumulating` opens a second reader between two
        /// appends and gets the exact frame count back, so a CAF is already complete and
        /// readable with the writer still open. Nothing about the recording's survival depends
        /// on this method — that is the point of the format.
        ///
        /// What an empty `close()` did cost was a state. With the file always open there was no
        /// way for an append after the recording ended to be anything but a silent write into a
        /// file nobody would read again, and no defined moment at which the descriptor is
        /// released rather than "whenever the mixer happens to be deallocated". Dropping the
        /// `AVAudioFile` here gives both: a deterministic release, and a closed state that makes
        /// a late append throw instead of disappear.
        ///
        /// Idempotent, because teardown paths cannot always know whether it already ran.
        public func close() {
            file = nil
        }

        public var isClosed: Bool { file == nil }
    }
}
