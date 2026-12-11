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
                // A pass left paused (or a recording never transcribed because the app was killed)
                // gets a background processing window, so it can finish without the app reopening.
                Task { await BackgroundTranscription.shared.scheduleResumeIfNeeded() }
            default:
                break
            }
        }
    }
}

/// Keeps the edge swipe back on screens that draw their own D back control.
///
/// The library, search and the note screen hide the system bar and draw a 52pt rounded-square
/// back button instead (Design D). UIKit ties the interactive pop gesture's delegate to the bar,
/// so hiding it also took away swipe-to-go-back — the gesture an iPhone user reaches for first.
/// Re-delegating it here gives it back, and only when there is something to go back to.
extension UINavigationController: @retroactive UIGestureRecognizerDelegate {
    override open func viewDidLoad() {
        super.viewDidLoad()
        interactivePopGestureRecognizer?.delegate = self
    }

    public func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        viewControllers.count > 1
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
        CaptureMutations.shared.accountChanged()
    }

    func signOut() {
        DeviceEnrolment.signOut()
        isEnrolled = false
        DriveExportCenter.shared.reset()
        // Before any screen of the next enrolment exists: requests still in flight for this one
        // can no longer post, and no cache may serve what it holds. See `CaptureMutations`.
        CaptureMutations.shared.accountChanged()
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
