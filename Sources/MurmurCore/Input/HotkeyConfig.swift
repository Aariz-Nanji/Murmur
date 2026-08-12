import AppKit
import CoreGraphics
import Foundation

/// Which key starts dictation (FR-1).
///
/// Modifier keys are the interesting case. macOS does not send `keyDown`/`keyUp` for modifiers —
/// it sends a single `flagsChanged` event whose *keycode* says which physical key moved and
/// whose *flags* say what is currently held. To tell a press from a release you check whether
/// that key's bit is still set in the new flags. Those per-side bits (left Command vs right
/// Command) are the "device dependent" masks below; they are not in `CGEventFlags` because
/// Apple never made them public API, but they have been stable since the NeXT days and are
/// declared in `IOKit/hidsystem/IOLLEvent.h`.
public enum HotkeyConfig: Codable, Equatable, Hashable, Sendable {
    case rightCommand
    case rightOption
    case fn
    /// A user-recorded combination, e.g. ⌃⌥D. Stored as a virtual keycode plus modifier flags.
    case custom(keyCode: UInt16, modifiers: UInt64)

    public static let `default` = HotkeyConfig.rightCommand

    /// The presets offered in Settings, in the order they appear.
    public static let presets: [HotkeyConfig] = [.rightCommand, .rightOption, .fn]

    // MARK: - Virtual keycodes (Carbon `kVK_*`, stable forever)

    public static let rightCommandKeyCode: UInt16 = 0x36  // kVK_RightCommand
    public static let rightOptionKeyCode: UInt16 = 0x3D   // kVK_RightOption
    public static let fnKeyCode: UInt16 = 0x3F            // kVK_Function
    public static let escapeKeyCode: UInt16 = 0x35        // kVK_Escape

    // MARK: - Device-dependent modifier bits (IOLLEvent.h)

    static let deviceRightCommand: UInt64 = 0x0000_0010   // NX_DEVICERCMDKEYMASK
    static let deviceRightOption: UInt64 = 0x0000_0040    // NX_DEVICERALTKEYMASK

    /// The physical key we watch for.
    public var keyCode: UInt16 {
        switch self {
        case .rightCommand: return Self.rightCommandKeyCode
        case .rightOption: return Self.rightOptionKeyCode
        case .fn: return Self.fnKeyCode
        case .custom(let keyCode, _): return keyCode
        }
    }

    /// True when this hotkey is a bare modifier, which means it arrives as `flagsChanged`
    /// rather than `keyDown`/`keyUp`.
    public var isModifier: Bool {
        switch self {
        case .rightCommand, .rightOption, .fn: return true
        case .custom(let keyCode, _): return Self.modifierKeyCodes.contains(keyCode)
        }
    }

    private static let modifierKeyCodes: Set<UInt16> = [
        0x36, 0x37, 0x38, 0x39, 0x3A, 0x3B, 0x3C, 0x3D, 0x3E, 0x3F,
    ]

    /// Given the flags carried by a `flagsChanged` event, is our key now held down?
    public func isHeld(in flags: CGEventFlags) -> Bool {
        let raw = flags.rawValue
        switch self {
        case .rightCommand:
            return raw & Self.deviceRightCommand != 0
        case .rightOption:
            return raw & Self.deviceRightOption != 0
        case .fn:
            return flags.contains(.maskSecondaryFn)
        case .custom(_, let modifiers):
            return modifiers != 0 && raw & modifiers == modifiers
        }
    }

    /// For non-modifier custom combos: do the event's flags match what the user recorded?
    public func modifiersMatch(_ flags: CGEventFlags) -> Bool {
        guard case .custom(_, let modifiers) = self else { return true }
        let relevant: UInt64 = CGEventFlags.maskCommand.rawValue
            | CGEventFlags.maskAlternate.rawValue
            | CGEventFlags.maskControl.rawValue
            | CGEventFlags.maskShift.rawValue
        return (flags.rawValue & relevant) == (modifiers & relevant)
    }

    // MARK: - Display

    public var displayName: String {
        switch self {
        case .rightCommand: return "Right ⌘"
        case .rightOption: return "Right ⌥"
        case .fn: return "Fn / 🌐"
        case .custom(let keyCode, let modifiers):
            return Self.describe(keyCode: keyCode, modifiers: modifiers)
        }
    }

    public var subtitle: String {
        switch self {
        case .rightCommand: return "The default. Rarely used on its own, so it seldom collides."
        case .rightOption: return "A good fallback if something else has claimed Right Command."
        case .fn:
            return "Convenient, but macOS treats Fn specially and some keyboards never report it."
        case .custom: return "A combination you recorded."
        }
    }

    static func describe(keyCode: UInt16, modifiers: UInt64) -> String {
        var result = ""
        if modifiers & CGEventFlags.maskControl.rawValue != 0 { result += "⌃" }
        if modifiers & CGEventFlags.maskAlternate.rawValue != 0 { result += "⌥" }
        if modifiers & CGEventFlags.maskShift.rawValue != 0 { result += "⇧" }
        if modifiers & CGEventFlags.maskCommand.rawValue != 0 { result += "⌘" }
        result += KeyCodeNames.name(for: keyCode)
        return result
    }
}

/// Human-readable names for the virtual keycodes we might display.
///
/// Deliberately a lookup table rather than a `UCKeyTranslate` round-trip: this is only ever
/// used for labels, and the Carbon translation API needs a keyboard layout reference that adds
/// failure modes we don't need in a settings screen.
enum KeyCodeNames {
    static func name(for keyCode: UInt16) -> String {
        if let named = table[keyCode] { return named }
        return "Key \(keyCode)"
    }

    private static let table: [UInt16: String] = [
        0x00: "A", 0x01: "S", 0x02: "D", 0x03: "F", 0x04: "H", 0x05: "G", 0x06: "Z",
        0x07: "X", 0x08: "C", 0x09: "V", 0x0B: "B", 0x0C: "Q", 0x0D: "W", 0x0E: "E",
        0x0F: "R", 0x10: "Y", 0x11: "T", 0x12: "1", 0x13: "2", 0x14: "3", 0x15: "4",
        0x16: "6", 0x17: "5", 0x18: "=", 0x19: "9", 0x1A: "7", 0x1B: "-", 0x1C: "8",
        0x1D: "0", 0x1E: "]", 0x1F: "O", 0x20: "U", 0x21: "[", 0x22: "I", 0x23: "P",
        0x25: "L", 0x26: "J", 0x27: "'", 0x28: "K", 0x29: ";", 0x2A: "\\", 0x2B: ",",
        0x2C: "/", 0x2D: "N", 0x2E: "M", 0x2F: ".", 0x32: "`",
        0x24: "↩", 0x30: "⇥", 0x31: "Space", 0x33: "⌫", 0x35: "⎋",
        0x36: "Right ⌘", 0x37: "⌘", 0x38: "⇧", 0x39: "⇪", 0x3A: "⌥", 0x3B: "⌃",
        0x3C: "Right ⇧", 0x3D: "Right ⌥", 0x3E: "Right ⌃", 0x3F: "Fn",
        0x60: "F5", 0x61: "F6", 0x62: "F7", 0x63: "F3", 0x64: "F8", 0x65: "F9",
        0x67: "F11", 0x69: "F13", 0x6B: "F14", 0x6D: "F10", 0x6F: "F12", 0x71: "F15",
        0x73: "Home", 0x74: "Page Up", 0x75: "⌦", 0x76: "F4", 0x77: "End", 0x78: "F2",
        0x79: "Page Down", 0x7A: "F1", 0x7B: "←", 0x7C: "→", 0x7D: "↓", 0x7E: "↑",
    ]
}
