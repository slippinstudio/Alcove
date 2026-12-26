import AlcoveCore
import AppKit

@MainActor
protocol PortalWindowPresenting: AnyObject {
    var isUserPlacementInteractionActive: Bool { get }
    var isCollapsed: Bool { get }
    var presentedFrame: NSRect? { get }
    var onActivationRequested: (() -> Void)? { get set }
    var onToggleCollapse: (() -> Void)? { get set }
    var onExpandRequested: ((@escaping @MainActor (Bool) -> Void) -> Void)? { get set }
    var onUserPlacementCommit: ((NSRect) -> Void)? { get set }
    var onUserResizeCommit: ((NSRect, GridCapacity) -> Void)? { get set }
    var onUserPlacementInteractionCancelled: (() -> Void)? { get set }
    var onSelectTab: ((FolderTabID) -> Void)? { get set }
    var onAddTab: (() -> Void)? { get set }
    var onCloseTab: ((FolderTabID) -> Void)? { get set }
    var onMoveTab: ((FolderTabID, Int) -> Void)? { get set }
    var onLocateFolder: ((FolderTabID) -> Void)? { get set }
    var onRemovePortal: (() -> Void)? { get set }
    var onSetPinned: ((Bool) -> Void)? { get set }
    var onSetSortOrder: ((PortalSortOrder) -> Void)? { get set }
    var onSetTint: ((PortalTint) -> Void)? { get set }
    func present()
    func hide()
    func setForeground(_ isForeground: Bool)
    func setCollapsed(_ isCollapsed: Bool)
    func updatePortal(_ portal: Portal)
    func updateAppearance(_ appearance: PortalAppearancePreferences)
    func configureUserPlacementConstraints(
        constrainDrag: @escaping (NSRect, NSRect, NSPoint) -> NSRect,
        isValidFrame: @escaping (NSRect) -> Bool
    )
    func reloadSelectedFolder()
    func showPortalSettings()
    func confirmPortalRemoval()
    func applySystemPlacement(frame: NSRect, animated: Bool, useAnimationContext: Bool) -> Bool
    func close()
}

extension PortalWindowPresenting {
    func applySystemPlacement(frame: NSRect) -> Bool {
        applySystemPlacement(frame: frame, animated: false, useAnimationContext: false)
    }

    func applySystemPlacement(frame: NSRect, animated: Bool) -> Bool {
        applySystemPlacement(frame: frame, animated: animated, useAnimationContext: false)
    }
}

@MainActor
protocol PortalWindowBuilding: AnyObject {
    func makeWindow(for portal: Portal) -> any PortalWindowPresenting
}

@MainActor
final class PortalWindowFactory: PortalWindowBuilding {
    func makeWindow(for portal: Portal) -> any PortalWindowPresenting {
        return PortalWindowController(
            portal: portal,
            loadingCoordinator: FolderLoadingCoordinator(),
            initialFrame: portal.frame
        )
    }
}
