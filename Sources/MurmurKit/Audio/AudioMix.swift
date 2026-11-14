import Foundation

/// Sums two mono Float32 streams into one.
///
/// Deliberately not a weighted mix. The two sources are a lecturer coming out of the speakers
/// and the user asking a question, and there is no fixed ratio between them worth guessing —
/// system volume and microphone gain both move independently. Summing keeps both audible and
/// leaves loudness to the recogniser, which normalises anyway.
public enum AudioMix {

    public static func sum(_ a: [Float], _ b: [Float]) -> [Float] {
        let n = max(a.count, b.count)
        guard n > 0 else { return [] }

        var out = [Float](repeating: 0, count: n)
        for i in 0..<n {
            let left = i < a.count ? a[i] : 0
            let right = i < b.count ? b[i] : 0
            // Clamp, never wrap. Two loud sources exceed 1.0 regularly, and a wrapped sample is
            // a click that the recogniser hears as a consonant.
            out[i] = max(-1, min(1, left + right))
        }
        return out
    }
}
