/// One of Murmur's windows.
///
/// Named rather than counted, because the rule below is asked about a *set* and a count cannot say
/// which window is closing — and `WindowPresenter` has to exclude the one that is about to close,
/// since a window still reports itself visible inside `windowWillClose`.
public enum MurmurWindow: String, CaseIterable, Sendable, Hashable {
    case library
    case settings
    case onboarding
}

/// Anything Murmur can put on screen, for the Dock rule.
///
/// The panels are named so the rule can say out loud that they do not count. The recording HUD
/// and the meeting offer are `.nonactivatingPanel`s that float over whatever the user is working
/// in; a Dock icon appearing every time someone holds the dictation key would be a bug, and so
/// would ⌘-Tab offering a HUD that cannot take focus.
public enum MurmurSurface: Hashable, Sendable {
    /// A normal, titled window: onboarding, the Library or Settings.
    case window(MurmurWindow)
    /// The floating "listening" HUD shown while dictating.
    case recordingHUD
    /// The "record this class?" offer shown when a meeting app starts.
    case meetingOffer

    /// Whether this surface, open, earns Murmur a Dock icon. Normal windows do; panels never do.
    public var countsForDock: Bool {
        if case .window = self { return true }
        return false
    }
}

/// Whether Murmur has a Dock icon and a place in Cmd-Tab.
///
/// Murmur's own two cases rather than `NSApplication.ActivationPolicy`, so that the decision is a
/// value a test can read and this file needs no AppKit. `WindowPresenter` does the mapping.
public enum ActivationPolicy: Equatable, Sendable {
    /// Dock icon, Cmd-Tab, a real App menu.
    case regular
    /// Menu bar only — FR-6's normal state.
    case accessory
}

/// When Murmur is an accessory app and when it is a regular one.
///
/// **Accessory only when no Murmur window is open.** Not "the Library closed, go back to
/// accessory": Settings and onboarding can be open at the same time, and dropping to `.accessory`
/// underneath them takes their Dock presence — and their place in Cmd-Tab — away mid-use.
///
/// A pure function over the set of open windows, and in its own file, because it is the one piece
/// of this feature that can **strand a Dock icon** and the one piece that is cheap to test. Both
/// halves of that matter: a stranded icon is a menu-bar app that looks like it is still running
/// something, and it is invisible to anyone who does not go looking for it.
///
/// **`showInDock` is a floor, not a competing authority.** The user's "Show in Dock" setting and
/// the open windows both bear on the same state, so this is the single rule that combines them:
/// regular if the setting is on or any window is open. `AppState.applyActivationPolicy` is the only
/// caller that touches `NSApp`; `WindowPresenter` only supplies the open set.
///
/// Note what this does *not* decide: **when** to ask. `WindowPresenter` applies the policy as
/// *any* window opens (onboarding, Library or Settings) and as any closes; `AppState.start` at
/// launch; the Settings toggle when flipped. The panels never ask.
public enum LibraryActivation {
    /// The rule: `.regular` if "Show Murmur in the Dock" is on or any normal window is open;
    /// `.accessory` otherwise. Panels (`MurmurSurface.countsForDock == false`) are ignored.
    public static func policy(
        forOnScreen surfaces: Set<MurmurSurface>, showInDock: Bool = false
    ) -> ActivationPolicy {
        showInDock || surfaces.contains(where: \.countsForDock) ? .regular : .accessory
    }

    /// The same rule over the normal windows alone, which is all `WindowPresenter` tracks.
    public static func policy(
        forOpen open: Set<MurmurWindow>, showInDock: Bool = false
    ) -> ActivationPolicy {
        policy(forOnScreen: Set(open.map(MurmurSurface.window)), showInDock: showInDock)
    }

    /// The pure part: which windows count as open. **`opening` is load-bearing** — `show()` applies
    /// the policy before the window is on screen, so it is not yet visible and would otherwise be
    /// missing from the set, leaving the app `.accessory` with the Library up.
    ///
    /// **`minimised` counts as open.** A miniaturised window reports `isVisible == false`, but it
    /// is in the Dock waiting to come back; dropping it means closing Settings while the Library is
    /// minimised takes the app to `.accessory` and strands the Library without a Dock tile.
    public static func openSet(
        visible: Set<MurmurWindow>, minimised: Set<MurmurWindow>,
        closing: MurmurWindow?, opening: MurmurWindow?
    ) -> Set<MurmurWindow> {
        var open = visible.union(minimised)
        if let opening { open.insert(opening) }
        if let closing { open.remove(closing) }
        return open
    }

    /// Which window a Dock or Launchpad click should bring up, or nil to leave things alone.
    ///
    /// Nil when something is already on screen: the click is an ordinary activation. Otherwise a
    /// minimised window comes back before anything new is shown, the Library first — it is what
    /// the icon most likely stands for. With nothing open at all the click opens the Library, the
    /// app's main window; onboarding instead only while it has not been finished, since the
    /// Library has nothing to show a Mac that is not set up. Without the middle case, minimising
    /// the Library and clicking the Dock to get it back drew a second window on top of it.
    public static func windowToReopen(
        hasVisibleWindows: Bool, minimised: Set<MurmurWindow>, hasCompletedOnboarding: Bool = true
    ) -> MurmurWindow? {
        guard !hasVisibleWindows else { return nil }
        let preference: [MurmurWindow] = [.library, .settings, .onboarding]
        return preference.first(where: minimised.contains)
            ?? (hasCompletedOnboarding ? .library : .onboarding)
    }
}
