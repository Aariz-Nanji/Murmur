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
/// literal. The pastels, the red and the stage grey come from MurmurKit's tokens (`PastelTint`,
/// `PastelToken`), the same ones the Library's `LibraryPalette` reads; type is `PastelType`.
enum PastelChrome {

    // MARK: - Colour

    /// The one red in Murmur. Only while something is recording, beside the word "Recording" or on
    /// the Stop control. 5.49:1 on charcoal; on a pastel or white it carries a 1.5pt ink ring.
    static let recordingRed = Color(PastelToken.recordingDot)
    static let recordingRingWidth: CGFloat = 1.5
    /// An unreached stage segment, and the empty slot's dashed outline.
    static let stagePending = Color(PastelToken.stagePending)
    /// The second line on a pastel card: start time, inputs.
    static let inkOnCardSecondary = Color(PastelToken.inkOnCardSecondary)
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
    /// moss→lime, rose→pink, unfiled→lilac. The mapping itself is `FolderTint.pastelTint` in MurmurKit.
    static func pastel(for tint: FolderTint) -> Pastel {
        let pastel = tint.pastelTint
        return Pastel(
            fill: Color(pastel.fill), dateInk: Color(pastel.dateInk), stageCurrent: Color(pastel.stageCurrent)
        )
    }

    /// A class recorded on this Mac has no folder yet, so it is lilac.
    static let unfiled = pastel(for: .none)

    // MARK: - Shape and size

    static let radiusPanel: CGFloat = 16   // popover, offer, HUD
    static let radiusControl: CGFloat = 12
    static let radiusMessage: CGFloat = 14 // the popover's not-connected and speech-model messages
    static let controlSize: CGFloat = 40
    static let popoverWidth: CGFloat = 340
    static let offerWidth: CGFloat = 320
    static let settingsWidth: CGFloat = 760

    /// Dash pattern for "on its way": 6 on, 4 off, 2pt.
    static let dash: [CGFloat] = [6, 4]
}

private extension Color {
    init(_ token: HexColor) {
        self.init(.sRGB, red: token.red, green: token.green, blue: token.blue, opacity: 1)
    }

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
                .font(PastelType.chip.font)
                .foregroundStyle(PastelCards.textPrimary)
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: PastelCards.radiusButton, style: .continuous)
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
            Circle().fill(PastelChrome.unfiled.fill).frame(width: 8, height: 8)
        case .readyDot:
            Circle().fill(PastelChrome.pastel(for: .sage).fill).frame(width: 8, height: 8)
        case .hollowRing:
            Circle()
                .strokeBorder(PastelCards.textPrimary, lineWidth: 1.5)
                .frame(width: 8, height: 8)
        }
    }
}

// MARK: - Stage strip

/// Saved → Transcribed → Uploaded → Notes as four equal 5pt segments: done in the folder's pastel,
/// the current one in the pastel mixed into charcoal, pending grey, and a failed one grey with a
/// pastel rim. The popover prints the names under them; a Library card says the stage in its
/// status line instead. Named stages only: no percentage exists to draw (user decision).
///
/// The one stage strip on the Mac, used by the popover and the Library.
struct StageStripView: View {
    let strip: StageStrip
    /// The folder's stored tint. A class with no folder yet is `.none`, which is lilac.
    var tint: FolderTint = .none
    var showsLabels = false

    static let segmentHeight: CGFloat = 5
    static let segmentGap: CGFloat = 4
    static let segmentRadius: CGFloat = 3

    var body: some View {
        HStack(alignment: .top, spacing: Self.segmentGap) {
            ForEach(Array(PipelineStage.allCases.enumerated()), id: \.offset) { index, stage in
                VStack(alignment: .leading, spacing: 5) {
                    segment(strip.stages[index])
                    if showsLabels {
                        Text(verbatim: stage.label)
                            .font(PastelType.stageLabel.font)
                            .foregroundStyle(
                                strip.activeStage == stage ? PastelCards.textPrimary : PastelCards.textQuiet
                            )
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .padding(.trailing, 2)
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
        let pastel = PastelChrome.pastel(for: tint)
        let shape = RoundedRectangle(cornerRadius: Self.segmentRadius, style: .continuous)
        switch progress {
        case .done:
            shape.fill(pastel.fill).frame(height: Self.segmentHeight)
        case .current:
            shape.fill(pastel.stageCurrent).frame(height: Self.segmentHeight)
        case .pending:
            shape.fill(PastelChrome.stagePending).frame(height: Self.segmentHeight)
        case .failed:
            // "Needs you" is solid, never a new hue: a pastel rim on the pending fill.
            shape.fill(PastelChrome.stagePending)
                .overlay(shape.strokeBorder(pastel.fill, lineWidth: 1))
                .frame(height: Self.segmentHeight)
        }
    }
}

// MARK: - Rounded control

/// The 40 × 40 rounded-square control: `#3B3B3B`, a white glyph, radius 12; `#4A4A4A` on hover or
/// press; the selection ring on keyboard focus; a quiet glyph when disabled. It always carries a
/// name, which is both its tooltip and what VoiceOver reads.
///
/// The one rounded control on the Mac, used by the popover and the Library.
struct RoundedControl: View {
    let systemImage: String
    let label: String
    let action: () -> Void

    @Environment(\.isEnabled) private var isEnabled
    @FocusState private var isFocused: Bool

    var body: some View {
        Button(action: action) { Image(systemName: systemImage) }
            .buttonStyle(RoundedControlStyle())
            .focusable(isEnabled)
            .focused($isFocused)
            .focusEffectDisabled()
            .onKeyPress(.space) {
                guard isEnabled else { return .ignored }
                action()
                return .handled
            }
            .overlay { SelectionRing(radius: PastelChrome.radiusControl).opacity(isFocused ? 1 : 0) }
            .help(label)
            .accessibilityLabel(label)
    }
}

private struct RoundedControlStyle: ButtonStyle {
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
            .font(.system(size: 15, weight: .medium))
            // Tertiary (#B5B5B5, 5.47:1) on `#3B3B3B` when disabled; quiet (#A3A3A3) fails AA there.
            .foregroundStyle(isEnabled ? PastelCards.textPrimary : PastelCards.textTertiary)
            .frame(width: PastelChrome.controlSize, height: PastelChrome.controlSize)
            .background(
                RoundedRectangle(cornerRadius: PastelChrome.radiusControl, style: .continuous)
                    .fill(
                        isEnabled && (configuration.isPressed || isHovering)
                            ? PastelCards.controlHover : PastelCards.control
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: PastelChrome.radiusControl))
            .onHover { isHovering = $0 }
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
    /// A 2pt neutral rim: the group is waiting for the user (D has no amber).
    var needsYou = false
    @ViewBuilder var content: Content

    init(
        _ title: String? = nil, footnote: String? = nil, needsYou: Bool = false,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.footnote = footnote
        self.needsYou = needsYou
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title {
                Text(verbatim: title)
                    .font(PastelType.settingsGroup.font)
                    .foregroundStyle(PastelCards.textPrimary)
                    .padding(.leading, 4)
                    .accessibilityAddTraits(.isHeader)
            }
            _VariadicView.Tree(SettingsGroupLayout()) { content }
                .background(
                    RoundedRectangle(cornerRadius: PastelCards.radiusCard, style: .continuous)
                        .fill(PastelCards.raised)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: PastelCards.radiusCard, style: .continuous)
                        .strokeBorder(PastelCards.neutralRim, lineWidth: needsYou ? 2 : 0)
                )
            if let footnote {
                Text(verbatim: footnote)
                    .font(PastelType.settingsRowDetail.font)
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
                    .font(PastelType.settingsRowTitle.font)
                    .foregroundStyle(PastelCards.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                if let detail {
                    Text(verbatim: detail)
                        .font(PastelType.settingsRowDetail.font)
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
                .fill(trackFill)
                .frame(width: 38, height: 22)
                .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                    Circle()
                        .fill(knobFill)
                        .frame(width: 18, height: 18)
                        .padding(2)
                }
                .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: configuration.isOn)
        }
        .buttonStyle(NonDimmingButtonStyle())
        .focusable(isEnabled)
        .focused($isFocused)
        .focusEffectDisabled()
        .onKeyPress(.space) {
            guard isEnabled else { return .ignored }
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
    }

    private var trackFill: Color {
        if isEnabled {
            return configuration.isOn ? PastelCards.primaryFill : PastelCards.control
        }
        return configuration.isOn ? PastelCards.textQuiet : PastelCards.control
    }

    private var knobFill: Color {
        if isEnabled {
            return configuration.isOn ? PastelCards.charcoal : PastelCards.textQuiet
        }
        return configuration.isOn ? PastelCards.inkOnCard : PastelCards.textTertiary
    }
}

/// Custom `ButtonStyle` that passes its label through without macOS's automatic disabled dimming.
struct NonDimmingButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
    }
}

/// Shared surface and inset focus border for text inputs in Settings and Onboarding: charcoal
/// `#252525`, radius 8, 1pt `#4A4A4A` border unfocused, 2pt white inset border when focused.
struct PastelFieldSurface: ViewModifier {
    @FocusState private var isFocused: Bool

    func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: PastelCards.radiusChip, style: .continuous)
                    .fill(PastelCards.charcoal)
            )
            .overlay(
                RoundedRectangle(cornerRadius: PastelCards.radiusChip, style: .continuous)
                    .strokeBorder(
                        isFocused ? PastelCards.textPrimary : PastelCards.controlHover,
                        lineWidth: isFocused ? 2 : 1
                    )
                    .allowsHitTesting(false)
            )
            .focused($isFocused)
            .focusEffectDisabled()
    }
}

/// How far a speech-model download has got, as a 5pt bar with no percentage beside it.
/// Shared by Settings › Dictation › Speech model and Onboarding. Built on a native determinate
/// `ProgressView` with a `.linear` accessibility representation so VoiceOver keeps the progress
/// indicator role and stable label while the visible status stays in bytes.
struct DownloadBar: View {
    static let defaultLabel = "Speech model download"

    let fraction: Double
    var label: String = Self.defaultLabel

    static func clampedFraction(_ fraction: Double) -> Double {
        min(1, max(0, fraction))
    }

    var body: some View {
        let clamped = Self.clampedFraction(fraction)
        ProgressView(value: clamped, total: 1)
            .progressViewStyle(PastelDownloadBarStyle())
            .accessibilityRepresentation {
                ProgressView(label, value: clamped, total: 1)
                    .progressViewStyle(.linear)
            }
    }
}

private struct PastelDownloadBarStyle: ProgressViewStyle {
    func makeBody(configuration: Configuration) -> some View {
        let clamped = min(1, max(0, configuration.fractionCompleted ?? 0))
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 3, style: .continuous).fill(PastelChrome.stagePending)
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .fill(PastelCards.textPrimary)
                    .frame(width: geometry.size.width * clamped)
            }
        }
        .frame(height: 5)
    }
}

/// The face of a popup or a pull-down menu button.
struct PastelPopupLabel: View {
    let title: String
    var showsChevron = true

    var body: some View {
        HStack(spacing: 8) {
            Text(verbatim: title)
                .font(PastelType.settingsValue.font)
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
/// The board's state chip: `#1C1C1C`, radius 8, white 12pt 600. One that still needs something
/// (`isQuiet`) carries a 1.5pt neutral rim. Never colour alone, and never a new hue.
struct SettingsStatus: View {
    let text: String
    let systemImage: String
    var isQuiet = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: PastelCards.radiusChip, style: .continuous)
        HStack(spacing: 6) {
            Image(systemName: systemImage)
                .font(.system(size: 11, weight: .semibold))
                .accessibilityHidden(true)
            Text(verbatim: text).font(PastelType.settingsChip.font)
        }
        .foregroundStyle(PastelCards.textPrimary)
        .padding(.horizontal, 9)
        .padding(.vertical, 3)
        .background(shape.fill(PastelCards.sidebar))
        .overlay(shape.strokeBorder(PastelCards.neutralRim, lineWidth: isQuiet ? 1.5 : 0))
        .fixedSize()
    }
}
