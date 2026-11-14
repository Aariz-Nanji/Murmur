import Foundation

/// What a long-press on the app icon asked the app to do.
///
/// A value rather than a raw `UIApplicationShortcutItem`, because everything interesting about a
/// quick action — which folder it names, whether it is one this build understands, what filing it
/// implies — is decidable without UIKit, and UIKit is not in either test runner. The iOS side is
/// left with the two lines that read `type` and `userInfo` off the real item.
public enum RecordingIntent: Equatable, Sendable {

    /// Start recording, filed nowhere. The item that is in `Info.plist` rather than in the
    /// dynamic list — see `FolderShortcuts`.
    case recordNow

    /// Start recording and file it into this folder when it reaches the server.
    case recordInto(folderId: String)

    /// The reverse-DNS types these items carry on the home screen.
    ///
    /// Spelled out as constants rather than written at each call site because one of them also
    /// appears in `Info.plist`, where no compiler is checking it: a typo there produces a quick
    /// action that launches the app and does nothing, with no error anywhere.
    public static let recordNowType = "com.aariznanji.murmurnotes.record"
    public static let folderType = "com.aariznanji.murmurnotes.record.folder"

    /// The key the folder id rides under in the item's `userInfo`.
    public static let folderIdKey = "folderId"

    /// Read an intent back off a home-screen item, or nil if this build does not recognise it.
    ///
    /// Nil rather than a fallback to `.recordNow`, and that matters for one specific case: iOS
    /// keeps the dynamic items it was last given, including across an app *downgrade*. An item
    /// naming a folder this build knows nothing about must not quietly become "record into
    /// nothing" — the user tapped a folder, and starting an unfiled recording instead is the one
    /// outcome that looks like it worked and did not.
    public init?(shortcutType: String, userInfo: [String: String]) {
        switch shortcutType {
        case Self.recordNowType:
            self = .recordNow
        case Self.folderType:
            guard let id = userInfo[Self.folderIdKey], !id.isEmpty else { return nil }
            self = .recordInto(folderId: id)
        default:
            return nil
        }
    }

    /// Where a recording started this way ends up.
    ///
    /// `.unchanged` and never `.unfiled` for `recordNow`, because the two are different requests
    /// and only one of them is true here. A capture the server has just been told about is
    /// unfiled already; asking to unfile it says nothing and, if the filing were ever applied to
    /// an existing capture, would actively take it out of a folder it belongs in.
    public var filing: CaptureUpdate.Filing {
        switch self {
        case .recordNow: return .unchanged
        case .recordInto(let id): return .folder(id)
        }
    }
}

/// One folder, as it appears in the icon's long-press menu.
public struct FolderShortcut: Equatable, Sendable, Identifiable {
    public let folderId: String
    public let name: String

    public var id: String { folderId }

    public init(folderId: String, name: String) {
        self.folderId = folderId
        self.name = name
    }
}

/// Which of the user's folders get one of the very few slots on the home screen.
///
/// **iOS shows at most four quick actions**, and it does not scroll: a fifth is simply never
/// drawn. One of the four is "Record now", which is static in `Info.plist` so that a long-press
/// does something useful on a phone where the app has been installed and never opened — dynamic
/// items do not exist until the app has run once and set them. That leaves three for folders, and
/// static items are always listed before dynamic ones, so "Record now" also stays on top for
/// free.
///
/// **Which three is a guess, and it is worth saying what the guess is built on.** The server
/// offers two orderings and neither is the one that would actually be right:
///
///  * `captureCount` favours the folder with a term's worth of lectures in it — which is usually
///    the module that has *finished*. It also means a folder made five seconds ago for the
///    lecture about to start can never appear, which is precisely the moment this feature is for.
///  * `updatedAt` looks like recency and is not: the backend only touches it when a folder is
///    renamed, so a folder recorded into daily for a month still reads as untouched since the day
///    it was named.
///
/// So the ordering is driven by something only the phone knows — which folders this phone has
/// actually recorded into, most recent first — with `captureCount` as the tie-break for folders
/// it has no history for. A brand-new install therefore starts with the biggest folders, which is
/// a reasonable cold guess, and converges on the truth after a single recording.
public enum FolderShortcuts {

    /// Three, because iOS draws four items and `Info.plist` already spends one on "Record now".
    public static let limit = 3

    /// The folders to put on the home screen, in the order they should appear.
    ///
    /// `recentlyUsed` is the phone's own record of where recordings have been filed, newest
    /// first; ids naming folders that no longer exist are ignored rather than being an error,
    /// because a folder deleted on another device is an ordinary thing and not a reason to show
    /// nothing.
    public static func choose(
        from folders: [Folder], recentlyUsed: [String], limit: Int = FolderShortcuts.limit
    ) -> [FolderShortcut] {
        guard limit > 0 else { return [] }

        let byId = Dictionary(folders.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        var ordered: [Folder] = []
        var taken = Set<String>()
        for id in recentlyUsed {
            guard let folder = byId[id], taken.insert(id).inserted else { continue }
            ordered.append(folder)
        }

        // Everything with no local history, biggest first. `name` then `id` after that, so the
        // list is stable: two folders with the same count must not swap places between launches,
        // because the home-screen menu is muscle memory and a menu that reorders itself is worse
        // than a menu that is slightly wrong.
        let rest = folders
            .filter { !taken.contains($0.id) }
            .sorted {
                if $0.captureCount != $1.captureCount { return $0.captureCount > $1.captureCount }
                if $0.name != $1.name { return $0.name < $1.name }
                return $0.id < $1.id
            }

        return (ordered + rest).prefix(limit).map {
            FolderShortcut(folderId: $0.id, name: $0.name)
        }
    }
}
