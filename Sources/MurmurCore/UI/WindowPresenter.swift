import AppKit
import MurmurKit
import SwiftUI

/// Opens Murmur's windows.
///
/// Murmur is an accessory app (`LSUIElement`), and accessory apps cannot reliably open SwiftUI
/// scenes: `SettingsLink` and `openWindow` both depend on the app being activatable in ways an
/// agent process isn't. The symptom is a menu item that appears to do nothing at all.
///
/// Owning the `NSWindow` directly sidesteps that entirely — one code path that works from a
/// menu item, from first launch, and from a Dock or Finder re-open.
///
/// `NSObject` and `NSWindowDelegate`: the app has to know when a window opens or closes, because
/// that is when it decides whether it deserves a Dock icon (`LibraryActivation`).
@MainActor
public final class WindowPresenter: NSObject, NSWindowDelegate {

    public static let onboarding = WindowPresenter(
        title: "Welcome to Murmur",
        size: CGSize(width: 620, height: 560),
        identity: .onboarding
    ) { OnboardingView(state: AppState.shared) }

    public static let settings = WindowPresenter(
        title: "Murmur Settings",
        size: CGSize(width: 760, height: 640),
        identity: .settings
    ) { SettingsView(state: AppState.shared) }

    /// The Library window's model, for the life of the process.
    ///
    /// One instance and not one per open, because the window itself is one instance: the presenter
    /// keeps the `NSWindow` alive (`isReleasedWhenClosed = false`), so reopening shows the same
    /// view over the same model, with its selection and its column widths where they were left.
    /// Its reader closure is asked per call, so enrolling or signing out takes effect without this
    /// being rebuilt.
    private static let libraryModel = LibraryModel(reader: { AppState.shared.libraryReader })

    /// The three-pane window for reading lectures on this Mac.
    public static let library = WindowPresenter(
        title: "Lectures",
        // The drawn size. Resizable, and `autosaveName` means this is only ever the first-run
        // size.
        // Design D's Library is 1280 × 800.
        size: CGSize(width: 1280, height: 800),
        identity: .library,
        isResizable: true,
        // Narrow enough for half-screen study beside a browser or PDF on a 13"/14" MacBook:
        // below `LibraryPaneLayout.cardColumnAutoCollapseWidth` the card column collapses
        // automatically so the reading pane keeps its room.
        minSize: LibraryPaneLayout.minimumSize,
        autosaveName: "MurmurLibraryWindow",
        // Not pinned light any more: Design D is dark only, and `LibraryWindow` pins its own
        // window to Dark Aqua (`DarkWindowAppearance`), as onboarding does.
        onShow: {
            // Fetch on open — every open, which a `.task` on the view could not do: the view stays
            // mounted while the window is hidden, so its `task` would run once per launch.
            // No disk cache in v1; this is one well-understood round trip rather than a cache that
            // can disagree with the server.
            PastelFont.auditOnce()
            Task {
                let model = WindowPresenter.libraryModel
                await model.load()
                // `load()` refreshes the two lists and leaves the open lecture alone, and the model
                // outlives the window — so without this a reopened window draws the note it was
                // closed on, and a Regenerate that finished meanwhile stays invisible until the
                // lecture is clicked again. `refreshOpenLecture()` keeps the transcript toggle
                // and the regeneration note.
                await model.refreshOpenLecture()
            }
        }
    ) { LibraryWindow(model: WindowPresenter.libraryModel) }

    /// The Library, opened on one lecture: a recent card in the menu-bar popover.
    public static func showLibrary(selecting captureId: String) {
        library.show()
        Task { await open(captureId: captureId, in: libraryModel) }
    }

    /// Counts `open(captureId:in:)` calls, so one that was waiting when a later one arrived
    /// knows it is no longer the latest.
    private static var libraryOpenRequests = 0

    /// Selects `captureId` in `model`, under All lectures unless the folder on screen already
    /// lists it: a lecture drawn under a folder it is not in would be the window lying.
    ///
    /// **The lecture is selected before the All lectures list comes back, not after.** Awaiting
    /// `select(.all)` first, as this did, put the list request between the click and the note: a
    /// slow list delayed the note by as long, and when it finally answered this selected its
    /// lecture over whatever had been chosen in the meantime, a later card or a click in the
    /// window. So the folder switch runs in its own task and this waits only for the part of it
    /// that runs before the request goes out (`select(_:)` changes the folder and closes the open
    /// lecture before its first suspension), then selects. From there the model's own arrival
    /// check decides between lectures, and a later selection wins as it does for clicks.
    static func open(captureId: String, in model: LibraryModel) async {
        libraryOpenRequests += 1
        let request = libraryOpenRequests

        let listed: Bool
        if case .loaded(let captures) = model.captures {
            listed = captures.contains { $0.id == captureId }
        } else {
            listed = false
        }
        let shown = model.selection
        guard !listed, shown != .all else {
            await model.select(captureId: captureId)
            return
        }

        let folderSwitch = Task { @MainActor in await model.select(.all) }
        // Ends when the switch has happened, or when anything else has moved the window on.
        while model.selection == shown, request == libraryOpenRequests {
            await Task.yield()
        }
        // A later request owns the selection now, or the user picked another folder: not ours.
        guard request == libraryOpenRequests, model.selection == .all else { return }
        await model.select(captureId: captureId)
        await folderSwitch.value
    }

    private let title: String
    private let size: CGSize
    /// Which window this is, for the activation rule — which has to be able to exclude the one
    /// that is closing.
    private let identity: MurmurWindow
    private let isResizable: Bool
    private let minSize: CGSize?
    private let autosaveName: String?
    /// Whether the window is drawn in the light appearance whatever the system's is.
    ///
    /// True only for the Library, which is light-surface only in v1 (the spec's "Dark mode: not
    /// building"): every pane is drawn in fixed light-palette inks on fixed paper. Left to follow
    /// the system, Dark Mode turns the sidebar's vibrant material, the toolbar buttons, the
    /// spinners and the list selection dark while the text on them stays `inkDark` — dark on dark.
    /// Pinned on the `NSWindow` rather than per view, because the material and the titlebar
    /// toolbar are AppKit's and take their appearance from the window, not from SwiftUI's
    /// environment; SwiftUI's `colorScheme` follows the window's appearance in turn.
    private let pinsLightAppearance: Bool
    private let onShow: (@MainActor () -> Void)?
    private let content: @MainActor () -> AnyView
    private var window: NSWindow?

    private init<Content: View>(
        title: String,
        size: CGSize,
        identity: MurmurWindow,
        isResizable: Bool = false,
        minSize: CGSize? = nil,
        autosaveName: String? = nil,
        pinsLightAppearance: Bool = false,
        onShow: (@MainActor () -> Void)? = nil,
        @ViewBuilder content: @escaping @MainActor () -> Content
    ) {
        self.title = title
        self.size = size
        self.identity = identity
        self.isResizable = isResizable
        self.minSize = minSize
        self.autosaveName = autosaveName
        self.pinsLightAppearance = pinsLightAppearance
        self.onShow = onShow
        self.content = { AnyView(content()) }
        super.init()
    }

    public func show() {
        // Every normal window gives Murmur a Dock icon and a place in ⌘-Tab while it is open —
        // onboarding and Settings as much as the Library (journeys J2: "the Dock icon goes unless
        // Settings or onboarding is open"). Before the window appears, not after: switching
        // activation policy with a window already on screen can leave it behind the app that was
        // in front. `activateAndShow` then activates, so the window comes to the front under the
        // new policy.
        Self.applyActivationPolicy(excluding: nil, opening: identity)

        if let window {
            activateAndShow(window)
            onShow?()
            return
        }

        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: styleMask,
            backing: .buffered,
            defer: false
        )
        window.title = title
        window.isReleasedWhenClosed = false
        window.delegate = self
        // Before any content is installed, so nothing is ever drawn in the system's appearance.
        if pinsLightAppearance { window.appearance = NSAppearance(named: .aqua) }

        if isResizable {
            // The artboard drew its own traffic lights and put the wordmark 34 below them. A real
            // NSWindow draws real ones, so the titlebar is made transparent with its title hidden
            // and `.fullSizeContentView` lets the content run underneath — which is what keeps the
            // drawn top insets (34 for the wordmark, 74 for the list heading) literal instead of
            // measured from below the chrome.
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            if let minSize { window.minSize = minSize }

            // `contentViewController`, deliberately, where the fixed windows use `contentView`.
            // SwiftUI bridges a `.toolbar` into the window's `NSToolbar` through the hosting
            // *controller*; a bare `NSHostingView` has no window-level anything to install it on,
            // and the Transcript and Regenerate controls would silently not appear.
            //
            // The content is **not** wrapped in `.frame(width:height:)` — that wrapper is what
            // makes the other two windows unresizable in practice even though the mask allows it.
            window.contentViewController = NSHostingController(rootView: content())

            if let autosaveName {
                // Restore first, then register: `setFrameAutosaveName` saves the frame the window
                // currently has, so registering before restoring overwrites the saved one with the
                // default size on the first show of every launch.
                if !window.setFrameUsingName(autosaveName) { window.center() }
                window.setFrameAutosaveName(autosaveName)
            } else {
                window.center()
            }
        } else {
            window.center()
            window.contentView = NSHostingView(
                rootView: content().frame(width: size.width, height: size.height)
            )
        }

        self.window = window
        activateAndShow(window)
        onShow?()
    }

    private var styleMask: NSWindow.StyleMask {
        var mask: NSWindow.StyleMask = [.titled, .closable, .miniaturizable]
        if isResizable { mask.formUnion([.resizable, .fullSizeContentView]) }
        return mask
    }

    private func activateAndShow(_ window: NSWindow) {
        // An accessory app has to activate itself first, or its window opens behind whatever
        // the user was already looking at — which reads as "the menu item did nothing".
        // After the policy switch in `show()`, never before it: an app activated as `.accessory`
        // and turned `.regular` afterwards gets its Dock tile but can leave the window behind.
        NSApp.activate(ignoringOtherApps: true)
        // A minimised window is brought back from the Dock explicitly rather than trusting
        // `makeKeyAndOrderFront` to do it: a Dock-icon click now routes here for a minimised
        // Library (`LibraryActivation.windowToReopen`).
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
    }

    public func close() {
        window?.close()
    }

    public var isVisible: Bool {
        window?.isVisible ?? false
    }

    /// Minimised to the Dock. `isVisible` is false for such a window, which is why this is asked
    /// separately: it is still open, for the activation policy and for a Dock-icon click.
    public var isMinimised: Bool {
        window?.isMiniaturized ?? false
    }

    /// The presenter for one of Murmur's windows.
    public static func presenter(for window: MurmurWindow) -> WindowPresenter {
        switch window {
        case .library: return library
        case .settings: return settings
        case .onboarding: return onboarding
        }
    }

    // MARK: - NSWindowDelegate

    /// Decide the activation policy as a window goes away.
    ///
    /// `windowWillClose` and not `windowDidBecomeKey` or a timer: this is the one moment the app
    /// learns that a window is leaving, and leaving is the only event that can **strand a Dock
    /// icon** — an app that is a menu bar item again but still shows in the Dock and Cmd-Tab,
    /// looking like it is running something.
    public func windowWillClose(_ notification: Notification) {
        Self.applyActivationPolicy(excluding: identity)
    }

    /// Apply `LibraryActivation`'s rule to the windows that are actually open.
    ///
    /// **`excluding` is load-bearing.** Inside `windowWillClose` the closing window still reports
    /// `isVisible == true`, so without removing it the set is never empty, the rule always answers
    /// `.regular`, and the Dock icon stays for the rest of the launch. Passing nil is the "a
    /// window just opened" case, where nothing needs excluding.
    ///
    /// Not where the policy is decided: this gathers the open set and hands it to
    /// `AppState.applyActivationPolicy`, which also knows `showInDock`. One place decides.
    static func applyActivationPolicy(excluding closing: MurmurWindow?, opening: MurmurWindow? = nil) {
        AppState.shared.applyActivationPolicy(
            openWindows: openSet(closing: closing, opening: opening)
        )
    }

    /// Every Murmur window that counts as open — on screen or minimised — by
    /// `LibraryActivation.openSet`'s rule. What every caller of the activation policy asks, so a
    /// minimised Library is counted on every path and not only on some.
    static func openSet(closing: MurmurWindow? = nil, opening: MurmurWindow? = nil) -> Set<MurmurWindow> {
        LibraryActivation.openSet(
            visible: openWindows(), minimised: minimisedWindows(),
            closing: closing, opening: opening
        )
    }

    /// The Murmur windows minimised to the Dock.
    static func minimisedWindows() -> Set<MurmurWindow> {
        Set(MurmurWindow.allCases.filter { presenter(for: $0).isMinimised })
    }

    /// The Murmur windows that are on screen, less the one that is closing. Minimised ones are
    /// not on screen and are gathered by `minimisedWindows()`.
    static func openWindows(excluding closing: MurmurWindow? = nil) -> Set<MurmurWindow> {
        var open: Set<MurmurWindow> = []
        if library.isVisible { open.insert(.library) }
        if settings.isVisible { open.insert(.settings) }
        if onboarding.isVisible { open.insert(.onboarding) }
        if let closing { open.remove(closing) }
        return open
    }
}
