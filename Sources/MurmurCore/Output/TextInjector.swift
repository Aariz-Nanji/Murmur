import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import MurmurKit

/// Which app was focused when the user started talking.
///
/// Captured at **key-down**, not after transcription (FR-4). By the time a transcript exists
/// the user may have switched windows; knowing where they *started* is what lets Murmur notice
/// and log the difference instead of silently pasting into the wrong place.
public struct InjectionTarget: Equatable, Sendable {
    public let bundleIdentifier: String?
    public let localizedName: String?
    public let processIdentifier: pid_t

    public init(bundleIdentifier: String?, localizedName: String?, processIdentifier: pid_t) {
        self.bundleIdentifier = bundleIdentifier
        self.localizedName = localizedName
        self.processIdentifier = processIdentifier
    }

    /// Snapshot whatever is frontmost right now.
    @MainActor
    public static func current() -> InjectionTarget? {
        guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
        return InjectionTarget(
            bundleIdentifier: app.bundleIdentifier,
            localizedName: app.localizedName,
            processIdentifier: app.processIdentifier
        )
    }

    public var displayName: String {
        localizedName ?? bundleIdentifier ?? "the focused app"
    }
}

public enum InjectionStrategy: String, Codable, CaseIterable, Identifiable, Sendable {
    /// Put the text on the clipboard and synthesise ⌘V. Works essentially everywhere.
    case clipboard
    /// Write directly into the focused accessibility element. Cleaner (never touches the
    /// clipboard) but many apps — especially Electron ones — ignore it.
    case accessibility

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .clipboard: return "Clipboard (recommended)"
        case .accessibility: return "Accessibility (compatibility mode)"
        }
    }

    public var detail: String {
        switch self {
        case .clipboard:
            return "Copies the text, presses ⌘V for you, then puts your clipboard back. The only method that works reliably in Electron apps, web views and native controls alike."
        case .accessibility:
            return "Writes into the focused text field directly and never touches your clipboard. Some apps ignore it and nothing appears."
        }
    }
}

public enum InjectionError: LocalizedError, Equatable {
    case secureFieldRefused
    case accessibilityDenied
    case noFocusedElement
    case targetChanged(from: String, to: String)
    case eventCreationFailed

    public var errorDescription: String? {
        switch self {
        case .secureFieldRefused:
            return "That looks like a password field — Murmur won't type into it."
        case .accessibilityDenied:
            return "Murmur needs Accessibility permission to insert text."
        case .noFocusedElement:
            return "Couldn't find a text field to insert into."
        case .targetChanged(let from, let to):
            return "You started dictating in \(from) but \(to) is focused now."
        case .eventCreationFailed:
            return "Couldn't synthesise the paste keystroke."
        }
    }
}

/// The seam between "we have text" and "the text is in the user's document" (FR-4).
@MainActor
public protocol TextInjector {
    func insert(_ text: String, target: InjectionTarget?) async throws
}

/// Reads the accessibility tree to answer two questions: is this a password field, and where
/// should text go?
///
/// Everything here needs Accessibility permission; without it the API returns
/// `kAXErrorAPIDisabled` rather than failing loudly, so each call checks explicitly.
public enum AccessibilityInspector {

    /// The element the user is typing in, system-wide.
    public static func focusedElement() -> AXUIElement? {
        guard AXIsProcessTrusted() else { return nil }
        let systemWide = AXUIElementCreateSystemWide()
        var value: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(systemWide, kAXFocusedUIElementAttribute as CFString, &value)
        guard result == .success, let element = value else { return nil }
        // `value` is typed CFTypeRef because the AX API is untyped C; the attribute is
        // documented to return an AXUIElement.
        guard CFGetTypeID(element) == AXUIElementGetTypeID() else { return nil }
        return (element as! AXUIElement)
    }

    private static func stringAttribute(_ element: AXUIElement, _ attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
              let string = value as? String else { return nil }
        return string
    }

    /// True when the focused element is a password box.
    ///
    /// Murmur refuses to insert here, always (FR-4). Pasting a dictated password into a login
    /// form would also leave it sitting on the clipboard, which is worse than useless.
    public static func isSecureField(_ element: AXUIElement? = nil) -> Bool {
        guard let element = element ?? focusedElement() else { return false }
        if stringAttribute(element, kAXSubroleAttribute as String) == (kAXSecureTextFieldSubrole as String) {
            return true
        }
        // Some apps (and most web views) don't set the subrole but do describe themselves.
        if let description = stringAttribute(element, kAXRoleDescriptionAttribute as String)?.lowercased(),
           description.contains("secure") || description.contains("password") {
            return true
        }
        return false
    }
}

/// The default strategy: clipboard round-trip plus a synthetic ⌘V (FR-4).
///
/// ### Why not just "type" the text?
/// Synthesising one key event per character is slow (hundreds of events), mangles anything
/// non-ASCII, and drops characters in apps that debounce input. Pasting is one keystroke and
/// is what every comparable app does.
///
/// ### The cost, and how it's paid back
/// Pasting clobbers the user's clipboard, so we snapshot every representation of every item
/// first and put them back afterwards. The restore is deliberately *conditional*: if the user
/// copied something during the paste window, `changeCount` will have moved past our own write
/// and we leave their newer content alone.
@MainActor
public final class ClipboardInjector: TextInjector {

    /// How long to wait before restoring the clipboard. Slack and VS Code are both slow to
    /// read the pasteboard after receiving ⌘V; restoring too early makes the paste come out
    /// empty. Tunable in Settings (FR-7, Advanced).
    public var restoreDelay: TimeInterval = 0.15

    /// When true, refuse to insert if focus moved to a different app while transcribing.
    public var requireSameTarget = false

    private let pasteboard = NSPasteboard.general

    public init() {}

    public func insert(_ text: String, target: InjectionTarget?) async throws {
        guard !text.isEmpty else { return }
        guard AXIsProcessTrusted() else { throw InjectionError.accessibilityDenied }

        if AccessibilityInspector.isSecureField() {
            murmurLog(.error, Log.inject, "inject", "refused: focused element is a secure text field")
            throw InjectionError.secureFieldRefused
        }

        let current = InjectionTarget.current()
        if let target, let current, target.bundleIdentifier != current.bundleIdentifier {
            // FR-4: never steal focus back. Either insert where the user is now, or refuse.
            if requireSameTarget {
                throw InjectionError.targetChanged(from: target.displayName, to: current.displayName)
            }
            murmurLog(.info, Log.inject, "inject",
                      "focus moved from \(target.displayName) to \(current.displayName); inserting anyway")
        }

        let snapshot = PasteboardSnapshot(from: pasteboard)

        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        let changeCountAfterOurWrite = pasteboard.changeCount

        try postPasteKeystroke()

        murmurLog(.info, Log.inject, "inject",
                  "pasted \(text.count) characters into \(current?.displayName ?? "the focused app")")

        // Give the target app time to actually read the clipboard before we put it back.
        try? await Task.sleep(for: .seconds(restoreDelay))

        if pasteboard.changeCount == changeCountAfterOurWrite {
            snapshot.restore(to: pasteboard)
        } else {
            murmurLog(.info, Log.inject, "inject",
                      "clipboard changed during paste; leaving the newer contents alone")
        }
    }

    /// Synthesise ⌘V at the HID level so it reaches whatever has focus, exactly as if the user
    /// had pressed it.
    private func postPasteKeystroke() throws {
        let vKeyCode: CGKeyCode = 0x09 // kVK_ANSI_V

        guard let source = CGEventSource(stateID: .combinedSessionState),
              let keyDown = CGEvent(keyboardEventSource: source, virtualKey: vKeyCode, keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: source, virtualKey: vKeyCode, keyDown: false)
        else { throw InjectionError.eventCreationFailed }

        // Set the flags explicitly rather than inheriting: the user may still be holding a
        // modifier (toggle mode especially), and an unexpected ⇧⌘V or ⌥⌘V does something else
        // entirely in most apps.
        keyDown.flags = .maskCommand
        keyUp.flags = .maskCommand

        keyDown.post(tap: .cghidEventTap)
        keyUp.post(tap: .cghidEventTap)
    }
}

/// Every representation of everything that was on the clipboard.
///
/// Saving only the string would silently destroy a copied image, file, or rich text — a bug
/// users would notice long after the fact and never connect to their dictation app.
struct PasteboardSnapshot {
    private let items: [[NSPasteboard.PasteboardType: Data]]
    private let changeCount: Int

    init(from pasteboard: NSPasteboard) {
        changeCount = pasteboard.changeCount
        items = (pasteboard.pasteboardItems ?? []).map { item in
            var representations: [NSPasteboard.PasteboardType: Data] = [:]
            for type in item.types {
                if let data = item.data(forType: type) {
                    representations[type] = data
                }
            }
            return representations
        }
    }

    var isEmpty: Bool { items.isEmpty }

    func restore(to pasteboard: NSPasteboard) {
        pasteboard.clearContents()
        guard !items.isEmpty else { return }
        let restored = items.map { representations -> NSPasteboardItem in
            let item = NSPasteboardItem()
            for (type, data) in representations {
                item.setData(data, forType: type)
            }
            return item
        }
        pasteboard.writeObjects(restored)
    }
}
