// AVAudioPCMBuffer predates Sendable annotation; the converter input block below is invoked
// synchronously on the calling thread despite being typed @Sendable — same reason
// `AudioRecorder` reaches for @preconcurrency.
@preconcurrency import AVFoundation
import CoreGraphics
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

    /// Delivered as samples arrive, on the stream's own queue — not the main actor.
    ///
    /// Set this before `start()` and never reassign it while capture is running: it is read on
    /// the sample-handler queue, so a reassignment from another thread mid-lecture is a race the
    /// `@unchecked` above is promising does not happen. Stopping and restarting is the safe way
    /// to change where samples go.
    public var onSamples: (([Float]) -> Void)?

    /// Built once per source format. Exposed so the conversion — where the bugs are — is testable
    /// without a live stream.
    ///
    /// **Resamples only; it does not change the channel count.** Asking `AVAudioConverter` to go
    /// from two channels to one does not mix them: measured 2026-09-24, it keeps channel 0 and
    /// silently discards channel 1, so a lecturer the conferencing app had panned right came out
    /// of a stereo capture as pure silence. It reports no error and the frame count looks right,
    /// which is how that survived a review. The downmix is therefore done explicitly in
    /// `convert`, where `testStereoIsDownmixedRatherThanDropped` can see it.
    static func makeConverter(from source: AVAudioFormat) -> AVAudioConverter? {
        guard let target = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: AudioFormat.sampleRate,
            channels: source.channelCount,
            interleaved: false
        ) else { return nil }
        return AVAudioConverter(from: source, to: target)
    }

    /// Convert one captured chunk to 16 kHz mono, rebuilding the converter if the format moved.
    ///
    /// Split out of the stream callback below, which is where three of the four defects found in
    /// this file's first review lived — reachable only from a live `SCStream` and therefore from
    /// no test at all. Everything here can be driven by a synthesised `AVAudioPCMBuffer`.
    ///
    /// Returns `nil` when the chunk cannot be converted, so the caller drops it rather than
    /// publishing uninitialised memory as audio.
    ///
    /// One chunk in, one array out — which means the converter runs dry on every call and keeps
    /// a little audio inside its filter, so slightly fewer frames come out than went in. That
    /// shortfall is bounded and does not accumulate (measured: 1,094 frames over 10 chunks, 385
    /// over 200), which is the property `MeetingMixer` depends on and
    /// `testTheConversionShortfallIsBoundedAndDoesNotAccumulate` pins down. Note also that
    /// `converter.reset()` must *not* be called per chunk: the filter state carried between
    /// calls is what keeps chunk boundaries continuous.
    ///
    /// Callback-queue only, like the state it touches.
    func convert(_ input: AVAudioPCMBuffer) -> [Float]? {
        guard input.frameLength > 0 else { return nil }

        // Rebuild when the format changes — a headset connecting mid-lecture changes the rate,
        // and a converter built for the old one silently produces nothing.
        let incoming = input.format
        if converter == nil
            || sourceFormat?.sampleRate != incoming.sampleRate
            || sourceFormat?.channelCount != incoming.channelCount {
            converter = Self.makeConverter(from: incoming)
            sourceFormat = incoming
        }
        guard let converter else { return nil }

        let ratio = AudioFormat.sampleRate / incoming.sampleRate
        let capacity = AVAudioFrameCount(Double(input.frameLength) * ratio) + 1024
        guard let output = AVAudioPCMBuffer(
            pcmFormat: converter.outputFormat, frameCapacity: capacity
        ) else { return nil }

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

        guard status != .error, error == nil, output.frameLength > 0 else { return nil }

        // This `Array` is the one allocation per callback that cannot be pooled: it is handed to
        // `MeetingMixer`, which consumes it asynchronously on its own queue after this call has
        // returned, so a reused buffer would be overwritten while still being read.
        //
        // The two `AVAudioPCMBuffer`s above could be pooled — they never escape — and are
        // deliberately not. At SCStream's cadence a 92-minute lecture makes on the order of
        // 300k allocations, which is tens of milliseconds of malloc spread across an hour and a
        // half, on an ordinary dispatch queue rather than a real-time audio thread. Pooling them
        // would trade that for mutable capacity-and-format state on the callback path, and for a
        // dependency on `mutableAudioBufferList` resetting its byte sizes between reuses — which
        // is exactly the kind of untestable subtlety that produced this file's first three bugs.
        return AudioDownmix.monoSamples(of: output)
    }

    public func start() async throws {
        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(
                false, onScreenWindowsOnly: false
            )
        } catch {
            murmurLog(.error, Log.audio, "audio",
                      "shareable content unavailable: \(error.localizedDescription)")
            // SCShareableContent is the call that fails when Screen Recording is not granted,
            // but it is not the *only* reason it fails — the window server can decline for
            // transient reasons too. Telling someone to go grant a permission they already
            // granted sends them into System Settings to stare at a ticked box, so the missing
            // permission has to be established rather than assumed. Preflight is the direct
            // answer; `userDeclined` is ScreenCaptureKit's own way of saying the same thing and
            // covers a denial that lands between the preflight and the throw.
            if !CGPreflightScreenCaptureAccess()
                || (error as NSError).code == SCStreamError.Code.userDeclined.rawValue {
                throw CaptureError.permissionDenied
            }
            throw CaptureError.streamFailed(error.localizedDescription)
        }
        guard let display = content.displays.first else {
            // An empty display list is the other face of a denial: on some macOS versions
            // SCShareableContent returns successfully with nothing in it rather than throwing.
            // Preflight is what tells the two apart, so the user gets "grant the permission"
            // instead of the baffling "no display was available" on a Mac with a screen.
            throw CGPreflightScreenCaptureAccess() ? CaptureError.noDisplay : .permissionDenied
        }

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

        // Capacity is the buffer's own frame count rather than a fixed 8192: SCStream chooses its
        // chunk size, and a destination smaller than the chunk is refused with
        // `kCMSampleBufferError_ArrayTooSmall` — nothing is written past the end, but nothing is
        // written at all, and the frameLength set below would then publish uninitialised memory
        // as audio. Sizing to the chunk means the copy cannot fail for that reason.
        guard let input = AVAudioPCMBuffer(
            pcmFormat: incoming, frameCapacity: AVAudioFrameCount(frames)
        ) else { return }

        // Returns an OSStatus rather than throwing. A partial copy would feed the converter
        // uninitialised memory, so a failure drops the chunk instead.
        let copied = CMSampleBufferCopyPCMDataIntoAudioBufferList(
            buffer, at: 0, frameCount: Int32(frames), into: input.mutableAudioBufferList
        )
        guard copied == noErr else { return }
        input.frameLength = AVAudioFrameCount(frames)

        // Everything past this point is `convert`, which a test can reach without an SCStream.
        guard let samples = convert(input) else { return }
        onSamples?(samples)
    }
}
