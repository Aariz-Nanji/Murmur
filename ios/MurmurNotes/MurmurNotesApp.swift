import SwiftUI
import MurmurKit

@main
struct MurmurNotesApp: App {
    /// Here for exactly one reason: naming a scene delegate class, which is the only way a
    /// SwiftUI app can be told about a home-screen quick action. See `MurmurAppDelegate`.
    @UIApplicationDelegateAdaptor(MurmurAppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup {
            RootView()
        }
    }
}

/// Whether this phone has a device key, as something a screen can change.
///
/// It used to be a `@State` on `MurmurNotesApp`, seeded once from the Keychain, which was fine
/// while enrolling was the only thing that could change it — `EnrolmentView` is a child of the
/// same view and could flip it directly. Settings can now forget the key, and Settings is
/// presented from the library, several views down: there was no way for it to say so, and a
/// sign-out would have left the user looking at a library that could no longer load anything.
@MainActor
@Observable
final class Enrolment {

    static let shared = Enrolment()

    private(set) var isEnrolled = DeviceEnrolment.isEnrolled

    func enrolled() {
        isEnrolled = true
    }

    func signOut() {
        DeviceEnrolment.signOut()
        isEnrolled = false
    }
}

/// The switch between setup and the library.
///
/// Its own `View` rather than the contents of `WindowGroup` because `Enrolment` is observed by
/// being *read in a body*, and a `WindowGroup`'s trailing closure is not one.
private struct RootView: View {
    private let enrolment = Enrolment.shared

    var body: some View {
        if enrolment.isEnrolled {
            LibraryView()
        } else {
            EnrolmentView { enrolment.enrolled() }
        }
    }
}
