import SwiftUI
import MurmurKit

@main
struct MurmurNotesApp: App {
    var body: some Scene {
        WindowGroup {
            VStack(spacing: 12) {
                Text("Murmur Notes").font(.largeTitle.bold())
                // Reads a value out of MurmurKit. Trivial on purpose: the only thing this task
                // is establishing is that the shared package links and runs on iOS, which no
                // compiler had ever checked before now.
                Text("Audio format: \(Int(AudioFormat.sampleRate)) Hz mono")
                    .foregroundStyle(.secondary)
            }
        }
    }
}
