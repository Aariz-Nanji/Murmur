import SwiftUI

struct EnrolmentView: View {
    @State private var secret = ""
    @State private var isWorking = false
    @State private var error: String?
    let onEnrolled: () -> Void

    var body: some View {
        VStack(spacing: 20) {
            Text("Connect this iPhone").font(.title.bold())
            Text("Enter the setup secret from your Murmur backend. It is used once and never stored on this device.")
                .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)

            SecureField("Setup secret", text: $secret)
                .textFieldStyle(.roundedBorder)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()

            Button("Connect") {
                isWorking = true
                Task {
                    do {
                        try await DeviceEnrolment.enrol(bootstrapSecret: secret)
                        secret = ""     // out of memory as soon as it has served its purpose
                        onEnrolled()
                    } catch {
                        self.error = error.localizedDescription
                    }
                    isWorking = false
                }
            }
            .buttonStyle(.borderedProminent)
            .disabled(secret.isEmpty || isWorking)

            if let error { Text(error).font(.caption).foregroundStyle(.red) }
        }
        .padding(32)
    }
}
