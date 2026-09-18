import Foundation

/// Which of the library's six card tints a folder is drawn in.
///
/// A *slot*, not a colour. This type names the six tints and the seventh, absent case; it holds
/// no red, green or blue, and it never will. The values live in the phone's palette, where every
/// other colour in the app lives, because the user is promised themes later and a tint spelled
/// `#B4BFAE` in a cross-platform target is a second place a theme would have to reach. The split
/// also lets this file be tested at all: `MurmurKit` may not import SwiftUI or CoreGraphics —
/// see `Package.swift` — so a type carrying colours could not have lived here.
///
/// Seven cases and not six. `none` is unfiled, and it is deliberately not one of the tints: the
/// palette draws it as a raised neutral because "no folder" is an absence rather than a seventh
/// category, and a recording that happens to be unfiled must not look like it belongs to a
/// colour-coded group it is not in.
public enum FolderTint: String, CaseIterable, Sendable, Hashable {
    case sage
    case tan
    case clay
    case slate
    case moss
    case rose
    /// Unfiled. Never produced by `derived(from:)`; only by asking about a folder that is not there.
    case none

    /// The six a folder can actually be given, in a fixed order.
    ///
    /// Order is part of the contract, not an implementation detail: it is what the derivation
    /// indexes into, so reordering these cases re-colours every folder in the library. The pinned
    /// expectations in `FolderTintTests` are what makes that a test failure rather than a
    /// surprise on somebody's home screen.
    public static let assignable: [FolderTint] = [.sage, .tan, .clay, .slate, .moss, .rose]

    /// The tint a *server* named, or nil when that name is not one a folder may wear.
    ///
    /// The lenient half of the wire contract, and the leniency is deliberate in both directions.
    /// An unknown string — a seventh tint added to the backend's enum after this app shipped —
    /// answers nil rather than throwing, so one colour this build cannot draw costs a colour
    /// rather than the whole folder list. `"none"` answers nil too, and that is the more
    /// important case: `none` is the unfiled neutral, the database refuses it as a folder's
    /// colour, and honouring it would paint a real folder in a colour that means "no folder" and
    /// measures 1.57:1 against the ground.
    ///
    /// Nil means "derive it" at every call site, which is exactly what a null `tint` means.
    public static func assignableNamed(_ raw: String) -> FolderTint? {
        guard let tint = FolderTint(rawValue: raw), tint != .none else { return nil }
        return tint
    }

    /// The tint for a folder, or `none` for the unfiled slice.
    ///
    /// Keyed on the folder's **id** rather than its name, and the difference shows up the first
    /// time somebody renames "Week 3" to "Week 3 — Fluids": with the id, the cards keep the
    /// colour the user has learned; with the name, a whole term of lectures changes colour for a
    /// typo fix. The id is also what `Folder` calls its identity — two folders may legitimately
    /// share a name, and they should not be forced to share a colour.
    public static func forFolder(id: String?) -> FolderTint {
        guard let id, !id.isEmpty else { return .none }
        return derived(from: id)
    }

    /// One of the six, chosen from an arbitrary string.
    ///
    /// Total and deterministic: every string maps to a tint, the same one every time, on every
    /// launch and every device. Exposed separately from `forFolder(id:)` so the property that
    /// matters — a spread of colours over a realistic set of inputs — can be tested against
    /// names as well as ids, since names are the adversarial case. Ids are uuids and would make
    /// any hash look good.
    public static func derived(from identity: String) -> FolderTint {
        assignable[Int(stableHash(identity) % UInt64(assignable.count))]
    }

    /// FNV-1a, 64-bit, over the UTF-8 bytes.
    ///
    /// **Hand-rolled on purpose, and `String.hashValue` is the bug it avoids.** Swift seeds its
    /// hasher randomly per process, so `"Physics".hashValue` is a different number on every
    /// launch — a folder would be sage this morning and clay after the app was killed. That
    /// failure is invisible to a test that hashes the same string twice in one process, which is
    /// why `FolderTintTests` pins the actual outputs rather than only comparing two calls.
    ///
    /// FNV-1a over CRC or SipHash because the requirement is only "well spread and fixed
    /// forever", it is eight lines with no dependency, and nothing here is adversarial — a folder
    /// name is not attacker-controlled input to a hash table.
    private static func stableHash(_ string: String) -> UInt64 {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in string.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100_0000_01b3
        }
        return hash
    }
}
