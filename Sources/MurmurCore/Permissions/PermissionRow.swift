import Foundation

/// Where one permission stands, in the words a person needs.
public enum PermissionCondition: Equatable, Sendable {
    case allowed
    /// macOS has never asked. Only the microphone and Input Monitoring can tell this apart from
    /// `notAllowed`; the other two read a plain yes or no.
    case notAsked
    /// Said no, turned off later, or never turned on. Only System Settings can change it now.
    case notAllowed
    /// Turned on in System Settings, but macOS applies it when Murmur next starts.
    case needsRestart
    /// Screen Time or device management decides. Nothing Murmur or the user can open fixes it.
    case restricted

    /// The status word on a Settings row.
    public var statusText: String {
        switch self {
        case .allowed: return "Allowed"
        case .notAsked, .notAllowed: return "Not allowed"
        case .needsRestart: return "Needs restart"
        case .restricted: return "Restricted"
        }
    }

    public var statusSymbol: String {
        switch self {
        case .allowed: return "checkmark.circle.fill"
        case .notAsked, .notAllowed: return "circle.dashed"
        case .needsRestart: return "arrow.clockwise.circle"
        case .restricted: return "lock"
        }
    }

    /// Whether the permission works in this running copy of Murmur.
    public var isEffective: Bool { self == .allowed }
}

/// A button beside a permission.
public enum PermissionAction: Equatable, Sendable {
    /// Open the exact System Settings pane.
    case takeMeThere
    /// Show macOS's own prompt. Only while macOS has never asked.
    case askSystem
    /// Quit and start Murmur again, so a permission granted while it ran takes effect.
    case quitAndReopen

    public var title: String {
        switch self {
        case .takeMeThere: return "Take me there"
        case .askSystem: return "Allow"
        case .quitAndReopen: return "Quit & Reopen Murmur"
        }
    }

    /// The button's label beside `pane`. Only "Allow" names the permission; "Take me there" is
    /// always exactly that.
    public func title(for pane: PrivacyPane) -> String {
        self == .askSystem ? "Allow \(pane.title)" : title
    }
}

/// Anything that can say where each permission stands: `PermissionsManager` in the app, a fixed
/// table in the tests.
@MainActor
public protocol PermissionStateProviding: AnyObject {
    func condition(of pane: PrivacyPane) -> PermissionCondition
}

/// What a permission row shows, worked out with no view and no TCC in it.
public struct PermissionRowModel: Equatable, Sendable, Identifiable {
    public let pane: PrivacyPane
    public let condition: PermissionCondition

    public var id: PrivacyPane { pane }
    public var title: String { pane.title }
    public var why: String { pane.why }
    public var statusText: String { condition.statusText }
    public var actions: [PermissionAction] { Self.actions(for: pane, condition: condition) }

    public init(pane: PrivacyPane, condition: PermissionCondition) {
        self.pane = pane
        self.condition = condition
    }

    @MainActor
    public init(pane: PrivacyPane, provider: any PermissionStateProviding) {
        self.init(pane: pane, condition: provider.condition(of: pane))
    }

    /// Every row, in the order onboarding asks.
    @MainActor
    public static func all(from provider: any PermissionStateProviding) -> [PermissionRowModel] {
        PrivacyPane.allCases.map { PermissionRowModel(pane: $0, provider: provider) }
    }

    /// The buttons for one permission, most useful first.
    ///
    /// - Allowed or restricted: none. There is nothing to do, or nothing that can be done.
    /// - Needs restart: only Quit & Reopen. Opening System Settings again would only show a switch
    ///   that is already on.
    /// - Not allowed: Take me there.
    /// - Never asked: the microphone asks macOS, which is the only way to put Murmur in its list,
    ///   and sending someone to an empty list would be no help. Input Monitoring asks too, and
    ///   also offers the pane, because macOS often leaves an ad-hoc signed app out of that list.
    public static func actions(for pane: PrivacyPane, condition: PermissionCondition) -> [PermissionAction] {
        switch condition {
        case .allowed, .restricted:
            return []
        case .needsRestart:
            return [.quitAndReopen]
        case .notAllowed:
            return [.takeMeThere]
        case .notAsked:
            return pane == .microphone ? [.askSystem] : [.askSystem, .takeMeThere]
        }
    }
}
