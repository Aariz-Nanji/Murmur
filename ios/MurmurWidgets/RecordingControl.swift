import AppIntents
import SwiftUI
import WidgetKit

/// "Murmur" in Settings › Action Button › Controls, and in Control Center.
///
/// Runs `RecordOrMarkIntent`: a press starts a recording, and while one is recording it adds a
/// mark. **It never stops a recording** (DESIGN.md: nothing on a control or the Action Button
/// stops one), so a pocket press or a student reaching for a bookmark cannot end the lecture.
///
/// The tile says both things it can do — "Record or Mark" — rather than switching its label
/// with the recorder's state. A label that switched ("Record" → "Mark") would have to know
/// whether Murmur is recording, and this extension cannot: the app and the extension share no
/// storage (there is no App Group), and the old static "Record" label was exactly the lie this
/// fixes — tapping "Record" stopped the lecture. Both words are true in every state. When an App
/// Group exists, a `ControlValueProvider` can switch it; the intent need not change.
@available(iOS 18.0, *)
struct RecordingControl: ControlWidget {
    static let kind = "com.aariznanji.murmurnotes.control.record"

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: Self.kind) {
            ControlWidgetButton(action: RecordOrMarkIntent()) {
                Label("Record or Mark", systemImage: "record.circle")
            }
        }
        .displayName("Record or Mark")
        .description("Starts a Murmur recording. While one is recording, marks this moment. Never stops a recording.")
    }
}
