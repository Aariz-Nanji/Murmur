import AppIntents
import SwiftUI
import WidgetKit

/// "Murmur" in Settings › Action Button › Controls, and in Control Center.
///
/// A button rather than a toggle: a toggle would have to know whether Murmur is recording, which
/// means shared state (an App Group) between the app and this extension. A button that runs
/// `ToggleRecordingIntent` needs none, and the Live Activity already says whether it is recording.
@available(iOS 18.0, *)
struct RecordingControl: ControlWidget {
    static let kind = "com.aariznanji.murmurnotes.control.record"

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: Self.kind) {
            ControlWidgetButton(action: ToggleRecordingIntent()) {
                Label("Record", systemImage: "record.circle")
            }
        }
        .displayName("Start or Stop Recording")
        .description("Starts a Murmur recording, or stops and saves the one in progress.")
    }
}
