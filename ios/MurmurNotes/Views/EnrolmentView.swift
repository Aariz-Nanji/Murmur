import SwiftUI

/// "Connect this iPhone": the one setup step the app has today, drawn as a D onboarding screen
/// (p-3-0 "D · Onboarding & Settings" — charcoal, a 34pt question title, the choice in the middle,
/// a full-width white button at the bottom).
///
/// The redesign's full onboarding (Welcome → Microphone → Lock Screen & widgets → Marks → Speech
/// model) needs settings that do not exist in MurmurKit yet; this screen is where it will begin.
struct EnrolmentView: View {
    @State private var secret = ""
    @State private var isWorking = false
    @State private var error: String?
    let onEnrolled: () -> Void
    /// Debug builds only: whether `-MurmurGallery` may replace this screen with the gallery.
    var showsGalleryShortcut = true

    @Environment(\.murmurTheme) private var theme
    @FocusState private var isFieldFocused: Bool

    var body: some View {
        #if DEBUG
        let gallery = GalleryPage.launchRequest
        if showsGalleryShortcut, gallery.requested {
            DesignGallery(page: gallery.page)
        } else {
            form
        }
        #else
        form
        #endif
    }

    private var form: some View {
        let palette = theme.palette

        return ZStack {
            FrostedBackdrop()

            VStack(alignment: .leading, spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        Text("Connect this iPhone")
                            .murmurText(.onboardingTitle)
                            .foregroundStyle(palette.ink)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityAddTraits(.isHeader)
                            .padding(.top, 72)

                        Text("Enter the setup secret from your Murmur server. It is used once, to connect; this iPhone keeps only the device key it gets back, in the Keychain.")
                            .murmurText(.captionMuted)
                            .foregroundStyle(palette.inkSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.top, 14)

                        SecureField(
                            "",
                            text: $secret,
                            prompt: Text("Setup secret").foregroundStyle(palette.inkMuted)
                        )
                        .murmurText(.row)
                        .foregroundStyle(palette.ink)
                        .tint(palette.ink)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .focused($isFieldFocused)
                        .submitLabel(.go)
                        .onSubmit(connect)
                        .padding(.horizontal, 18)
                        .frame(minHeight: PastelMetrics.primaryButtonHeight)
                        .background(
                            palette.control,
                            in: RoundedRectangle(cornerRadius: PastelMetrics.controlRadius, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: PastelMetrics.controlRadius, style: .continuous)
                                .strokeBorder(palette.ink, lineWidth: isFieldFocused ? 2 : 0)
                        )
                        .padding(.top, 28)
                        .accessibilityLabel("Setup secret")

                        if let error {
                            OfflineBar(message: error, systemImage: "exclamationmark.circle")
                                .padding(.top, 14)
                        }
                    }
                    .padding(.horizontal, PastelMetrics.screenMargin + 4)
                }
                .scrollDismissesKeyboard(.interactively)

                WideAccentButton(
                    title: isWorking ? "Connecting…" : "Connect",
                    systemImage: "link",
                    isDisabled: secret.isEmpty || isWorking,
                    action: connect
                )
                .padding(.horizontal, PastelMetrics.screenMargin)
                .padding(.bottom, 12)
            }
        }
    }

    private func connect() {
        guard !secret.isEmpty, !isWorking else { return }
        isWorking = true
        error = nil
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
}
