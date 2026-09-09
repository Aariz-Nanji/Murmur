import SwiftUI
import MurmurKit

@main
struct MurmurNotesApp: App {
    @State private var isEnrolled = DeviceEnrolment.isEnrolled

    var body: some Scene {
        WindowGroup {
            if isEnrolled {
                LibraryView()
            } else {
                EnrolmentView { isEnrolled = true }
            }
        }
    }
}
