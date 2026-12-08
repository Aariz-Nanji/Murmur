import Foundation

/// The only privacy sentences the apps print. They describe what Murmur does today and promise
/// nothing about the future (user decision). PRODUCT.md › Data flow today is the source.
public enum PrivacyCopy {

    /// Words that turn a description into a promise. `PrivacyCopyTests` keeps them out of the
    /// apps' copy and the Mac's permission string.
    public static let bannedPhrases = [
        "never leaves", "never uploaded", "nothing leaves", "never sent", "always stays",
    ]

    /// The Mac sidebar footer and similar one-liners.
    public static func statusLine(on device: WaitingSectionText.Device) -> String {
        "Transcribed on \(device.noun)."
    }

    /// Settings › Recording › Where it goes, and the iPhone's "How Murmur handles your recordings".
    public static func whereItGoes(on device: WaitingSectionText.Device) -> String {
        "Recordings are transcribed on \(device.noun). The transcript, not the audio, is sent to "
            + "your Murmur server, which asks an AI model to write the notes."
    }
}
