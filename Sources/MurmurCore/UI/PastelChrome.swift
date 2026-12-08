import AppKit
import MurmurKit
import SwiftUI

/// Design D · Pastel Cards for the menu-bar surfaces: the popover, the meeting offer, the
/// dictation HUD and Settings.
///
/// The neutrals, text greys and buttons are `PastelCards`' (Onboarding/PastelCards.swift), reused
/// as they are. This file adds only what those surfaces need on top: the seven pastels with their
/// inks, the recording red, the stage strip and the Settings controls. Values are transcribed from
/// `design-tokens.json`; like `PastelCards`, the colours stay in this one file so no view writes a
/// literal. When the Library moves to D and a shared token type exists, these fold into it.
enum PastelChrome {

    // MARK: - Colour

    /// The one red in Murmur. Only while something is recording, beside the word "Recording" or on
    /// the Stop control. 5.49:1 on charcoal; on a pastel or white it carries a 1.5pt ink ring.
    static let recordingRed = Color(hex: 0xFF6B5E)
    static let recordingRingWidth: CGFloat = 1.5
    /// An unreached stage segment, and the empty slot's dashed outline.
    static let stagePending = Color(hex: 0x4A4A4A)
    /// The 1pt rule between rows of one settings group.
    static let settingsDivider = Color(hex: 0x3A3A3A)
    /// The offer's shrinking timeout rule, on a `control` track.
    static let timeoutRule = Color(hex: 0x8A8A8A)

    /// One folder pastel: the card fill, the muted ink for dates on it, and the "current stage"
    /// segment (the pastel mixed half into charcoal).
    struct Pastel: Equatable {
        let fill: Color
        let dateInk: Color
        let stageCurrent: Color
    }

    /// The canonical tint mapping (user decision): sage→teal, tan→peach, clay→salmon, slate→cyan,
    /// moss→lime, rose→pink, unfiled→lilac. A `switch`, so a new tint fails to compile here.
    static func pastel(for tint: FolderTint) -> Pastel {
        switch tint {
        case .sage: return Pastel(fill: Color(hex: 0x8FCDBF), dateInk: Color(hex: 0x3E514D), stageCurrent: Color(hex: 0x5A7972))
        case .tan: return Pastel(fill: Color(hex: 0xF6CD8F), dateInk: Color(hex: 0x655742), stageCurrent: Color(hex: 0x8E795A))
        case .clay: return Pastel(fill: Color(hex: 0xF2AB93), dateInk: Color(hex: 0x5B463E), stageCurrent: Color(hex: 0x8C685C))
        case .slate: return Pastel(fill: Color(hex: 0x94DCE8), dateInk: Color(hex: 0x435C60), stageCurrent: Color(hex: 0x5C8086))
        case .moss: return Pastel(fill: Color(hex: 0xE7EB9F), dateInk: Color(hex: 0x66674B), stageCurrent: Color(hex: 0x868862))
        case .rose: return Pastel(fill: Color(hex: 0xE895B0), dateInk: Color(hex: 0x503A41), stageCurrent: Color(hex: 0x865D6A))
        case .none: return Pastel(fill: Color(hex: 0xC893D6), dateInk: Color(hex: 0x423645), stageCurrent: Color(hex: 0x765C7E))
        }
    }

    /// A class recorded on this Mac has no folder yet, so it is lilac.
    static let unfiled = pastel(for: .none)

    // MARK: - Shape and size

    static let radiusPanel: CGFloat = 16   // popover, offer, HUD
    static let radiusControl: CGFloat = 12
    static let controlSize: CGFloat = 40
    static let popoverWidth: CGFloat = 340
    static let offerWidth: CGFloat = 320
    static let settingsWidth: CGFloat = 760

    /// Dash pattern for "on its way": 6 on, 4 off, 2pt.
    static let dash: [CGFloat] = [6, 4]

    // MARK: - Type (Mac hierarchy, DESIGN.md)

    static let popoverTitle = PastelCards.font(22, .regular, relativeTo: .title2)
    static let popoverBody = PastelCards.font(13, .regular, relativeTo: .callout)
    static let popoverTimer = PastelCards.font(40, .medium, relativeTo: .largeTitle).monospacedDigit()
    static let cardTitle = PastelCards.font(15, .medium, relativeTo: .body)
    static let cardMeta = PastelCards.font(12, .regular, relativeTo: .caption)
    static let statusLine = PastelCards.font(13, .regular, relativeTo: .callout)
    static let stageLabel = PastelCards.font(11, .regular, relativeTo: .caption2)
    static let badge = PastelCards.font(13, .medium, relativeTo: .callout)
    static let buttonLarge = PastelCards.font(15, .medium, relativeTo: .body)
    static let bannerTitle = PastelCards.font(15, .bold, relativeTo: .body)
    static let bannerBody = PastelCards.font(14, .regular, relativeTo: .body)
    static let offerTitle = PastelCards.font(17, .medium, relativeTo: .title3)
    static let settingsGroup = PastelCards.font(15, .medium, relativeTo: .body)
    static let settingsRowTitle = PastelCards.font(13, .semibold, relativeTo: .callout)
    static let settingsRowDetail = PastelCards.font(12, .regular, relativeTo: .caption)
    static let settingsTab = PastelCards.font(11, .regular, relativeTo: .caption2)
    static let settingsValue = PastelCards.font(13, .regular, relativeTo: .callout)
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

// MARK: - Recording dot

/// The red recording dot. On a pastel or white it carries the ink ring; on charcoal it does not
/// need one.
struct RecordingDot: View {
    var size: CGFloat = 8
    var ringed = false

    var body: some View {
        Circle()
            .fill(PastelChrome.recordingRed)
            .frame(width: size, height: size)
            .overlay(
                Circle().strokeBorder(PastelCards.inkOnCard, lineWidth: ringed ? PastelChrome.recordingRingWidth : 0)
                    .padding(-PastelChrome.recordingRingWidth)
            )
            .accessibilityHidden(true)
    }
}

// MARK: - Status badge

/// The badge beside "Murmur": `#3B3B3B`, an optional mark, white 13pt 500. The recording badge is
/// the recording chip (`#1C1C1C`, red dot, "Recording").
struct PastelStatusBadge: View {
    let badge: PopoverBadge

    var body: some View {
        HStack(spacing: 6) {
            mark
            Text(verbatim: badge.text)
                .font(PastelChrome.badge)
                .foregroundStyle(PastelCards.textPrimary)
                .lineLimit(1)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(
            RoundedRectangle(cornerRadius: PastelCards.radiusChip, style: .continuous)
                .fill(badge.mark == .recordingDot ? PastelCards.sidebar : PastelCards.control)
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(badge.text)
    }

    @ViewBuilder
    private var mark: some View {
        switch badge.mark {
        case .none:
            EmptyView()
        case .recordingDot:
            RecordingDot()
        case .swatch:
            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .fill(PastelChrome.unfiled.fill)
                .frame(width: 8, height: 8)
        case .hollowRing:
            Circle()
                .strokeBorder(PastelCards.textPrimary, lineWidth: 1.5)
                .frame(width: 9, height: 9)
        }
    }
}

// MARK: - Stage strip

/// Saved → Transcribed → Uploaded → Notes as four 5pt segments, with the names under them in the
/// popover. Named stages only: there is no percentage anywhere in this view (user decision).
struct StageStripView: View {
    let strip: StageStrip
    var pastel: PastelChrome.Pastel = PastelChrome.unfiled
    var showsLabels = true

    var body: some View {
        HStack(alignment: .top, spacing: 4) {
            ForEach(Array(PipelineStage.allCases.enumerated()), id: \.offset) { index, stage in
                VStack(alignment: .leading, spacing: 5) {
                    segment(strip.stages[index])
                    if showsLabels {
                        Text(verbatim: stage.label)
                            .font(PastelChrome.stageLabel)
                            .foregroundStyle(
                                strip.activeStage == stage ? PastelCards.textPrimary : PastelCards.textQuiet
                            )
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(strip.accessibilityLabel)
    }

    @ViewBuilder
    private func segment(_ progress: StageProgress) -> some View {
        let shape = RoundedRectangle(cornerRadius: 3, style: .continuous)
        switch progress {
        case .done:
            shape.fill(pastel.fill).frame(height: 5)
        case .current:
            shape.fill(pastel.stageCurrent).frame(height: 5)
        case .pending:
            shape.fill(PastelChrome.stagePending).frame(height: 5)
        case .failed:
            // "Needs you" is solid, never a new hue: a pastel rim on the pending fill.
            shape.fill(PastelChrome.stagePending)
                .overlay(shape.strokeBorder(pastel.fill, lineWidth: 1))
                .frame(height: 5)
        }
    }
}

// MARK: - Banner

/// A message with its one action: `#2F2F2F`, radius 12, a white line glyph, a bold title, a
/// `#D6D6D6` body, then buttons. A solid neutral rim when it needs the user (D has no amber).
struct PastelBanner<Actions: View>: View {
    let systemImage: String
    let title: String
    let message: String
    var needsYou = true
    @ViewBuilder var actions: Actions

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: systemImage)
                    .font(.system(size: 15, weight: .regular))
                    .foregroundStyle(PastelCards.textPrimary)
                    .accessibilityHidden(true)
                Text(verbatim: title)
                    .font(PastelChrome.bannerTitle)
                    .foregroundStyle(PastelCards.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(verbatim: message)
                .font(PastelChrome.bannerBody)
                .foregroundStyle(PastelCards.textSecondary)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) { actions }
                .padding(.top, 2)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: PastelCards.radiusCard, style: .continuous).fill(PastelCards.raised))
        .overlay(
            RoundedRectangle(cornerRadius: PastelCards.radiusCard, style: .continuous)
                .strokeBorder(PastelCards.neutralRim, lineWidth: needsYou ? 2 : 0)
        )
    }
}

// MARK: - Rounded control

/// The 40 × 40 rounded-square control: `#3B3B3B`, a white glyph, radius 12; one step lighter on
/// hover or press.
struct RoundedControlStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        RoundedControlBody(configuration: configuration)
    }
}

private struct RoundedControlBody: View {
    let configuration: ButtonStyleConfiguration
    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovering = false

    var body: some View {
        configuration.label
            .font(.system(size: 15, weight: .regular))
            .foregroundStyle(isEnabled ? PastelCards.textPrimary : PastelCards.textQuiet)
            .frame(width: PastelChrome.controlSize, height: PastelChrome.controlSize)
            .background(
                RoundedRectangle(cornerRadius: PastelChrome.radiusControl, style: .continuous)
                    .fill(configuration.isPressed || isHovering ? PastelCards.controlHover : PastelCards.control)
            )
            .contentShape(RoundedRectangle(cornerRadius: PastelChrome.radiusControl))
            .onHover { isHovering = $0 }
    }
}

/// A rounded control with a glyph, a spoken name and a tooltip.
struct RoundedControl: View {
    let systemImage: String
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) { Image(systemName: systemImage) }
            .buttonStyle(RoundedControlStyle())
            .help(label)
            .accessibilityLabel(label)
    }
}

// MARK: - Level bars

/// Recent input levels as bars. Static mid-height bars under Reduce Motion.
struct LevelBars: View {
    let levels: [Float]
    var colour: Color = PastelCards.textPrimary
    var barWidth: CGFloat = 3
    var spacing: CGFloat = 3

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geometry in
            HStack(alignment: .center, spacing: spacing) {
                ForEach(Array(levels.enumerated()), id: \.offset) { _, level in
                    RoundedRectangle(cornerRadius: barWidth / 2, style: .continuous)
                        .fill(colour)
                        .frame(
                            width: barWidth,
                            height: max(3, CGFloat(reduceMotion ? 0.4 : level) * geometry.size.height)
                        )
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .animation(reduceMotion ? nil : .linear(duration: 0.05), value: levels)
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Settings controls

/// A settings group: a 15pt title at a 4pt inset, then rows on `#2F2F2F`, radius 12, with a 1pt
/// `#3A3A3A` rule between them.
struct SettingsGroup<Content: View>: View {
    var title: String?
    var footnote: String?
    @ViewBuilder var content: Content

    init(_ title: String? = nil, footnote: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.footnote = footnote
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title {
                Text(verbatim: title)
                    .font(PastelChrome.settingsGroup)
                    .foregroundStyle(PastelCards.textPrimary)
                    .padding(.leading, 4)
                    .accessibilityAddTraits(.isHeader)
            }
            _VariadicView.Tree(SettingsGroupLayout()) { content }
                .background(
                    RoundedRectangle(cornerRadius: PastelCards.radiusCard, style: .continuous)
                        .fill(PastelCards.raised)
                )
            if let footnote {
                Text(verbatim: footnote)
                    .font(PastelChrome.settingsRowDetail)
                    .foregroundStyle(PastelCards.textTertiary)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 4)
            }
        }
    }
}

/// Stacks a group's rows with the divider between each pair, whatever mix of views they are.
private struct SettingsGroupLayout: _VariadicView_MultiViewRoot {
    @ViewBuilder
    func body(children: _VariadicView.Children) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(children.enumerated()), id: \.element.id) { index, child in
                if index > 0 {
                    Rectangle().fill(PastelChrome.settingsDivider).frame(height: 1)
                }
                child
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

/// One row: a 13pt 600 title, an optional 12 / 17 detail, and a trailing control.
struct SettingsRow<Trailing: View>: View {
    let title: String
    var detail: String?
    @ViewBuilder var trailing: Trailing

    init(_ title: String, detail: String? = nil, @ViewBuilder trailing: () -> Trailing) {
        self.title = title
        self.detail = detail
        self.trailing = trailing()
    }

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: title)
                    .font(PastelChrome.settingsRowTitle)
                    .foregroundStyle(PastelCards.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                if let detail {
                    Text(verbatim: detail)
                        .font(PastelChrome.settingsRowDetail)
                        .foregroundStyle(PastelCards.textTertiary)
                        .lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            trailing
        }
    }
}

extension SettingsRow where Trailing == EmptyView {
    init(_ title: String, detail: String? = nil) {
        self.init(title, detail: detail) { EmptyView() }
    }
}

/// A row whose trailing control is a D toggle. The whole row is one accessibility element named
/// by its title, so VoiceOver reads "Launch Murmur at login, switch, on".
struct SettingsToggleRow: View {
    let title: String
    var detail: String?
    @Binding var isOn: Bool

    init(_ title: String, detail: String? = nil, isOn: Binding<Bool>) {
        self.title = title
        self.detail = detail
        self._isOn = isOn
    }

    var body: some View {
        SettingsRow(title, detail: detail) {
            Toggle(title, isOn: $isOn)
                .labelsHidden()
                .toggleStyle(PastelToggleStyle())
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(title)
        .accessibilityValue(isOn ? "On" : "Off")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { isOn.toggle() }
    }
}

/// 38 × 22: a white track with a charcoal knob when on, a `#3B3B3B` track with a `#A3A3A3` knob
/// when off. Space toggles it when focused; focus draws the white ring.
struct PastelToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        PastelToggleBody(configuration: configuration)
    }
}

private struct PastelToggleBody: View {
    let configuration: ToggleStyleConfiguration
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var isFocused: Bool

    var body: some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            Capsule(style: .continuous)
                .fill(configuration.isOn ? PastelCards.primaryFill : PastelCards.control)
                .frame(width: 38, height: 22)
                .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                    Circle()
                        .fill(configuration.isOn ? PastelCards.charcoal : PastelCards.textQuiet)
                        .frame(width: 16, height: 16)
                        .padding(3)
                }
                .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: configuration.isOn)
        }
        .buttonStyle(.plain)
        .focusable()
        .focused($isFocused)
        .focusEffectDisabled()
        .onKeyPress(.space) {
            configuration.isOn.toggle()
            return .handled
        }
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(PastelCards.textPrimary, lineWidth: 2)
                .padding(-4)
                .opacity(isFocused ? 1 : 0)
                .allowsHitTesting(false)
        )
        .opacity(isEnabled ? 1 : 0.55)
    }
}

/// The face of a popup or a pull-down menu button.
struct PastelPopupLabel: View {
    let title: String
    var showsChevron = true

    var body: some View {
        HStack(spacing: 8) {
            Text(verbatim: title)
                .font(PastelChrome.settingsValue)
                .foregroundStyle(PastelCards.textPrimary)
                .lineLimit(1)
            if showsChevron {
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(PastelCards.textTertiary)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 30)
        .background(
            RoundedRectangle(cornerRadius: PastelCards.radiusButton, style: .continuous)
                .fill(PastelCards.control)
        )
        .contentShape(RoundedRectangle(cornerRadius: PastelCards.radiusButton))
    }
}

/// A status in words with a glyph, for a settings row: "Allowed", "Not allowed", "Connected".
/// Never colour alone, and never a new hue.
struct SettingsStatus: View {
    let text: String
    let systemImage: String
    var isQuiet = false

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: systemImage)
                .font(.system(size: 11, weight: .semibold))
                .accessibilityHidden(true)
            Text(verbatim: text).font(PastelChrome.settingsValue)
        }
        .foregroundStyle(isQuiet ? PastelCards.textTertiary : PastelCards.textPrimary)
        .fixedSize()
    }
}
