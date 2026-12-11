import AppKit
import MurmurKit
import SwiftUI

/// Design D · Pastel Cards, as far as onboarding needs it.
///
/// Transcribed from `design-tokens.json` / `DESIGN.md` on `design/pastel-cards-d-only`. The
/// Library still draws the older `MurmurPalette.warm`; this is the first Mac surface on D, and it
/// keeps its colours here, in one file, rather than as literals in the views — the same rule
/// `MurmurPalette.swift` states. When the rest of the app moves to D these become the shared
/// token type.
///
/// Dark only (ruling 12). Nothing here has a light variant.
enum PastelCards {

    // MARK: - Neutrals

    static let charcoal = Color(token: PastelToken.charcoal)         // every window's ground
    static let sidebar = Color(token: PastelToken.sidebar)           // state chip fill, ink on a pastel
    static let raised = Color(token: PastelToken.raised)             // grouped panels
    static let control = Color(token: PastelToken.control)           // secondary buttons
    static let controlHover = Color(token: PastelToken.stagePending) // #4A4A4A
    static let hairline = Color(token: PastelToken.hairline)
    /// Mac-level "needs you" rim; D has no amber. Not in `design-tokens.json` / `PastelToken` yet.
    static let neutralRim = Color(hex: 0x6B6B6B)

    // MARK: - Text on charcoal (each row's allowed grounds are in DESIGN.md › Text greys)

    static let textPrimary = Color(token: PastelToken.textPrimary)
    static let textBody = Color(token: PastelToken.textBody)
    static let textSecondary = Color(token: PastelToken.textSecondary)
    static let textTertiary = Color(token: PastelToken.textTertiary)
    /// 5.31:1 on `raised`. The faint `#929292` is never used here: it fails on `#2F2F2F`.
    static let textQuiet = Color(token: PastelToken.textQuiet)

    // MARK: - Pastel and ink

    /// Cyan, for the "what to do next" card, as the iPhone's microphone board draws it. Not lilac:
    /// lilac means "no folder" and must not mark a Mac-level state.
    static let cyan = Color(token: PastelTint.cyan.fill)
    static let cyanInk = Color(token: PastelTint.cyan.dateInk)       // 4.65:1 on cyan
    static let inkOnCard = Color(token: PastelToken.inkOnCard)       // 11.09:1 on cyan

    static let primaryFill = Color(token: PastelToken.white)
    static let primaryHover = Color(token: PastelToken.textBody)

    // MARK: - Shape

    static let radiusCard: CGFloat = 12
    static let radiusButton: CGFloat = 10
    static let radiusChip: CGFloat = 8
    static let controlHeight: CGFloat = 32

    // MARK: - Type

    /// Google Sans Flex through `PastelFont`, the one place that resolves the bundled face and
    /// its weight axis, so onboarding, the menu-bar surfaces and the Library draw the same font.
    /// Falls back to the system face at the same weight when the file is missing. Sizes are
    /// literal points: macOS has no Dynamic Type, so `relativeTo` is kept for call sites and
    /// carries no scaling.
    static func font(_ size: CGFloat, _ weight: Font.Weight = .regular, relativeTo style: Font.TextStyle = .body) -> Font {
        PastelFont.font(size: size, weight: axisWeight(weight))
    }

    /// A SwiftUI weight as a value on the font's 1–1000 `wght` axis.
    static func axisWeight(_ weight: Font.Weight) -> CGFloat {
        switch weight {
        case .ultraLight: return 100
        case .thin: return 200
        case .light: return 300
        case .medium: return 500
        case .semibold: return 600
        case .bold: return 700
        case .heavy: return 800
        case .black: return 900
        default: return 400
        }
    }

    static let title = font(28, .regular, relativeTo: .largeTitle)       // column title, 28 / 32
    static let lead = font(17, .regular, relativeTo: .title3)            // 17 / 24
    static let body = font(15, .regular, relativeTo: .body)              // 15 / 22
    static let detail = font(13, .regular, relativeTo: .callout)         // 13 / 19
    static let label = font(13, .medium, relativeTo: .callout)           // step label
    static let chip = font(12, .semibold, relativeTo: .caption)          // 12 / 16
    static let button = font(14, .medium, relativeTo: .body)             // 14 / 18
    static let mono = Font.system(size: 12, design: .monospaced)

    static var isFontAvailable: Bool { PastelFont.isAvailable }
}

private extension Color {
    init(hex: UInt32) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: 1
        )
    }
}

// MARK: - Buttons

/// Primary (white, ink label), secondary (`#3B3B3B`, white label) and tertiary (no fill,
/// `#D6D6D6` label), per DESIGN.md › Buttons. Focus draws the D selection ring: a 2pt white ring
/// outside a 3pt charcoal gap.
struct PastelButtonStyle: ButtonStyle {
    enum Kind { case primary, secondary, tertiary }
    var kind: Kind

    func makeBody(configuration: Configuration) -> some View {
        PastelButtonBody(configuration: configuration, kind: kind)
    }
}

private struct PastelButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let kind: PastelButtonStyle.Kind

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovering = false

    var body: some View {
        configuration.label
            .font(PastelCards.button)
            .foregroundStyle(foreground)
            .padding(.horizontal, 14)
            .frame(minHeight: PastelCards.controlHeight)
            .background(
                RoundedRectangle(cornerRadius: PastelCards.radiusButton, style: .continuous)
                    .fill(fill)
            )
            .contentShape(RoundedRectangle(cornerRadius: PastelCards.radiusButton))
            .onHover { isHovering = $0 }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: isHovering)
    }

    private var pressedOrHover: Bool { configuration.isPressed || isHovering }

    /// Disabled is a pair of solid colours from `PastelButtonFace`, each 4.5:1 or better, and not
    /// the enabled face at reduced opacity, which left the label near 2.5:1.
    private var fill: Color {
        guard isEnabled else { return PastelButtonFace.disabledFill(face).map(Color.init(token:)) ?? .clear }
        switch kind {
        case .primary: return pressedOrHover ? PastelCards.primaryHover : PastelCards.primaryFill
        case .secondary: return pressedOrHover ? PastelCards.controlHover : PastelCards.control
        case .tertiary: return pressedOrHover ? PastelCards.control : .clear
        }
    }

    private var foreground: Color {
        Color(token: isEnabled ? PastelButtonFace.label(face) : PastelButtonFace.disabledLabel(face))
    }

    private var face: PastelButtonFace.Kind {
        switch kind {
        case .primary: return .primary
        case .secondary: return .secondary
        case .tertiary: return .tertiary
        }
    }
}

private extension Color {
    init(token: HexColor) {
        self.init(hex: token.rgb)
    }
}

/// A D button: a SwiftUI `Button` in `PastelButtonStyle`, focusable by Tab whether or not
/// "Keyboard navigation" is on in System Settings, drawing the D selection ring while focused,
/// and pressed by Space when focused. Return and Escape stay with `.keyboardShortcut`.
///
/// The kind comes from the environment, so call sites read
/// like ordinary buttons: `PastelButton("Back") { … }.pastelButton(.secondary)`.
struct PastelButton: View {
    let title: String
    let action: () -> Void

    @Environment(\.pastelButtonKind) private var kind

    init(_ title: String, action: @escaping () -> Void) {
        self.title = title
        self.action = action
    }

    var body: some View {
        Button(title, action: action)
            .buttonStyle(PastelButtonStyle(kind: kind))
            .modifier(PastelFocusRing(title: title, onSpace: action))
            // `.focusable()` in the ring hides the button's own title from the accessibility tree,
            // which left VoiceOver (and System Events) reading every onboarding button as "button".
            .accessibilityLabel(title)
    }
}

private struct PastelButtonKindKey: EnvironmentKey {
    static let defaultValue = PastelButtonStyle.Kind.secondary
}

extension EnvironmentValues {
    var pastelButtonKind: PastelButtonStyle.Kind {
        get { self[PastelButtonKindKey.self] }
        set { self[PastelButtonKindKey.self] = newValue }
    }
}

extension View {
    /// Primary, secondary or tertiary, for the `PastelButton`s inside.
    func pastelButton(_ kind: PastelButtonStyle.Kind) -> some View {
        environment(\.pastelButtonKind, kind)
    }
}

/// Makes a control focusable and draws the D selection ring while it has focus: a 2pt white ring
/// outside a 3pt charcoal gap, so it reads on both the white primary and the grey secondary.
private struct PastelFocusRing: ViewModifier {
    let title: String
    let onSpace: () -> Void
    @Environment(\.isEnabled) private var isEnabled
    @FocusState private var isFocused: Bool

    func body(content: Content) -> some View {
        content
            .focusable(isEnabled)
            .focused($isFocused)
            .focusEffectDisabled()
            #if DEBUG
            .onChange(of: isFocused) { _, focused in
                if focused { OnboardingDebugDriver.focusedTitle = title }
            }
            #endif
            .onKeyPress(.space) {
                guard isEnabled else { return .ignored }
                onSpace()
                return .handled
            }
            .overlay(
                RoundedRectangle(cornerRadius: PastelCards.radiusButton + 5, style: .continuous)
                    .strokeBorder(PastelCards.textPrimary, lineWidth: 2)
                    .padding(-5)
                    .opacity(isFocused && isEnabled ? 1 : 0)
                    .allowsHitTesting(false)
            )
    }
}

// MARK: - Chips and cards

/// A dark state chip: words first, glyph second, never colour alone.
struct PastelChip: View {
    let text: String
    let systemImage: String

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: systemImage)
                .font(.system(size: 11, weight: .semibold))
                .accessibilityHidden(true)
            Text(text).font(PastelCards.chip)
        }
        .foregroundStyle(PastelCards.textPrimary)
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: PastelCards.radiusChip).fill(PastelCards.sidebar))
        .accessibilityElement(children: .combine)
    }
}

/// A `#2F2F2F` group, radius 12. A solid neutral rim when it needs the user (DESIGN.md: "solid
/// for needs you"); no rim otherwise.
struct PastelPanel<Content: View>: View {
    var needsYou = false
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) { content }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: PastelCards.radiusCard).fill(PastelCards.raised))
            .overlay(
                RoundedRectangle(cornerRadius: PastelCards.radiusCard)
                    .strokeBorder(PastelCards.neutralRim, lineWidth: needsYou ? 2 : 0)
            )
    }
}

/// The "what to do next" card: cyan, ink text, a glyph in an ink square — the iPhone's
/// microphone-off board, at Mac sizes.
struct PastelInstructionCard: View {
    let systemImage: String
    let text: String

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            Image(systemName: systemImage)
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(PastelCards.textPrimary)
                .frame(width: 40, height: 40)
                .background(RoundedRectangle(cornerRadius: 10).fill(PastelCards.inkOnCard))
                .accessibilityHidden(true)
            Text(text)
                .font(PastelCards.body)
                .foregroundStyle(PastelCards.inkOnCard)
                .lineSpacing(4)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: PastelCards.radiusCard).fill(PastelCards.cyan))
        .accessibilityElement(children: .combine)
    }
}

/// Pins the hosting window to Dark Aqua, so the title bar and any system control drawn inside
/// (the text editor, the disclosure triangle) match the charcoal ground. D is dark only.
struct DarkWindowAppearance: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { PinningView() }
    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class PinningView: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window?.appearance = NSAppearance(named: .darkAqua)
            let ground = PastelToken.charcoal
            window?.backgroundColor = NSColor(srgbRed: ground.red, green: ground.green, blue: ground.blue, alpha: 1)
        }
    }
}
