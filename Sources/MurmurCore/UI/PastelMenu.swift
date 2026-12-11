import AppKit
import SwiftUI

/// A key equivalent shown on a menu item: `.command(",")` draws "⌘,".
struct MenuShortcut: Equatable, Sendable {
    let key: String
    let modifiers: NSEvent.ModifierFlags.RawValue

    static func command(_ key: String) -> MenuShortcut {
        MenuShortcut(key: key, modifiers: NSEvent.ModifierFlags.command.rawValue)
    }
}

/// One entry in a D menu button's menu.
struct PastelMenuItem {
    enum Kind {
        case action(
            title: String, isChecked: Bool, isEnabled: Bool, shortcut: MenuShortcut?,
            run: @MainActor () -> Void
        )
        case heading(String)
        case submenu(title: String, items: [PastelMenuItem])
        case separator
    }

    let kind: Kind

    /// - Parameter shortcut: shown at the trailing edge, as a system menu does. The shortcut
    ///   itself has to be bound somewhere that is on screen while the menu is closed; this only
    ///   says what it is (and answers it while the menu is open).
    static func action(
        _ title: String, isChecked: Bool = false, isEnabled: Bool = true,
        shortcut: MenuShortcut? = nil, run: @escaping @MainActor () -> Void
    ) -> PastelMenuItem {
        PastelMenuItem(kind: .action(
            title: title, isChecked: isChecked, isEnabled: isEnabled, shortcut: shortcut, run: run
        ))
    }

    static func heading(_ title: String) -> PastelMenuItem { PastelMenuItem(kind: .heading(title)) }
    static func submenu(_ title: String, _ items: [PastelMenuItem]) -> PastelMenuItem {
        PastelMenuItem(kind: .submenu(title: title, items: items))
    }
    static var separator: PastelMenuItem { PastelMenuItem(kind: .separator) }
}

/// A button drawn entirely in D that opens a system menu under itself.
///
/// The face is SwiftUI, so it can be the 40pt rounded control or the `#3B3B3B` popup; the menu is
/// a real `NSMenu`, so it keeps the system's keyboard handling, type-ahead and VoiceOver. A
/// SwiftUI `Menu` cannot do the first half on macOS: AppKit draws its label.
struct PastelMenuButton<Label: View>: View {
    let accessibilityLabel: String
    var accessibilityValue: String = ""
    /// The corner radius of the face, so the focus ring follows it 4pt out.
    var cornerRadius: CGFloat = PastelCards.radiusButton
    let items: () -> [PastelMenuItem]
    @ViewBuilder var label: Label

    @State private var anchor = MenuAnchorHolder()
    @FocusState private var isFocused: Bool

    var body: some View {
        Button {
            PastelMenu.show(items(), under: anchor.view)
        } label: {
            label
        }
        .buttonStyle(.plain)
        .background(MenuAnchor(holder: anchor))
        .focusable()
        .focused($isFocused)
        .focusEffectDisabled()
        .onKeyPress(.space) {
            PastelMenu.show(items(), under: anchor.view)
            return .handled
        }
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius + 4, style: .continuous)
                .strokeBorder(PastelCards.textPrimary, lineWidth: 2)
                .padding(-4)
                .opacity(isFocused ? 1 : 0)
                .allowsHitTesting(false)
        )
        .accessibilityLabel(accessibilityLabel)
        .accessibilityValue(accessibilityValue)
        .accessibilityAddTraits(.isButton)
    }
}

/// A popup: `#3B3B3B`, radius 10, the current value and a chevron-up-down glyph.
struct PastelPopup<Value: Hashable>: View {
    let label: String
    @Binding var selection: Value
    let options: [(value: Value, title: String)]

    private var currentTitle: String { options.first { $0.value == selection }?.title ?? "" }

    var body: some View {
        PastelMenuButton(accessibilityLabel: label, accessibilityValue: currentTitle) {
            options.map { option in
                .action(option.title, isChecked: option.value == selection) { selection = option.value }
            }
        } label: {
            PastelPopupLabel(title: currentTitle)
        }
        .fixedSize()
    }
}

@MainActor
enum PastelMenu {
    static func show(_ items: [PastelMenuItem], under view: NSView?) {
        guard let view else { return }
        let menu = makeMenu(items)
        // Just under the button, left edges aligned. Flipped-ness differs between hosting views.
        let y = view.isFlipped ? view.bounds.maxY + 4 : view.bounds.minY - 4
        menu.popUp(positioning: nil, at: NSPoint(x: view.bounds.minX, y: y), in: view)
    }

    /// The `NSMenu` for `items`. Separate from `show` so a test can read what the menu holds.
    static func makeMenu(_ items: [PastelMenuItem]) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.appearance = NSAppearance(named: .darkAqua)
        for item in items {
            switch item.kind {
            case .separator:
                menu.addItem(.separator())
            case .heading(let title):
                menu.addItem(.sectionHeader(title: title))
            case .submenu(let title, let items):
                let entry = NSMenuItem(title: title, action: nil, keyEquivalent: "")
                entry.submenu = makeMenu(items)
                menu.addItem(entry)
            case .action(let title, let isChecked, let isEnabled, let shortcut, let run):
                let target = MenuActionTarget(run: run)
                let entry = NSMenuItem(
                    title: title, action: #selector(MenuActionTarget.fire),
                    keyEquivalent: shortcut?.key ?? ""
                )
                if let shortcut {
                    entry.keyEquivalentModifierMask = NSEvent.ModifierFlags(rawValue: shortcut.modifiers)
                }
                entry.target = target
                // The menu item does not retain its target; this does, for the menu's lifetime.
                entry.representedObject = target
                entry.state = isChecked ? .on : .off
                entry.isEnabled = isEnabled
                menu.addItem(entry)
            }
        }
        return menu
    }

}

private final class MenuActionTarget: NSObject {
    let run: @MainActor () -> Void
    init(run: @escaping @MainActor () -> Void) { self.run = run }
    @MainActor @objc func fire() { run() }
}

@MainActor
private final class MenuAnchorHolder {
    weak var view: NSView?
}

private struct MenuAnchor: NSViewRepresentable {
    let holder: MenuAnchorHolder

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        holder.view = view
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) { holder.view = nsView }
}
