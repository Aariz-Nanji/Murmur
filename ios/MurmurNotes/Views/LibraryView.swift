import SwiftUI
import MurmurKit

struct LibraryView: View {
    @State private var recorder = AudioRecorderService()
    @State private var isRecording = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            VStack {
                Spacer()
                Button {
                    do {
                        try recorder.start(type: .lecture, title: defaultTitle())
                        isRecording = true
                    } catch {
                        self.error = error.localizedDescription
                    }
                } label: {
                    Label("Record a lecture", systemImage: "record.circle")
                        .font(.title2)
                        .padding()
                }
                .buttonStyle(.borderedProminent)
                Spacer()
            }
            .navigationTitle("Library")
            .fullScreenCover(isPresented: $isRecording) {
                RecordingView(recorder: recorder) {
                    _ = recorder.stop()
                    isRecording = false
                }
            }
            .alert("Could not record", isPresented: .constant(error != nil)) {
                Button("OK") { error = nil }
            } message: {
                Text(error ?? "")
            }
        }
    }

    private func defaultTitle() -> String {
        "Lecture — " + Date().formatted(date: .abbreviated, time: .shortened)
    }
}
