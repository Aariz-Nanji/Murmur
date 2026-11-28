import SwiftUI
import MurmurKit

@main
struct MurmurNotesApp: App {
    /// Here for exactly one reason: naming a scene delegate class, which is the only way a
    /// SwiftUI app can be told about a home-screen quick action. See `MurmurAppDelegate`.
    @UIApplicationDelegateAdaptor(MurmurAppDelegate.self) private var appDelegate

    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
        }
        // Google Drive exports advance only while Murmur is open (the approved decision): picked
        // up again on every return to the foreground, and let go when the app leaves it. The
        // server keeps the run either way, so nothing is lost in between.
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active:
                Task { await DriveExportCenter.shared.resumeOnForeground() }
            case .background:
                Task { await DriveExportCenter.shared.pause() }
            default:
                break
            }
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
        // A new device key: whatever Drive state was read under the old one is not this device's.
        DriveExportCenter.shared.reset()
    }

    func signOut() {
        DeviceEnrolment.signOut()
        isEnrolled = false
        DriveExportCenter.shared.reset()
    }
}

/// The switch between setup and the library.
///
/// Its own `View` rather than the contents of `WindowGroup` because `Enrolment` is observed by
/// being *read in a body*, and a `WindowGroup`'s trailing closure is not one.
private struct RootView: View {
    private let enrolment = Enrolment.shared

    var body: some View {
        #if DEBUG
        // Debug builds only: `-MurmurDriveDemo <screen>` shows the Drive screens against an
        // in-memory fake, with no server and no Google. See `DriveDemo`.
        if let screen = DriveDemo.requestedScreen {
            DriveDemoRoot(screen: screen)
        } else {
            enrolledOrSetup
        }
        #else
        enrolledOrSetup
        #endif
    }

    @ViewBuilder
    private var enrolledOrSetup: some View {
        if enrolment.isEnrolled {
            LibraryView()
        } else {
            EnrolmentView { enrolment.enrolled() }
        }
    }
}
