import SwiftUI
import MurmurKit

struct CaptureDetailView: View {
    let payload: CapturePayload

    var body: some View {
        List {
            if !payload.bookmarks.isEmpty {
                Section("Bookmarks") {
                    ForEach(payload.bookmarks, id: \.atMs) { mark in
                        HStack {
                            Text(timeString(mark.atMs)).monospacedDigit().foregroundStyle(.secondary)
                            Text(mark.label ?? "Bookmark")
                        }
                    }
                }
            }
            Section("Transcript") {
                // Segment by segment rather than one wall of text, so a 90-minute lecture stays
                // navigable and the timeline is visible.
                ForEach(payload.transcript.segments, id: \.startMs) { segment in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(timeString(segment.startMs)).font(.caption).foregroundStyle(.secondary)
                        Text(segment.text)
                    }
                }
            }
        }
        .navigationTitle(payload.title)
        .navigationBarTitleDisplayMode(.inline)
    }

    private func timeString(_ ms: Int) -> String {
        let total = ms / 1000
        return String(format: "%02d:%02d", total / 60, total % 60)
    }
}
