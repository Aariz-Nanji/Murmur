import AppKit
import MurmurKit
import SwiftUI

/// The menu that drops down from the menu bar icon (FR-6).
struct MenuBarView: View {
    @Bindable var state: AppState

    var body: some View {
        // Status line — the first thing you want when something isn't working.
        Text(statusLine)

        if case .failed(let message) = state.engine.models.state {
            Text("Model error: \(message)")
        }

        Divider()

        Button(state.engine.state.isRecording ? "Stop Dictation" : "Start Dictation") {
            state.engine.toggleFromMenu()
        }
        .disabled(!state.engine.models.state.isReady && !state.engine.state.isRecording)

        Text("Hold \(state.settings.hotkey.displayName) anywhere to dictate")
            .font(.caption)

        Divider()

        // Only a Stop. There is deliberately no "Start" for meetings here: the one way to begin
        // recording a class is the offer that appears when one starts, which is what keeps a
        // recording from ever running without a deliberate click.
        if state.isRecordingMeeting {
            Button("Stop Recording Meeting") {
                Task { await state.stopMeetingRecording() }
            }
        }

        Button("Open Meeting Recordings") {
            NSWorkspace.shared.open(MeetingAudioFile.directory())
        }

        Divider()

        Button("Settings…") {
            WindowPresenter.settings.show()
        }
        .keyboardShortcut(",", modifiers: .command)

        Button("Permissions & Setup…") {
            OnboardingPresenter.show()
        }

        Button("Open Log") {
            revealLog()
        }

        if !state.engine.lastSamples.isEmpty {
            // M3's acceptance test: prove the captured audio is really 16 kHz mono by
            // listening to it.
            Button("Save Last Recording to Downloads") {
                saveLastRecording()
            }
        }

        Divider()

        Button("Quit Murmur") {
            NSApplication.shared.terminate(nil)
        }
        .keyboardShortcut("q", modifiers: .command)
    }

    private var statusLine: String {
        if state.engine.models.state.isBusy {
            return state.engine.models.state.summary
        }
        switch state.engine.state {
        case .idle:
            return state.engine.models.state.isReady ? "Ready" : state.engine.models.state.summary
        default:
            return state.engine.state.summary
        }
    }

    private func revealLog() {
        let url = LogFile.shared.currentFileURL()
        if !FileManager.default.fileExists(atPath: url.path) {
            FileManager.default.createFile(atPath: url.path, contents: Data())
        }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    private func saveLastRecording() {
        do {
            let url = try WAVWriter.writeToDownloads(samples: state.engine.lastSamples)
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } catch {
            murmurLog(.error, Log.ui, "ui", "could not write WAV: \(error.localizedDescription)")
        }
    }
}
