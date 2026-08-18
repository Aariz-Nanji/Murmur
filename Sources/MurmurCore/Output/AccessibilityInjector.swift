import AppKit
import ApplicationServices
import Foundation
import MurmurKit

/// The "compatibility mode" alternative to pasting (FR-4).
///
/// Instead of touching the clipboard, this writes the text straight into the focused
/// accessibility element by replacing its selected text — which, when there is no selection,
/// means "insert at the caret".
///
/// It is not the default because support is uneven: AppKit and UIKit-style controls handle it
/// well, but Electron apps (Slack, VS Code, Discord) and many web views either ignore
/// `AXSelectedText` or apply it to the wrong element. The clipboard strategy is boring and
/// works everywhere; this exists for people who genuinely cannot tolerate clipboard churn.
@MainActor
public final class AccessibilityInjector: TextInjector {

    public init() {}

    public func insert(_ text: String, target: InjectionTarget?) async throws {
        guard !text.isEmpty else { return }
        guard AXIsProcessTrusted() else { throw InjectionError.accessibilityDenied }

        guard let element = AccessibilityInspector.focusedElement() else {
            throw InjectionError.noFocusedElement
        }

        if AccessibilityInspector.isSecureField(element) {
            murmurLog(.error, Log.inject, "inject", "refused: focused element is a secure text field")
            throw InjectionError.secureFieldRefused
        }

        // Replacing the selection is the correct primitive: with an empty selection it inserts
        // at the caret, and with text selected it overwrites, which is what a user expects.
        let status = AXUIElementSetAttributeValue(
            element,
            kAXSelectedTextAttribute as CFString,
            text as CFTypeRef
        )

        if status == .success {
            murmurLog(.info, Log.inject, "inject", "inserted \(text.count) characters via accessibility")
            return
        }

        murmurLog(.error, Log.inject, "inject",
                  "AXSelectedText failed (\(status.rawValue)); falling back to appending AXValue")

        // Fallback: some elements refuse AXSelectedText but accept a whole-value write. This
        // appends rather than inserting at the caret, which is imperfect but better than
        // silently doing nothing.
        var existing: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &existing) == .success,
              let current = existing as? String else {
            throw InjectionError.noFocusedElement
        }

        let combined = current.isEmpty ? text : current + text
        let valueStatus = AXUIElementSetAttributeValue(
            element,
            kAXValueAttribute as CFString,
            combined as CFTypeRef
        )
        guard valueStatus == .success else {
            throw InjectionError.noFocusedElement
        }
        murmurLog(.info, Log.inject, "inject", "inserted via AXValue fallback")
    }
}
