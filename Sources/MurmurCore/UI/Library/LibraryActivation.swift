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
/// Note what this does *not* decide: **when** to ask. The caller applies the policy when the
/// Library opens and whenever any Murmur window closes, so opening Settings on its own behaves
/// exactly as it did before the Library existed.
public enum LibraryActivation {
    public static func policy(
        forOpen open: Set<MurmurWindow>, showInDock: Bool = false
    ) -> ActivationPolicy {
        showInDock || !open.isEmpty ? .regular : .accessory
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
    /// minimised window comes back before anything new is shown, the Library first — it is the one
    /// window that gives Murmur a Dock icon, so it is what that icon most likely stands for. Only
    /// with nothing open at all does onboarding appear, which is what the click did before the
    /// Library existed. Without the middle case, minimising the Library and clicking the Dock to
    /// get it back drew onboarding on top of it.
    public static func windowToReopen(
        hasVisibleWindows: Bool, minimised: Set<MurmurWindow>
    ) -> MurmurWindow? {
        guard !hasVisibleWindows else { return nil }
        let preference: [MurmurWindow] = [.library, .settings, .onboarding]
        return preference.first(where: minimised.contains) ?? .onboarding
    }
}
