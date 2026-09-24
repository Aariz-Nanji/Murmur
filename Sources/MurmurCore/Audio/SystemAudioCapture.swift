// AVAudioPCMBuffer predates Sendable annotation; the converter input block below is invoked
// synchronously on the calling thread despite being typed @Sendable — same reason
// `AudioRecorder` reaches for @preconcurrency.
@preconcurrency import AVFoundation
import Foundation
import MurmurKit
import ScreenCaptureKit

/// Captures what the Mac is playing — the lecturer in a Teams call — as 16 kHz mono Float32.
///
/// ### Why this and not the microphone
/// In an online class the audio arrives through the speakers. A microphone recording of speakers
/// is thin and full of room noise, and with headphones on it captures nothing at all.
///
/// ### What it cannot capture
/// The user's own voice. That goes *out* to Teams and never comes back through the system
/// output, which is why `MeetingRecorder` mixes the microphone in as well.
///
/// ### Threading
/// `@unchecked Sendable` rather than an actor: `SCStreamOutput` is an `@objc` protocol whose
/// callback the system invokes synchronously on the queue we hand it, so it cannot be actor
/// isolated. All mutable state below is touched either before `startCapture()` or on that one
/// sample-handler queue, never both at once.
public final class SystemAudioCapture: NSObject, @unchecked Sendable {

    public enum CaptureError: LocalizedError {
        case permissionDenied
        case noDisplay
        case streamFailed(String)

        public var errorDescription: String? {
            switch self {
            case .permissionDenied:
                return "Murmur needs Screen Recording access to hear a meeting. Grant it in System Settings › Privacy & Security › Screen Recording, then try again."
            case .noDisplay:
                return "No display was available to capture audio from."
            case .streamFailed(let detail):
                return "Could not start capturing system audio: \(detail)"
            }
        }
    }

    private var stream: SCStream?
    private var converter: AVAudioConverter?
    private var sourceFormat: AVAudioFormat?

    /// The buffer the converter's input block should hand over next.
    ///
    /// Instance state rather than a local captured by the block, for the reason `TapProcessor`
    /// documents: the block is typed `@Sendable` by the SDK even though it is invoked
    /// synchronously, so capturing a mutable local in it is a data race as far as Swift 6 is
    /// concerned. Confining it to the sample-handler queue is both correct and quiet.
    private var pendingInput: AVAudioPCMBuffer?

    /// Delivered as samples arrive, on the stream's own queue.
    public var onSamples: (([Float]) -> Void)?

    /// Built once per source format. Exposed so the conversion — where the bugs are — is testable
    /// without a live stream.
    static func makeConverter(from source: AVAudioFormat) -> AVAudioConverter? {
        guard let target = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: AudioFormat.sampleRate,
            channels: AVAudioChannelCount(AudioFormat.channelCount),
            interleaved: false
        ) else { return nil }
        return AVAudioConverter(from: source, to: target)
    }

    public func start() async throws {
        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(
                false, onScreenWindowsOnly: false
            )
        } catch {
            // SCShareableContent is the call that fails when Screen Recording is not granted.
            murmurLog(.error, Log.audio, "audio",
                      "shareable content unavailable: \(error.localizedDescription)")
            throw CaptureError.permissionDenied
        }
        guard let display = content.displays.first else { throw CaptureError.noDisplay }

        let filter = SCContentFilter(display: display, excludingWindows: [])
        let config = SCStreamConfiguration()
        config.capturesAudio = true
        config.excludesCurrentProcessAudio = true   // never record our own HUD sounds
        // The smallest legal video capture, because SCStream requires video configuration even
        // when only audio is wanted. Two pixels a second is the cheapest way to say "audio only".
        config.width = 2
        config.height = 2
        config.minimumFrameInterval = CMTime(value: 1, timescale: 1)

        let stream = SCStream(filter: filter, configuration: config, delegate: nil)
        do {
            try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: .global(qos: .userInitiated))
            try await stream.startCapture()
        } catch {
            throw CaptureError.streamFailed(error.localizedDescription)
        }
        self.stream = stream
        murmurLog(.info, Log.audio, "audio", "system audio capture started")
    }

    public func stop() async {
        try? await stream?.stopCapture()
        stream = nil
        converter = nil
        sourceFormat = nil
        pendingInput = nil
        murmurLog(.info, Log.audio, "audio", "system audio capture stopped")
    }
}

extension SystemAudioCapture: SCStreamOutput {

    public func stream(
        _ stream: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer, of type: SCStreamOutputType
    ) {
        guard type == .audio,
              let description = CMSampleBufferGetFormatDescription(buffer),
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(description),
              let incoming = AVAudioFormat(streamDescription: asbd)
        else { return }

        let frames = CMSampleBufferGetNumSamples(buffer)
        guard frames > 0 else { return }

        // Rebuild when the format changes — a headset connecting mid-lecture changes the rate,
        // and a converter built for the old one silently produces nothing.
        if sourceFormat?.sampleRate != incoming.sampleRate
            || sourceFormat?.channelCount != incoming.channelCount {
            converter = Self.makeConverter(from: incoming)
            sourceFormat = incoming
        }
        // Capacity is the buffer's own frame count rather than a fixed 8192: SCStream chooses its
        // chunk size, and a copy into a buffer smaller than the chunk would be a silent overrun.
        guard let converter,
              let input = AVAudioPCMBuffer(pcmFormat: incoming, frameCapacity: AVAudioFrameCount(frames))
        else { return }

        // Returns an OSStatus rather than throwing. A partial copy would feed the converter
        // uninitialised memory, so a failure drops the chunk instead.
        let copied = CMSampleBufferCopyPCMDataIntoAudioBufferList(
            buffer, at: 0, frameCount: Int32(frames), into: input.mutableAudioBufferList
        )
        guard copied == noErr else { return }
        input.frameLength = AVAudioFrameCount(frames)

        let ratio = AudioFormat.sampleRate / incoming.sampleRate
        let capacity = AVAudioFrameCount(Double(input.frameLength) * ratio) + 1024
        guard let output = AVAudioPCMBuffer(
            pcmFormat: converter.outputFormat, frameCapacity: capacity
        ) else { return }

        pendingInput = input
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { [self] _, statusOut in
            guard let next = pendingInput else {
                // Already handed this chunk over; the converter wants more than we have.
                statusOut.pointee = .noDataNow
                return nil
            }
            pendingInput = nil
            statusOut.pointee = .haveData
            return next
        }
        pendingInput = nil

        guard status != .error, error == nil, output.frameLength > 0,
              let channel = output.floatChannelData?[0] else { return }

        onSamples?(Array(UnsafeBufferPointer(start: channel, count: Int(output.frameLength))))
    }
}
