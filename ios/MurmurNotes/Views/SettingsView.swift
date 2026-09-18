import MurmurKit
import SwiftUI

/// The app's first Settings screen.
///
/// It exists because something had to be settable, and it is deliberately short. Two things are
/// on it: the toggle that was asked for, and the one action the app already *told* the user was
/// here — `APIError.unauthorized` reads "This device is not authorised. Register it again in
/// Settings", which has been a promise to a screen that did not exist. Nothing else was invented
/// to fill it out; a settings screen full of switches nobody asked for is how an app acquires
/// states its own author cannot reason about.
///
/// Note what is *not* here, and cannot be: the device key. It is a bearer credential and lives in
/// the Keychain, behind `KeychainStore`. The only thing this screen can do with it is throw it
/// away, and even that goes through `DeviceEnrolment` rather than touching storage directly.
struct SettingsView: View {

    @Environment(\.dismiss) private var dismiss

    /// Mirrored into view state rather than read through `@AppStorage`.
    ///
    /// `@AppStorage` would need the default value written out a second time, next to the key, and
    /// a default that disagrees with `MurmurPreferences`'s is a setting that reads as one thing
    /// on this screen and behaves as another when Record is tapped. One definition of the
    /// default, in the type that owns it.
    @State private var asksForName = MurmurPreferences.asksForNameBeforeRecording(in: .standard)

    @State private var isConfirmingSignOut = false

    /// What is still only on this phone, so the sign-out warning can be specific rather than
    /// vague. Nil until it has been counted, which is why the sentence has a general form too.
    @State private var waitingCount: Int?

    var body: some View {
        NavigationStack {
            List {
                SwiftUI.Section {
                    Toggle("Ask for a name before recording", isOn: $asksForName)
                        .onChange(of: asksForName) { _, asks in
                            MurmurPreferences.setAsksForNameBeforeRecording(asks, in: .standard)
                        }
                } header: {
                    Text("Recording")
                } footer: {
                    // The sentence people will actually want to read before turning this on. The
                    // question it answers — "will I miss the start of the lecture?" — is the only
                    // reason to hesitate, and the answer is no.
                    Text("Recording starts the instant you tap Record either way. With this on, the name appears over the running recorder, already filled in and selected: type over it, or ignore it.")
                }

                SwiftUI.Section {
                    LabeledContent("Server", value: DeviceEnrolment.baseURL.host() ?? "—")
                    Button(role: .destructive) {
                        isConfirmingSignOut = true
                    } label: {
                        Text("Forget this device")
                    }
                } header: {
                    Text("Device")
                } footer: {
                    Text("Forgetting this device removes its key from this phone. Your recordings stay on the server; you register again with the setup secret.")
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
            .task { waitingCount = await CaptureCoordinator.shared.pendingUploads().count }
            .confirmationDialog(
                "Forget this device?",
                isPresented: $isConfirmingSignOut,
                titleVisibility: .visible
            ) {
                Button("Forget it", role: .destructive) {
                    Enrolment.shared.signOut()
                    dismiss()
                }
                Button("Keep it", role: .cancel) { isConfirmingSignOut = false }
            } message: {
                Text(signOutWarning)
            }
        }
    }

    /// Names the one thing that is actually destroyed by signing out.
    ///
    /// A recording in the outbox has never reached the server — that is what being in the outbox
    /// means — and the queue cannot send it without the device key. So this is the one moment
    /// where forgetting a key loses a lecture, and the number is worth having: "one recording"
    /// changes the decision in a way that "some recordings might" does not.
    private var signOutWarning: String {
        switch waitingCount {
        case .some(0), .none:
            return "Everything on this phone has reached the server."
        case .some(1):
            return "One recording has not finished uploading. It is only on this phone, and forgetting the key means it can never be sent. Cancel, connect to a network, and let it upload first."
        case .some(let count):
            return "\(count) recordings have not finished uploading. They are only on this phone, and forgetting the key means they can never be sent. Cancel, connect to a network, and let them upload first."
        }
    }
}
