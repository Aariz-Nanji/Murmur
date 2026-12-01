import MurmurKit
import SwiftUI
import UIKit

/// Everything UIKit knows about the icon's long-press menu, and nothing else.
///
/// Deliberately thin. Which folders appear, in what order, and what a tapped item means are all
/// decided in `FolderShortcuts` and `RecordingIntent`, which live in MurmurKit because the iOS
/// app target is in neither test runner and MurmurKit is in both. What is left here is the part
/// that genuinely needs `UIApplication`: turning three values into three `UIApplicationShortcutItem`s
/// and reading one back.
enum QuickActions {

    /// Put the user's folders on the home screen.
    ///
    /// **Dynamic, not static.** `Info.plist` can only carry items that are the same for every
    /// user for ever, and these are folders the user made this morning and may delete this
    /// afternoon. The one item that *is* static is "Record now" — see `Info.plist` — because a
    /// dynamic list does not exist until the app has been launched once, and a long-press on a
    /// freshly installed icon showing nothing at all is worse than one showing the obvious thing.
    /// Static items are always drawn before dynamic ones, so that also keeps Record on top
    /// without this having to think about it.
    ///
    /// Called every time the folder list is re-read and every time a recording is filed, which is
    /// every occasion on which the answer can have changed. Assigning the same items again is
    /// harmless.
    @MainActor
    static func publish(folders: [Folder], defaults: UserDefaults = .standard) {
        let chosen = FolderShortcuts.choose(
            from: folders, recentlyUsed: MurmurPreferences.recentFolderIds(in: defaults)
        )
        UIApplication.shared.shortcutItems = chosen.map { shortcut in
            UIApplicationShortcutItem(
                type: RecordingIntent.folderType,
                localizedTitle: shortcut.name,
                // "Record into" rather than repeating the folder's name, because the title above
                // is already the folder and the subtitle is the only room there is to say what
                // tapping it does. A menu of bare folder names reads like navigation.
                localizedSubtitle: "Record into this folder",
                icon: UIApplicationShortcutIcon(systemImageName: "folder"),
                userInfo: [RecordingIntent.folderIdKey: shortcut.folderId as NSSecureCoding]
            )
        }
    }

    /// What a tapped item is asking for, or nil if this build cannot read it.
    ///
    /// `userInfo` is `[String: NSSecureCoding]`, which is as close to untyped as makes no
    /// difference — the values are whatever was put there, by a build that may no longer be the
    /// one running. Narrowed to strings here so the decision about what to do with an
    /// unrecognisable item is made once, in a type that can be tested.
    static func intent(from item: UIApplicationShortcutItem) -> RecordingIntent? {
        var info: [String: String] = [:]
        for (key, value) in item.userInfo ?? [:] {
            if let text = value as? String { info[key] = text }
        }
        return RecordingIntent(shortcutType: item.type, userInfo: info)
    }
}

/// A quick action that has arrived, waiting for a screen able to act on it.
///
/// A letterbox rather than a callback, because the two halves happen at different times and
/// neither can wait for the other. The delegate below learns about the tap during launch, well
/// before any SwiftUI view exists — on a cold start the library has not been created, and on a
/// phone that has never been enrolled it may not be created for another minute. Handing the
/// intent to a view directly would mean either dropping it or blocking the launch on a view
/// being ready.
///
/// Holds at most one, and that is the whole idempotency story. Both the app delegate and the
/// scene delegate are wired up (see below for why), so the same tap can be delivered twice; the
/// second delivery overwrites an identical value, and `take()` empties the box, so a double
/// delivery starts one recording rather than two.
@MainActor
@Observable
final class ShortcutInbox {

    static let shared = ShortcutInbox()

    private(set) var pending: RecordingIntent?

    func offer(_ intent: RecordingIntent) {
        pending = intent
    }

    /// Read it and clear it. Never returns the same tap twice.
    func take() -> RecordingIntent? {
        defer { pending = nil }
        return pending
    }

    /// Drop whatever is waiting without acting on it — for a screen that cannot honour it, such
    /// as one already recording. Dropping is right rather than queueing: the user tapped "record
    /// into Physics" some seconds ago, and starting that recording after the current one ends is
    /// not what they asked for.
    func discard() {
        pending = nil
    }
}

/// Why there is an app delegate *and* a scene delegate, when one would look like enough.
///
/// Quick actions arrive by two completely different routes depending on whether the app was
/// running, and handling only one of them is the standard way to ship this feature half-working:
///
///  * **Cold** — the app was not running. The tapped item comes in with the scene's connection,
///    as `UIScene.ConnectionOptions.shortcutItem`. It is *not* handed to the view hierarchy and
///    there is nothing to receive it later; miss it here and the app simply opens to the library
///    with no explanation.
///  * **Warm** — the app was in the background. Nothing is connecting, so nothing carries
///    connection options; the tap arrives as a separate call, `performActionFor`.
///
/// And why a scene delegate at all, under SwiftUI's lifecycle: `UIApplicationDelegate`'s own
/// `application(_:performActionFor:completionHandler:)` documents that it is not called when the
/// app has a scene delegate, and a SwiftUI `App` always has one. The warm path therefore has to
/// be `UIWindowSceneDelegate.windowScene(_:performActionFor:completionHandler:)`, which only
/// exists if a delegate class is named during scene configuration — which is the one thing an
/// app delegate is still needed for here.
///
/// The app-delegate launch-options read below is kept as well, even though a scene-based app
/// does not populate it. It costs one line, it is the correct answer for a non-scene launch, and
/// the inbox makes a duplicate delivery a no-op.
final class MurmurAppDelegate: NSObject, UIApplicationDelegate {

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        // Here rather than in `MurmurNotesApp.init()`, and the difference is ordering: `UIAppFonts`
        // are registered by UIKit as part of application startup, and the `App` struct is
        // initialised before that has necessarily happened. Audited too early, every face reports
        // missing and the warning is noise that trains the next person to ignore it. By this
        // callback registration is done, so a complaint here is a real one. See `MurmurFonts`.
        MurmurFonts.audit()

        // Before launch finishes, as `BGTaskScheduler` requires for the resume task. Also settles
        // the Data Protection class of everything a locked transcription pass touches.
        BackgroundTranscription.shared.registerAtLaunch()

        if let item = launchOptions?[.shortcutItem] as? UIApplicationShortcutItem,
           let intent = QuickActions.intent(from: item) {
            ShortcutInbox.shared.offer(intent)
        }
        return true
    }

    func application(
        _ application: UIApplication,
        configurationForConnecting connectingSceneSession: UISceneSession,
        options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(
            name: nil, sessionRole: connectingSceneSession.role
        )
        // The only reason this method is implemented. Naming a delegate class is what makes the
        // two scene callbacks below reachable; without it neither is ever called and the whole
        // feature is a menu that opens the app and does nothing.
        configuration.delegateClass = MurmurSceneDelegate.self
        return configuration
    }
}

/// The two scene callbacks that actually carry a tapped quick action.
///
/// Note what this deliberately does *not* do: it never creates a window. SwiftUI's `WindowGroup`
/// owns the window, and a `scene(_:willConnectTo:)` that built one here would replace the app's
/// entire UI with an empty view. This is a listener sitting alongside SwiftUI's own scene
/// handling, not a replacement for it.
final class MurmurSceneDelegate: UIResponder, UIWindowSceneDelegate {

    /// Cold launch. The app was not running; the tap is in the connection options.
    func scene(
        _ scene: UIScene,
        willConnectTo session: UISceneSession,
        options connectionOptions: UIScene.ConnectionOptions
    ) {
        guard let item = connectionOptions.shortcutItem,
              let intent = QuickActions.intent(from: item) else { return }
        ShortcutInbox.shared.offer(intent)
    }

    /// Warm launch. The app was in the background, so nothing connected and nothing carried
    /// connection options.
    func windowScene(
        _ windowScene: UIWindowScene,
        performActionFor shortcutItem: UIApplicationShortcutItem,
        completionHandler: @escaping (Bool) -> Void
    ) {
        guard let intent = QuickActions.intent(from: shortcutItem) else {
            // False, not true. The system uses this to decide whether the action was honoured,
            // and an item this build cannot read was not.
            completionHandler(false)
            return
        }
        ShortcutInbox.shared.offer(intent)
        completionHandler(true)
    }
}
