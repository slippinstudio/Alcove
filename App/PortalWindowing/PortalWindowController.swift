import AppKit
import AlcoveCore

@MainActor
final class PortalWindowController: NSWindowController, PortalWindowPresenting {
    var isUserPlacementInteractionActive: Bool {
        (window as? PortalWindow)?.isUserPlacementInteractionActive ?? false
    }

    var isCollapsed: Bool {
        portalViewController.isCollapsed
    }

    var presentedFrame: NSRect? { window?.frame }

    var onActivationRequested: (() -> Void)?
    var onToggleCollapse: (() -> Void)?
    var onExpandRequested: ((@escaping @MainActor (Bool) -> Void) -> Void)?
    var onUserPlacementCommit: ((NSRect) -> Void)?
    var onUserResizeCommit: ((NSRect, GridCapacity) -> Void)?
    var onUserPlacementInteractionCancelled: (() -> Void)?
    var onSelectTab: ((FolderTabID) -> Void)? {
        didSet { portalViewController.onSelectTab = onSelectTab }
    }
    var onAddTab: (() -> Void)? {
        didSet { portalViewController.onAddTab = onAddTab }
    }
    var onCloseTab: ((FolderTabID) -> Void)? {
        didSet { portalViewController.onCloseTab = onCloseTab }
    }
    var onMoveTab: ((FolderTabID, Int) -> Void)? {
        didSet { portalViewController.onMoveTab = onMoveTab }
    }
    var onLocateFolder: ((FolderTabID) -> Void)? {
        didSet { portalViewController.onLocateFolderRequested = onLocateFolder }
    }
    var onRemovePortal: (() -> Void)? {
        didSet { portalViewController.onRemovePortal = onRemovePortal }
    }
    var onSetPinned: ((Bool) -> Void)? {
        didSet { portalViewController.onSetPinned = onSetPinned }
    }
    var onSetSortOrder: ((PortalSortOrder) -> Void)? {
        didSet { portalViewController.onSetSortOrder = onSetSortOrder }
    }
    var onSetTint: ((PortalTint) -> Void)? {
        didSet { portalViewController.onSetTint = onSetTint }
    }
    private let portalViewController: PortalViewController
    private let quickLookIntegration: QuickLookIntegration
    private var iconLayout: PortalIconLayout
    private var gridCapacity: GridCapacity
    private var pendingResizeCapacity: GridCapacity?

    init(
        portal: Portal,
        loadingCoordinator: FolderLoadingCoordinator,
        initialFrame: NSRect? = nil,
        strategy: PortalWindowStrategy = .developmentDefault,
        quickLookIntegration: QuickLookIntegration = QuickLookIntegration()
    ) {
        self.quickLookIntegration = quickLookIntegration
        iconLayout = portal.iconLayout
        gridCapacity = portal.gridCapacity
        portalViewController = PortalViewController(
            portal: portal,
            loadingCoordinator: loadingCoordinator
        )
        let window = PortalWindow(
            contentRect: initialFrame ?? NSRect(x: 0, y: 0, width: 560, height: 480),
            strategy: strategy,
            contentViewController: portalViewController,
            dragRegionHeight: PortalViewController.tabBarHeight
        )
        Self.applyMinimumSize(
            for: portal.iconLayout,
            isCollapsed: portal.isCollapsed,
            to: window
        )
        if let initialFrame {
            window.setFrame(initialFrame, display: false)
        }
        window.setPinned(portal.isPinned)
        window.setCollapsed(portal.isCollapsed)
        window.title = portal.selectedTab?.folderURL.lastPathComponent
            ?? NSLocalizedString("portal.empty.title", comment: "Empty portal window title")
        super.init(window: window)
        shouldCascadeWindows = false
        window.delegate = self
        window.onActivationRequested = { [weak self] in
            self?.onActivationRequested?()
        }
        window.onToggleCollapse = { [weak self] in
            self?.onToggleCollapse?()
        }
        portalViewController.onExpandRequested = { [weak self] completion in
            guard let self, let onExpandRequested = self.onExpandRequested else {
                completion(true)
                return
            }
            onExpandRequested(completion)
        }
        window.onUserPlacementCommit = { [weak self] frame in
            self?.onUserPlacementCommit?(frame)
        }
        window.onUserResizeCommit = { [weak self] frame in
            guard let self, let capacity = self.pendingResizeCapacity else { return }
            self.gridCapacity = capacity
            self.pendingResizeCapacity = nil
            self.onUserResizeCommit?(frame, capacity)
        }
        window.onUserPlacementInteractionCancelled = { [weak self] in
            guard let self else { return }
            self.pendingResizeCapacity = nil
            self.portalViewController.previewGridCapacity(self.gridCapacity)
            self.portalViewController.hideResizeCapacityPreview()
            self.onUserPlacementInteractionCancelled?()
        }
        portalViewController.onQuickLookRequested = { [weak quickLookIntegration] urls in
            quickLookIntegration?.handleSpace(for: urls)
        }
        portalViewController.onQuickLookSelectionChanged = { [weak quickLookIntegration] urls in
            quickLookIntegration?.updateSelection(urls)
        }
        portalViewController.onSelectionInvalidated = { [weak quickLookIntegration] in
            quickLookIntegration?.invalidateSelection()
        }
        quickLookIntegration.install(in: window)
        if initialFrame == nil {
            window.center()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    func present() {
        if let window {
            quickLookIntegration.installIfNeeded(in: window)
        }
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }

    func hide() {
        window?.orderOut(nil)
    }

    func setForeground(_ isForeground: Bool) {
        (window as? PortalWindow)?.setForeground(isForeground)
    }

    func setCollapsed(_ isCollapsed: Bool) {
        if isCollapsed {
            pendingResizeCapacity = nil
            portalViewController.hideResizeCapacityPreview()
        }
        portalViewController.setCollapsed(isCollapsed)
        if let window {
            Self.applyMinimumSize(for: iconLayout, isCollapsed: isCollapsed, to: window)
        }
        (window as? PortalWindow)?.setCollapsed(isCollapsed)
    }

    func updatePortal(_ portal: Portal) {
        iconLayout = portal.iconLayout
        gridCapacity = portal.gridCapacity
        portalViewController.updatePortal(portal)
        if let window {
            Self.applyMinimumSize(for: portal.iconLayout, isCollapsed: isCollapsed, to: window)
        }
        (window as? PortalWindow)?.setPinned(portal.isPinned)
        window?.title = portal.selectedTab?.folderURL.lastPathComponent
            ?? NSLocalizedString("portal.empty.title", comment: "Empty portal window title")
    }

    private static func applyMinimumSize(
        for iconLayout: PortalIconLayout,
        isCollapsed: Bool,
        to window: NSWindow
    ) {
        let minimumContent = PortalViewController.minimumContentSize(for: iconLayout)
        let targetMinSize = isCollapsed
            ? NSSize(width: minimumContent.width, height: PortalViewController.tabBarHeight)
            : minimumContent
        window.minSize = targetMinSize
        window.contentMinSize = targetMinSize
    }

    func reloadSelectedFolder() {
        portalViewController.reloadSelectedFolder()
    }

    func showPortalSettings() {
        portalViewController.showSettingsWindow()
    }

    func confirmPortalRemoval() {
        portalViewController.confirmPortalRemoval()
    }

    func updateAppearance(_ appearance: PortalAppearancePreferences) {
        portalViewController.updateAppearance(appearance)
        (window as? PortalWindow)?.updateAppearance(appearance)
    }

    func configureUserPlacementConstraints(
        constrainDrag: @escaping (NSRect, NSRect, NSPoint) -> NSRect,
        isValidFrame: @escaping (NSRect) -> Bool
    ) {
        guard let portalWindow = window as? PortalWindow else { return }
        portalWindow.constrainUserDragFrame = constrainDrag
        portalWindow.isValidUserPlacement = isValidFrame
    }

    func applySystemPlacement(
        frame: NSRect,
        animated: Bool,
        useAnimationContext: Bool
    ) -> Bool {
        guard let portalWindow = window as? PortalWindow else {
            return false
        }
        return portalWindow.applySystemPlacement(
            frame: frame,
            animated: animated,
            useAnimationContext: useAnimationContext
        )
    }
}

extension PortalWindowController: NSWindowDelegate {
    func windowWillClose(_ notification: Notification) {
        (window as? PortalWindow)?.cancelUserPlacementInteraction(notify: false)
        portalViewController.closeSettingsWindow()
        portalViewController.stopObservation()
        quickLookIntegration.detach()
    }

    func windowWillStartLiveResize(_ notification: Notification) {
        pendingResizeCapacity = nil
        guard let portalWindow = window as? PortalWindow,
              !portalWindow.isPerformingSystemPlacement else {
            return
        }
        portalWindow.beginUserResize()
    }

    func windowWillResize(
        _ sender: NSWindow,
        toFrameSize frameSize: NSSize
    ) -> NSSize {
        guard let preview = capacityPreview(for: sender, frameSize: frameSize) else {
            return frameSize
        }
        applyLiveResizePreview(preview)
        let snappedContentSize = PortalViewController.contentSize(
            for: preview.capacity,
            iconLayout: iconLayout
        )
        return sender.frameRect(
            forContentRect: NSRect(origin: .zero, size: snappedContentSize)
        ).size
    }

    func windowDidResize(_ notification: Notification) {
        guard let portalWindow = window as? PortalWindow,
              portalWindow.enforceLiveResizeConstraint(),
              let preview = capacityPreview(
                  for: portalWindow,
                  frameSize: portalWindow.frame.size
              ) else {
            return
        }
        applyLiveResizePreview(preview)
    }

    private func capacityPreview(
        for window: NSWindow,
        frameSize: NSSize
    ) -> GridCapacityPreview? {
        let proposedContentSize = window.contentRect(
            forFrameRect: NSRect(origin: .zero, size: frameSize)
        ).size
        guard proposedContentSize.width.isFinite,
              proposedContentSize.height.isFinite else {
            return nil
        }
        let metrics = GridMetrics(
            iconSize: iconLayout.iconSize,
            labelFontSize: iconLayout.textSize
        )
        let proposedGridSize = NSSize(
            width: proposedContentSize.width,
            height: max(0, proposedContentSize.height - PortalViewController.chromeHeight)
        )
        do {
            return try metrics.capacityPreview(for: proposedGridSize)
        } catch {
            assertionFailure("Finite AppKit resize geometry must produce a grid capacity: \(error)")
            return nil
        }
    }

    private func applyLiveResizePreview(_ preview: GridCapacityPreview) {
        pendingResizeCapacity = preview.capacity
        portalViewController.previewGridCapacity(preview.capacity)
        portalViewController.showResizeCapacityPreview(preview)
    }

    func windowDidEndLiveResize(_ notification: Notification) {
        guard let portalWindow = window as? PortalWindow,
              portalWindow.isUserResizeActive else {
            return
        }
        guard portalWindow.hasLiveResizeGeometryChanged else {
            pendingResizeCapacity = nil
            portalWindow.endUserResize()
            portalViewController.previewGridCapacity(gridCapacity)
            portalViewController.hideResizeCapacityPreview()
            return
        }
        _ = windowWillResize(portalWindow, toFrameSize: portalWindow.frame.size)
        if let pendingResizeCapacity {
            let snappedSize = PortalViewController.contentSize(
                for: pendingResizeCapacity,
                iconLayout: iconLayout
            )
            let contentSize = portalWindow.contentRect(forFrameRect: portalWindow.frame).size
            if snappedSize != contentSize {
                portalWindow.setContentSize(snappedSize)
            }
        }
        portalWindow.endUserResize()
        portalViewController.hideResizeCapacityPreview()
    }
}
