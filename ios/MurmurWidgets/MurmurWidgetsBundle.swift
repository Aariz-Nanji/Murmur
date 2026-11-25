import SwiftUI
import WidgetKit

/// Murmur's widget extension. Today it carries exactly two things, both for the Action Button
/// feature: the recording Live Activity and (iOS 18+) the Start-or-Stop control.
///
/// Deliberately minimal and neutral. Design D's full Lock Screen treatment (folder swatch,
/// named mode) comes later and replaces the views in `RecordingLiveActivityWidget`; Mark is in.
@main
struct MurmurWidgetsBundle: WidgetBundle {
    var body: some Widget {
        RecordingLiveActivityWidget()
        if #available(iOS 18.0, *) {
            RecordingControl()
        }
    }
}
