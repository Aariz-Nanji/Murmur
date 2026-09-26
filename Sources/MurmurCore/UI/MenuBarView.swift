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

        waitingSection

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

    /// What this Mac is still holding, per class, and the one button that can move it.
    ///
    /// **Per-lecture, not per-app, and that distinction is the point.** The menu bar and Settings
    /// already say whether the *speech model* is here; neither says whether a particular class is
    /// waiting on it. Now that a meeting can sit in the outbox with `needsTranscription` set — a
    /// download that timed out, a quit mid-lecture, a Mac that was never connected — the user has
    /// to be able to see that this class, the one they recorded this morning, has not been written
    /// up and why. A recording that is safe but invisible is the failure that cost four lectures
    /// on the phone.
    ///
    /// Drawn through `WaitingSectionText`, the same type the iPhone's library draws, so the two
    /// devices describe the same state in the same words.
    @ViewBuilder
    private var waitingSection: some View {
        // Said even when nothing else is waiting, because these are the entries that will never
        // move on their own and look exactly like ones that are about to.
        if let note = WaitingSectionText.strandedNote(state.strandedMeetings.count, on: .mac) {
            Divider()
            Text(note).font(.caption)
        }

        if !state.waitingMeetings.isEmpty {
            Divider()

            Text(WaitingSectionText.heading(state.waitingMeetings, on: .mac))
                .font(.caption)

            // Every one of them, not a count. The user recorded these individually and the
            // interesting question — "is *that* one safe?" — is not answerable by a number.
            ForEach(state.waitingMeetings, id: \.payload.clientId) { item in
                Text("\(item.payload.title) — \(WaitingSectionText.status(for: item, on: .mac).label)")
            }

            switch WaitingSectionText.action(
                state.waitingMeetings,
                isSpeechModelReady: state.engine.models.state.isReady
            ) {
            case .getSpeechModel:
                // Settings is where the download lives, which is why the button goes there rather
                // than starting one from a menu the user is about to dismiss.
                Button(WaitingSectionText.Action.getSpeechModel.title) {
                    WindowPresenter.settings.show()
                }
            case .finishTranscribing:
                Button(WaitingSectionText.Action.finishTranscribing.title) {
                    state.finishTranscribingMeetings()
                }
                .disabled(state.isFinishingTranscription)
            case .retryUpload:
                Button(WaitingSectionText.Action.retryUpload.title) {
                    state.retryMeetingUploads()
                }
            case nil:
                // Waiting on the network and nothing else. The queue retries by itself; a button
                // here would only offer to do what is already happening.
                EmptyView()
            }
        }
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
