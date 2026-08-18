import Foundation

/// The one audio format everything downstream of a microphone agrees on.
///
/// This used to be `AudioRecorder.targetSampleRate`. That was fine while there was a single
/// macOS module, but `AudioRecorder` is `@MainActor` and built on `AVAudioEngine` and
/// `AVCaptureDevice`, so it stays in MurmurCore — while the transcribers, the sample buffer and
/// the WAV writer that need the number are shared with iOS. Hanging a constant off a
/// main-actor audio-capture class also meant `nonisolated static` gymnastics to let the audio
/// thread read it.
///
/// So the constant lives here instead: no capture, no platform APIs, no isolation. There is
/// deliberately no alias left on `AudioRecorder` — two names for one number is how they drift.
public enum AudioFormat {

    /// 16 kHz. Both ASR engines expect it; handing Parakeet 48 kHz audio yields chipmunk
    /// transcripts rather than an error, so every capture path converts down to this (PRD §7.4).
    public static let sampleRate: Double = 16_000

    /// Mono. Speech models take a single channel, and a second one would only double the
    /// bytes going into the Neural Engine.
    public static let channelCount: Int = 1
}
