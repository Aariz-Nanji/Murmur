import Foundation

/// The colours of a Design D button, enabled and disabled, as values.
///
/// A disabled button used to be the enabled one at 55% opacity, which left its label at about
/// 2.5:1 on its own fill. The label of a disabled button is still read (it names what the button
/// would do, and the reason it can't sits beside it), so each disabled face is a pair of solid
/// colours that reaches 4.5:1. `PastelButtonFaceTests` holds them to that.
public enum PastelButtonFace {

    public enum Kind: CaseIterable, Sendable {
        case primary, secondary, tertiary
    }

    /// Nil means no fill: the label sits on whatever is behind the button.
    public static func fill(_ kind: Kind) -> HexColor? {
        switch kind {
        case .primary: return PastelToken.white
        case .secondary: return PastelToken.control
        case .tertiary: return nil
        }
    }

    public static func label(_ kind: Kind) -> HexColor {
        switch kind {
        case .primary: return PastelToken.inkOnCard
        case .secondary: return PastelToken.textPrimary
        case .tertiary: return PastelToken.textSecondary
        }
    }

    /// Primary goes from white to the quiet grey and keeps its ink label (6.83:1). Secondary
    /// keeps its fill; only the label steps down.
    public static func disabledFill(_ kind: Kind) -> HexColor? {
        switch kind {
        case .primary: return PastelToken.textQuiet
        case .secondary: return PastelToken.control
        case .tertiary: return nil
        }
    }

    /// Secondary takes tertiary grey (5.47:1 on `#3B3B3B`), not quiet, which is 4.44:1 there.
    public static func disabledLabel(_ kind: Kind) -> HexColor {
        switch kind {
        case .primary: return PastelToken.inkOnCard
        case .secondary: return PastelToken.textTertiary
        case .tertiary: return PastelToken.textQuiet
        }
    }

    /// What a button with no fill may sit on.
    public static let grounds: [HexColor] = [PastelToken.charcoal, PastelToken.sidebar, PastelToken.raised]
}
