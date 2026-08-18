import AVFoundation
import Foundation
import MurmurKit

/// Writes captured samples to a `.wav` file.
///
/// This exists for the M3 acceptance test: if the WAV plays back at the right pitch and speed
/// in QuickTime, the sample-rate conversion is correct. A garbled or chipmunk-sounding file is
/// the fastest possible signal that the converter is misconfigured (PRD §7.4).
public enum WAVWriter {

    public enum WriteError: LocalizedError {
        case noSamples
        case formatUnavailable

        public var errorDescription: String? {
            switch self {
            case .noSamples: return "There is no recorded audio to write."
            case .formatUnavailable: return "Could not create the audio format for writing."
            }
        }
    }

    /// Write mono Float32 samples as a 16-bit PCM WAV.
    @discardableResult
    public static func write(
        samples: [Float],
        to url: URL,
        sampleRate: Double = AudioFormat.sampleRate
    ) throws -> URL {
        guard !samples.isEmpty else { throw WriteError.noSamples }

        guard let sourceFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: sampleRate,
            channels: AVAudioChannelCount(AudioFormat.channelCount),
            interleaved: false
        ) else { throw WriteError.formatUnavailable }

        // On disk: plain 16-bit PCM, which every player on the planet understands.
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: AudioFormat.channelCount,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]

        let file = try AVAudioFile(
            forWriting: url,
            settings: settings,
            commonFormat: .pcmFormatFloat32,
            interleaved: false
        )

        guard let buffer = AVAudioPCMBuffer(
            pcmFormat: sourceFormat,
            frameCapacity: AVAudioFrameCount(samples.count)
        ), let channel = buffer.floatChannelData?[0] else {
            throw WriteError.formatUnavailable
        }

        samples.withUnsafeBufferPointer { pointer in
            if let base = pointer.baseAddress {
                channel.update(from: base, count: pointer.count)
            }
        }
        buffer.frameLength = AVAudioFrameCount(samples.count)

        try file.write(from: buffer)
        murmurLog(.info, Log.audio, "audio", "wrote \(samples.count) samples to \(url.path)")
        return url
    }

    /// Convenience for the debug menu item: `~/Downloads/Murmur-<timestamp>.wav`.
    public static func writeToDownloads(samples: [Float]) throws -> URL {
        let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Downloads")
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        let url = downloads.appendingPathComponent("Murmur-\(formatter.string(from: Date())).wav")
        return try write(samples: samples, to: url)
    }
}
