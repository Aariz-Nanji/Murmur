import SwiftUI
import MurmurKit
import UIKit

struct RecordingView: View {
    @Bindable var recorder: AudioRecorderService
    let onStop: () -> Void

    /// Whether to ask what this lecture is called — **over the top of a recording that is
    /// already running.**
    ///
    /// The ordering is the whole design of this feature and it is worth being explicit about.
    /// The microphone is opened by `LibraryView.startRecording` before anything on this screen is
    /// drawn, so by the time the field below has focus the opening sentence is already on disk.
    /// The alternative — ask first, record on Done — is the one that loses audio, and it loses it
    /// in the worst possible circumstances: a lecture starts once, the user is looking at a
    /// keyboard, and the thing they will never know they missed is the sentence that said what
    /// the lecture is about.
    ///
    /// Which also decides what this is *not*: there is no Cancel and no Start. The recording is
    /// not waiting for an answer, so the only thing the field can do is change a name, and
    /// dismissing it keeps the suggestion. That is why it is an inline card rather than a sheet
    /// or an alert — both of those read as a question the app is blocked on.
    @Binding var isNaming: Bool
    @Binding var proposedName: String
    /// Called when the user commits a name. Nothing is called if they never do.
    let onName: (String) -> Void

    var body: some View {
        VStack(spacing: 32) {
            Text(timeString(recorder.elapsed))
                .font(.system(size: 64, weight: .light, design: .rounded))
                .monospacedDigit()          // stops the layout jittering as digits change
                .contentTransition(.numericText())

            if isNaming {
                NamePrompt(name: $proposedName) { committed in
                    isNaming = false
                    onName(committed)
                } dismiss: {
                    isNaming = false
                }
            }

            // A live meter is the only honest proof the microphone is working. A spinner is not.
            LevelMeter(level: recorder.level)
                .frame(height: 8)
                .padding(.horizontal, 40)

            if case .low(let seconds) = recorder.diskWarning {
                Label("About \(seconds / 60) minutes of space left", systemImage: "externaldrive.badge.exclamationmark")
                    .foregroundStyle(.orange)
            } else if case .critical(let seconds) = recorder.diskWarning {
                Label("Storage almost full — \(seconds / 60) minutes left", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
            }

            Spacer()

            HStack(spacing: 48) {
                Button {
                    recorder.addBookmark()
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                } label: {
                    VStack {
                        Image(systemName: "bookmark.fill").font(.title)
                        Text("Bookmark").font(.caption)
                    }
                }
                .disabled(recorder.session?.state != .recording)

                Button(role: .destructive, action: onStop) {
                    VStack {
                        Image(systemName: "stop.circle.fill").font(.system(size: 56))
                        Text("Stop").font(.caption)
                    }
                }
            }
            .padding(.bottom, 48)
        }
        .padding()
        // The screen must not sleep mid-lecture — the recording survives it, but the user
        // watching the timer should not have to keep tapping.
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
    }

    private func timeString(_ interval: TimeInterval) -> String {
        let total = Int(interval)
        return String(format: "%02d:%02d:%02d", total / 3600, (total % 3600) / 60, total % 60)
    }
}

/// The name field, over a recording that is already running.
///
/// Its own type so `RecordingView.body` stays inside the Swift type checker's budget — the
/// library next door has already been split for exactly that reason — and so the wording lives in
/// one place.
private struct NamePrompt: View {
    @Binding var name: String
    let commit: (String) -> Void
    let dismiss: () -> Void

    private var isBlank: Bool {
        name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Says the thing the user most needs to know at this exact moment. Without it, a
            // field appearing where none used to reads as "we are waiting for you", which is the
            // impression the whole design is arranged to avoid.
            Label("Already recording", systemImage: "checkmark.circle.fill")
                .font(.footnote.weight(.medium))
                .foregroundStyle(.green)

            SelectedTextField(text: $name, placeholder: "Name this lecture") {
                guard !isBlank else { return }
                commit(name)
            }
            .padding(10)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 10))

            HStack {
                // "Keep" rather than "Cancel": nothing is cancelled, the suggestion simply
                // stands. A Cancel here would imply it stops the recording.
                Button("Keep suggestion", action: dismiss)
                    .font(.footnote)
                Spacer()
                Button("Done") { commit(name) }
                    .buttonStyle(.borderedProminent)
                    // A courtesy, not the check. `CapturePlan.named(_:)` refuses a blank name
                    // through `CaptureUpdate.rename(to:)`, which is the same refusal a rename
                    // from the library goes through — and the one that matters, because a
                    // pre-filled field that starts selected is wiped by a single keystroke.
                    .disabled(isBlank)
            }
        }
        .padding(14)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
        .padding(.horizontal, 20)
    }
}

/// A text field whose contents are selected the moment it appears.
///
/// SwiftUI's `TextField` cannot do this: it places the caret at the end of the text, so a
/// pre-filled suggestion has to be deleted character by character before a different name can be
/// typed. Selected, the same field is one keystroke from "type straight over it" and one tap from
/// "that will do", which is the entire point of pre-filling it.
///
/// Wrapping `UITextField` rather than reaching for the usual trick — observing
/// `UITextField.textDidBeginEditingNotification` and calling `selectAll` on whatever object it
/// carries — because that notification is global: it fires for every text field in the process,
/// including the rename alert and the new-folder field, and would quietly change how those behave
/// for as long as this view happened to be alive.
/// Takes focus and selects itself once, when it reaches a window.
///
/// The timing is the fiddly part and it is worth writing down why it is done this way. The prompt
/// is raised in the same turn as the recording starts, so this field is created while the
/// full-screen cover is still animating in; `becomeFirstResponder` called then — from
/// `makeUIView`, or from `onAppear` — is ignored often enough to matter, and the symptom is a
/// card that looks interactive with no keyboard under it. `didMoveToWindow` is the first moment
/// the field is really in the hierarchy, and the hop after it clears the presentation animation.
///
/// Once, guarded by the flag, because `didMoveToWindow` fires again whenever the view moves — and
/// a field that grabs focus back after the user has dismissed the keyboard is worse than one that
/// never took it.
private final class SelectingTextField: UITextField {
    private var hasTakenFocus = false

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil, !hasTakenFocus else { return }
        hasTakenFocus = true

        DispatchQueue.main.async { [weak self] in
            guard let self, self.window != nil else { return }
            self.becomeFirstResponder()
            // After focus, not before: taking first responder places the caret at the end, so
            // selecting first would be undone by the very call that gives the field focus.
            self.selectAll(nil)
        }
    }
}

private struct SelectedTextField: UIViewRepresentable {
    @Binding var text: String
    let placeholder: String
    let onSubmit: () -> Void

    func makeUIView(context: Context) -> SelectingTextField {
        let field = SelectingTextField()
        field.placeholder = placeholder
        field.text = text
        field.delegate = context.coordinator
        field.returnKeyType = .done
        field.clearButtonMode = .whileEditing
        field.autocapitalizationType = .sentences
        field.font = .preferredFont(forTextStyle: .body)
        field.adjustsFontForContentSizeCategory = true
        field.addTarget(
            context.coordinator, action: #selector(Coordinator.changed(_:)), for: .editingChanged
        )
        return field
    }

    func updateUIView(_ field: SelectingTextField, context: Context) {
        // Guarded, because writing `text` back unconditionally on every redraw — and the timer
        // above redraws this ten times a second — would move the caret to the end after every
        // single keystroke.
        if field.text != text { field.text = text }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text, onSubmit: onSubmit)
    }

    final class Coordinator: NSObject, UITextFieldDelegate {
        private let text: Binding<String>
        private let onSubmit: () -> Void

        init(text: Binding<String>, onSubmit: @escaping () -> Void) {
            self.text = text
            self.onSubmit = onSubmit
        }

        @objc func changed(_ field: UITextField) {
            text.wrappedValue = field.text ?? ""
        }

        func textFieldShouldReturn(_ field: UITextField) -> Bool {
            field.resignFirstResponder()
            onSubmit()
            return false
        }
    }
}

struct LevelMeter: View {
    let level: Float

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                Capsule()
                    .fill(.tint)
                    .frame(width: proxy.size.width * CGFloat(level))
                    .animation(.linear(duration: 0.1), value: level)
            }
        }
    }
}
