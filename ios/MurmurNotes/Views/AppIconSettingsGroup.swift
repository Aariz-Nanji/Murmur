import MurmurKit
import SwiftUI
import UIKit

/// Settings' "App icon" group: Icon 4 in its eight colourways, Default (Original) first.
///
/// Choosing one calls `setAlternateIconName(_:)` with the variant's set name, or nil for Default.
/// iOS remembers the choice across launches and updates and shows its own short confirmation, so
/// nothing is stored here: the selection is read back from `alternateIconName` every time the
/// group appears.
///
/// The previews are drawn from `AppIconVariant` rather than loaded from the icon sets, which UIKit
/// does not expose as images; both come from the same numbers, so they cannot disagree.
struct AppIconSettingsGroup: View {

    /// False when shown as its own pushed Settings page, whose `PageHeading` already carries the title.
    var showsGroupLabel = true

    @Environment(\.murmurTheme) private var theme
    @Environment(\.dynamicTypeSize) private var typeSize

    @State private var current = AppIconVariant(alternateIconName: UIApplication.shared.alternateIconName)
    @State private var failure: String?
    @State private var isChanging = false

    private let supportsAlternateIcons = UIApplication.shared.supportsAlternateIcons

    private var columns: [GridItem] {
        Array(
            repeating: GridItem(.flexible(), spacing: 8, alignment: .top),
            count: typeSize.isAccessibilitySize ? 2 : 4
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if showsGroupLabel {
                GroupLabel(AppIconText.sectionTitle)
            }
            if let failure {
                OfflineBar(message: failure, systemImage: "exclamationmark.triangle")
                    .padding(.horizontal, theme.metrics.gutter)
            }
            GroupSurface {
                LazyVGrid(columns: columns, alignment: .center, spacing: 18) {
                    ForEach(AppIconVariant.allCases) { variant in
                        AppIconChoice(variant: variant, isSelected: variant == current) {
                            choose(variant)
                        }
                        .disabled(!supportsAlternateIcons || isChanging)
                    }
                }
                .padding(.vertical, 18)
                .padding(.horizontal, 12)
            }
            GroupFootnote(footnote)
        }
        .onAppear { current = AppIconVariant(alternateIconName: UIApplication.shared.alternateIconName) }
        #if DEBUG
        .task { await chooseFromLaunchArgument() }
        #endif
    }

    #if DEBUG
    /// Debug builds only: `-MurmurAppIcon <variant>` (for example `roseInk`, or `original` for
    /// Default) makes the same choice a tap would, then prints what UIKit reports, so the switch
    /// can be checked from `simctl launch --console` without driving the simulator by hand.
    /// `SettingsView` pushes straight to the App icon page when this argument is present.
    private func chooseFromLaunchArgument() async {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "-MurmurAppIcon"), index + 1 < arguments.count,
              let variant = AppIconVariant(rawValue: arguments[index + 1]) else { return }
        // iOS cancels a change requested before the app is active, which a tap never is.
        while UIApplication.shared.applicationState != .active { try? await Task.sleep(for: .milliseconds(100)) }
        try? await Task.sleep(for: .seconds(1))
        choose(variant)
        while isChanging { try? await Task.sleep(for: .milliseconds(100)) }
        print("MurmurAppIcon alternateIconName=\(UIApplication.shared.alternateIconName ?? "nil") failure=\(failure ?? "none")")
    }
    #endif

    private var footnote: String {
        // Not `AppIconText.iOSFootnote`, which opens with "Default is Original." — the name of a
        // decision, not something a student needs. That shared string is the Mac's too.
        supportsAlternateIcons ? "iOS confirms the change with a short message." : AppIconText.iOSUnsupported
    }

    private func choose(_ variant: AppIconVariant) {
        guard supportsAlternateIcons, variant != current, !isChanging else { return }
        isChanging = true
        failure = nil
        Task { @MainActor in
            defer { isChanging = false }
            do {
                try await UIApplication.shared.setAlternateIconName(variant.alternateIconName)
                current = variant
            } catch {
                // What iOS actually has, not what was asked for: a failed change leaves the old icon.
                current = AppIconVariant(alternateIconName: UIApplication.shared.alternateIconName)
                failure = AppIconText.iOSFailure(error.localizedDescription)
            }
        }
    }
}

/// One colourway: its preview, its name, and the white selection ring when it is the icon in use.
private struct AppIconChoice: View {
    let variant: AppIconVariant
    let isSelected: Bool
    let action: () -> Void

    @Environment(\.murmurTheme) private var theme
    @Environment(\.dynamicTypeSize) private var typeSize

    private let side: CGFloat = 58

    var body: some View {
        Button(action: action) {
            VStack(spacing: 8) {
                AppIconPreview(variant: variant)
                    .frame(width: side, height: side)
                    .overlay {
                        if isSelected {
                            SelectionRing(cornerRadius: side * 0.2237)
                        }
                    }
                    // Room for the 5pt outward selection ring so it never clips or crowds the label.
                    .padding(5)
                Text(variant.pickerTitle)
                    .murmurText(isSelected ? .micro : .footnote)
                    // `ink` and `inkQuiet` both hold on `raised`; `faint` would not.
                    .foregroundStyle(isSelected ? theme.palette.ink : theme.palette.inkQuiet)
                    .multilineTextAlignment(.center)
                    .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(AppIconText.accessibilityLabel(variant, selected: false))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}

/// A variant drawn as the Home Screen draws it: the tile under the system's rounded mask, with the
/// four bars at the board's proportions.
struct AppIconPreview: View {
    let variant: AppIconVariant

    var body: some View {
        Canvas { context, size in
            let side = min(size.width, size.height)
            let tile = CGRect(x: 0, y: 0, width: side, height: side)
            context.fill(
                Path(roundedRect: tile, cornerRadius: side * 0.2237, style: .continuous),
                with: .color(TokenColor(variant.tile).color)
            )
            let markSide = side * CGFloat(AppIconGeometry.markScale)
            let unit = markSide / 100
            let origin = (side - markSide) / 2
            // Points, not pixels, decide the cut here: at 58 pt the board's regular bars are right.
            for (index, bar) in AppIconGeometry.regular.enumerated() {
                let rect = CGRect(
                    x: origin + CGFloat(bar.x) * unit, y: origin + CGFloat(bar.y) * unit,
                    width: CGFloat(bar.width) * unit, height: CGFloat(bar.height) * unit
                )
                context.fill(
                    Path(roundedRect: rect, cornerRadius: CGFloat(bar.cornerRadius) * unit),
                    with: .color(TokenColor(variant.bars[index]).color)
                )
            }
        }
        .accessibilityHidden(true)
    }
}
