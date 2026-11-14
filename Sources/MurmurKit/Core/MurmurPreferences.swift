import Foundation

/// The few things the phone remembers about how the user likes to record.
///
/// `UserDefaults` and not the Keychain, and the line between them is not a matter of taste. The
/// device key is a bearer credential — anyone holding it can read every lecture — and lives in
/// `KeychainStore` for that reason. What is here is a boolean about a text field and a list of
/// folder ids the user has already seen on their own home screen: nothing that is worth anything
/// to someone who has the backup file, and nothing that should survive a reinstall.
///
/// Static functions over a `UserDefaults` passed in, rather than an object holding one. Two
/// reasons, both about the tests: a type with a stored `UserDefaults` has to answer the Swift 6
/// question of what isolation it lives on, and every answer is wrong for something (views read it
/// on the main actor, the shortcut publisher reads it from a task); and a test that can hand in
/// its own suite cannot pollute the machine running it, which matters because both runners here
/// are plain macOS binaries sharing one defaults domain.
public enum MurmurPreferences {

    // MARK: - Asking for a name before recording

    /// Namespaced, because `UserDefaults.standard` is one flat dictionary shared with anything
    /// Apple decides to put in it.
    public static let asksForNameKey = "murmur.asksForNameBeforeRecording"

    /// **Off**, and the default is a decision rather than an oversight.
    ///
    /// Tapping Record and being recording is the app's one reflex, and it is the reflex a user
    /// has already built. Shipping an update that puts a text field in front of it — on the
    /// morning of a lecture, with no warning — changes the gesture out from under them, and the
    /// first time they find out is the time it costs them the opening sentence. That the field
    /// does not actually delay the microphone (see `LibraryView.startRecording`) makes the change
    /// safe, not invisible: a sheet appearing where none used to is still a surprise, and a
    /// surprise during a lecture is the expensive kind.
    ///
    /// Off also means the setting is discovered by someone who went looking for it, which is the
    /// person it is for. The cost is one tap, once.
    public static func asksForNameBeforeRecording(in defaults: UserDefaults) -> Bool {
        // `bool(forKey:)` answers false for an absent key, which happens to be the default we
        // want. Written through `object(forKey:)` anyway so that changing the default later is a
        // one-line change here rather than a hunt for every place that assumed false.
        guard let stored = defaults.object(forKey: asksForNameKey) as? Bool else { return false }
        return stored
    }

    public static func setAsksForNameBeforeRecording(_ asks: Bool, in defaults: UserDefaults) {
        defaults.set(asks, forKey: asksForNameKey)
    }

    // MARK: - Which folders this phone actually records into

    public static let recentFolderIdsKey = "murmur.recentFolderIds"

    /// Six, against three slots on the home screen.
    ///
    /// Deliberately longer than the menu it feeds. The list is filtered against the folders the
    /// server still has, so a history of exactly three that includes two deleted folders would
    /// leave the menu half-empty and fall back to `captureCount` — which is the guess this list
    /// exists to replace. Keeping a little more history than is drawn means the menu survives
    /// some tidying up.
    public static let recentFolderLimit = 6

    /// The folders this phone has recorded into, most recent first.
    public static func recentFolderIds(in defaults: UserDefaults) -> [String] {
        // `stringArray(forKey:)` returns nil rather than throwing if something else wrote a
        // different type here, which is the behaviour wanted: a corrupt preference degrades the
        // home-screen menu to its cold-start ordering and breaks nothing.
        defaults.stringArray(forKey: recentFolderIdsKey) ?? []
    }

    /// Remember that a recording was just filed into this folder.
    public static func noteFolderUsed(_ folderId: String, in defaults: UserDefaults) {
        defaults.set(
            promoting(folderId, in: recentFolderIds(in: defaults)), forKey: recentFolderIdsKey
        )
    }

    /// The list with one id moved to the front, kept to `limit`.
    ///
    /// Pure, and separate from the storage, because this is the only part with any behaviour in
    /// it: re-recording into the folder already at the front must not put it there twice, and a
    /// list that grew without bound would make every launch read a longer array to draw the same
    /// three items.
    public static func promoting(
        _ folderId: String, in list: [String], limit: Int = MurmurPreferences.recentFolderLimit
    ) -> [String] {
        guard limit > 0 else { return [] }
        return Array(([folderId] + list.filter { $0 != folderId }).prefix(limit))
    }
}
