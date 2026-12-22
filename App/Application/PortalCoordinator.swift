import AlcoveCore
import AppKit

@MainActor
protocol PortalCoordinating: AnyObject {
    func restorePortals() async throws
    func createPortal(
        for folderURL: URL?,
        frame: NSRect?,
        gridCapacity: GridCapacity,
        iconLayout: PortalIconLayout
    ) async throws
    func stop()
    func deactivatePortal()
    func prepareForTermination() async
}

@MainActor
final class PortalCoordinator: PortalCoordinating, PanelPositionRepairing {
    private let locationValidator: FolderLocationValidator
    private let layoutImporter: PortalLayoutImporter
    private let store: any PortalStoring
    private let windowFactory: any PortalWindowBuilding
    private let tabFolderPicker: any FolderPicking
    private let errorPresenter: any PortalCreationErrorPresenting
    private let persistenceErrorPresenter: any PortalPersistenceErrorPresenting
    private let lastTabRemovalConfirmer: any LastTabRemovalConfirming
    private let displaySnapshotProvider: DisplayPlacementObserver.SnapshotProvider
    private let displayNotificationCenter: NotificationCenter
    private var portalAppearance: PortalAppearancePreferences
    private var windows: [PortalID: any PortalWindowPresenting] = [:]
    private var foregroundPortalID: PortalID?
    private var spacingLayoutBaseFrames: [PortalID: NSRect] = [:]
    private var placementSessions: [PortalID: PlacementSession] = [:]
    private var deferredTopologyPortals = Set<PortalID>()
    private var spacingLayoutNeedsRetry = false
    private var lastDisplaySnapshot: DisplaySnapshot?
    private var pendingUserPlacements: [PortalID: PendingUserPlacement] = [:]
    private var pendingPlacementAttempts: [PortalID: UInt64] = [:]
    private var nextUserPlacementGeneration: UInt64 = 0
    private var mutationTail: Task<Void, Never>?
    private var mutationGeneration: UInt64 = 0
    private var pendingMutationCount = 0
    private var folderSelectionTask: Task<Void, Never>?
    private var tabMutationTasks: [UUID: Task<Void, Never>] = [:]
    private var hasLoadedPersistentState = false
    private(set) var portalStates: [Portal] = []
    private(set) var persistenceError: Error?
    private(set) var displayError: Error?
    var onPortalsChanged: (([PortalMenuEntry]) -> Void)? {
        didSet { publishPortalMenu() }
    }
    private lazy var displayObserver = DisplayPlacementObserver(
        center: displayNotificationCenter,
        snapshotProvider: displaySnapshotProvider,
        eventHandler: { [weak self] result in
            self?.reconcileDisplayTopology(result)
        }
    )

    init(
        locationValidator: FolderLocationValidator = FolderLocationValidator(),
        store: (any PortalStoring)? = nil,
        windowFactory: any PortalWindowBuilding = PortalWindowFactory(),
        tabFolderPicker: any FolderPicking = OpenPanelFolderPicker(),
        errorPresenter: any PortalCreationErrorPresenting = PortalCreationErrorPresenter(),
        persistenceErrorPresenter: any PortalPersistenceErrorPresenting = PortalPersistenceErrorPresenter(),
        lastTabRemovalConfirmer: any LastTabRemovalConfirming = LastTabRemovalConfirmer(),
        portalAppearance: PortalAppearancePreferences = .defaults,
        displayNotificationCenter: NotificationCenter = .default,
        displaySnapshotProvider: @escaping DisplayPlacementObserver.SnapshotProvider = {
            DisplaySnapshot.captureResult()
        }
    ) {
        self.locationValidator = locationValidator
        layoutImporter = PortalLayoutImporter(locationValidator: locationValidator)
        self.store = store ?? PortalStore(
            legacyDisplayResolver: SystemLegacyDisplayResolver(),
            globalIconSize: portalAppearance.iconSize,
            globalBackgroundStyle: portalAppearance.backgroundStyle
        )
        self.windowFactory = windowFactory
        self.tabFolderPicker = tabFolderPicker
        self.errorPresenter = errorPresenter
        self.persistenceErrorPresenter = persistenceErrorPresenter
        self.lastTabRemovalConfirmer = lastTabRemovalConfirmer
        self.portalAppearance = portalAppearance
        self.displayNotificationCenter = displayNotificationCenter
        self.displaySnapshotProvider = displaySnapshotProvider
    }

    func restorePortals() async throws {
        try await performMutation { [weak self] in
            guard let self else { return }
            let storedPortals = try await store.load()
            let currentSnapshot = try? displaySnapshotProvider().get()
            let restoredSizePlan: [PortalID: NSRect]?
            if let currentSnapshot {
                let reflowablePortals = storedPortals.filter {
                    currentSnapshot.display(with: $0.placement.homeDisplay) != nil
                }
                if reflowablePortals.contains(where: {
                    Self.needsIconSizeResnap($0, targetIconSize: portalAppearance.iconSize)
                }) {
                    restoredSizePlan = portalIconSizeLayoutPlan(
                        snapshot: currentSnapshot,
                        iconSize: portalAppearance.iconSize,
                        spacing: portalAppearance.spacing.points,
                        portals: reflowablePortals,
                        referenceFrames: Dictionary(
                            uniqueKeysWithValues: reflowablePortals.map { ($0.id, $0.frame) }
                        ),
                        preserveHomeDisplay: true
                    )
                } else {
                    restoredSizePlan = nil
                }
            } else {
                restoredSizePlan = nil
            }
            var portals = storedPortals
            for index in portals.indices {
                let resnapNeeded = Self.needsIconSizeResnap(
                    portals[index],
                    targetIconSize: portalAppearance.iconSize
                )
                if portals[index].iconSize != portalAppearance.iconSize {
                    portals[index].updateIconSize(portalAppearance.iconSize)
                }
                portals[index].updateBackgroundStyle(portalAppearance.backgroundStyle)
                if let frame = restoredSizePlan?[portals[index].id],
                   let currentSnapshot,
                   let display = currentSnapshot.display(with: portals[index].placement.homeDisplay) {
                    if frame != portals[index].frame {
                        try portals[index].recordUserPlacement(frame: frame, display: display)
                    }
                } else if resnapNeeded {
                    portals[index] = try portalSnappingFrame(
                        portals[index],
                        currentSnapshot: currentSnapshot
                    )
                }
            }
            if portals != storedPortals {
                try await store.save(portals)
            }
            portalStates = portals
            hasLoadedPersistentState = true
            publishPortalMenu()
            displayObserver.start()
            applyDisplayTopology(displaySnapshotProvider())
        }
    }

    func createPortal(
        for folderURL: URL?,
        frame: NSRect? = nil,
        gridCapacity: GridCapacity = .minimum,
        iconLayout: PortalIconLayout = .fixed(.medium)
    ) async throws {
        let iconLayout = PortalIconLayout.fixed(portalAppearance.iconSize)
        let validatedFolderURL: URL?
        if let folderURL {
            validatedFolderURL = try await locationValidator.validate(folderURL)
        } else {
            validatedFolderURL = nil
        }
        try Task.checkCancellation()
        try await performMutation { [weak self] in
            guard let self else { return }
            guard hasLoadedPersistentState else {
                throw PortalCoordinatorError.persistentStateNotLoaded
            }
            let snapshot = try currentDisplaySnapshot()
            let requestedFrame = frame ?? Self.defaultFrame(on: snapshot.primaryDescriptor)
            let display = snapshot.primaryDescriptor
            let initialFrame = Self.frameFittingCapacity(
                requestedFrame,
                iconLayout: iconLayout,
                visibleFrame: display.visibleFrame,
                gridCapacity: gridCapacity,
                spacing: portalAppearance.spacing.points
            )
            guard try isValidPortalFrame(
                initialFrame,
                in: snapshot,
                excluding: nil
            ) else {
                throw PortalCoordinatorError.placementUnavailable
            }
            let portal: Portal
            if let validatedFolderURL {
                portal = try Portal(
                    folderURL: validatedFolderURL,
                    frame: initialFrame,
                    display: display,
                    iconLayout: iconLayout,
                    backgroundStyle: portalAppearance.backgroundStyle,
                    gridCapacity: gridCapacity
                )
            } else {
                portal = try Portal(
                    frame: initialFrame,
                    display: display,
                    iconLayout: iconLayout,
                    backgroundStyle: portalAppearance.backgroundStyle,
                    gridCapacity: gridCapacity
                )
            }
            let updatedPortals = portalStates + [portal]
            try await store.save(updatedPortals)
            portalStates = updatedPortals
            publishPortalMenu()
            applyDisplayTopology(displaySnapshotProvider())
        }
    }

    func waitForPersistenceForTesting() async {
        await waitForMutationQuiescence()
    }

    func waitForTabMutationForTesting() async {
        await waitForTabTasks()
    }

    @discardableResult
    func updatePortalAppearance(_ appearance: PortalAppearancePreferences) -> Bool {
        let appearance = PortalAppearancePreferences(
            iconSize: appearance.iconSize,
            backgroundStyle: appearance.backgroundStyle,
            surfaceStyle: appearance.surfaceStyle,
            cornerRadius: appearance.cornerRadius,
            spacing: appearance.spacing,
            shadowEnabled: appearance.shadowEnabled
        )
        guard pendingMutationCount == 0,
              pendingUserPlacements.isEmpty,
              !windows.values.contains(where: \.isUserPlacementInteractionActive),
              case .success(let snapshot) = displaySnapshotProvider() else {
            return false
        }
        let spacingChanged = portalAppearance.spacing != appearance.spacing
        let spacingPlan: [PortalID: NSRect]?
        let iconSizeChanged = portalAppearance.iconSize != appearance.iconSize
        if spacingChanged, !iconSizeChanged {
            guard let plan = portalSpacingLayoutPlan(
                      snapshot: snapshot,
                      spacing: appearance.spacing.points
                  ) else {
                return false
            }
            spacingPlan = plan
        } else {
            spacingPlan = nil
        }

        let sizePlan: [PortalID: NSRect]?
        if iconSizeChanged {
            guard let plan = portalIconSizeLayoutPlan(
                snapshot: snapshot,
                iconSize: appearance.iconSize,
                spacing: appearance.spacing.points
            ) else {
                return false
            }
            sizePlan = plan
        } else {
            sizePlan = nil
        }

        var updatedPortals = portalStates
        do {
            for index in updatedPortals.indices {
                updatedPortals[index].updateBackgroundStyle(appearance.backgroundStyle)
                guard iconSizeChanged else { continue }
                updatedPortals[index].updateIconSize(appearance.iconSize)
                updatedPortals[index] = try portalSnappingFrame(
                    updatedPortals[index],
                    currentSnapshot: snapshot
                )
            }
            if iconSizeChanged, let sizePlan {
                let gap = appearance.spacing.points
                let primaryIndices = updatedPortals.indices.filter {
                    updatedPortals[$0].placement.homeDisplay == snapshot.primaryDisplay
                }
                var hasPrimaryConflict = false
                for leftPosition in primaryIndices.indices where !hasPrimaryConflict {
                    let first = updatedPortals[primaryIndices[leftPosition]].frame
                    for rightPosition in (leftPosition + 1)..<primaryIndices.count {
                        let second = updatedPortals[primaryIndices[rightPosition]].frame
                        if first.maxX + gap > second.minX
                            && second.maxX + gap > first.minX
                            && first.maxY + gap > second.minY
                            && second.maxY + gap > first.minY {
                            hasPrimaryConflict = true
                            break
                        }
                    }
                }
                if hasPrimaryConflict {
                    for index in primaryIndices {
                        if let frame = sizePlan[updatedPortals[index].id],
                           frame != updatedPortals[index].frame {
                            try updatedPortals[index].recordUserPlacement(
                                frame: frame,
                                display: snapshot.primaryDescriptor
                            )
                        }
                    }
                }
            }
        } catch {
            return false
        }

        portalAppearance = appearance
        portalStates = updatedPortals
        for portal in portalStates {
            windows[portal.id]?.updatePortal(portal)
            if iconSizeChanged {
                placementSessions[portal.id] = try? placementSession(for: portal)
            }
        }
        for window in windows.values {
            window.updateAppearance(appearance)
        }
        if let framePlan = sizePlan ?? spacingPlan {
            applyPortalSpacingLayout(framePlan, animated: true)
            for (portalID, frame) in framePlan {
                spacingLayoutBaseFrames[portalID] = frame
            }
        }
        return true
    }

    func occupiedPortalFrames() -> [NSRect] {
        runtimePortalFrames(excluding: nil)
    }

    func exportablePortals() -> [Portal] {
        guard case .success(let snapshot) = displaySnapshotProvider() else {
            return portalStates
        }
        let primary = snapshot.primaryDescriptor
        return portalStates.map { portal in
            guard let runtimeFrame = spacingLayoutBaseFrames[portal.id]
                ?? windows[portal.id]?.presentedFrame,
                  runtimeFrame != portal.frame else {
                return portal
            }
            var copy = portal
            try? copy.recordUserPlacement(frame: runtimeFrame, display: primary)
            return copy
        }
    }

    func repairPanelPositions() async throws -> Int {
        var repairedCount = 0
        try await performMutation { [weak self] in
            guard let self else { return }
            guard hasLoadedPersistentState else {
                throw PortalCoordinatorError.persistentStateNotLoaded
            }
            guard pendingUserPlacements.isEmpty,
                  !windows.values.contains(where: \.isUserPlacementInteractionActive) else {
                throw PortalCoordinatorError.layoutRepairBusy
            }

            let snapshot = try currentDisplaySnapshot()
            let primary = snapshot.primaryDescriptor
            let missingWindowIDs = portalStates.compactMap { portal in
                windows[portal.id] == nil ? portal.id : nil
            }
            if !missingWindowIDs.isEmpty {
                applyDisplayTopology(.success(snapshot))
                guard missingWindowIDs.allSatisfy({ windows[$0] != nil }) else {
                    throw PortalCoordinatorError.placementUnavailable
                }
                repairedCount += missingWindowIDs.count
            }
            let currentFrames = portalStates.map { portal in
                windows[portal.id]?.presentedFrame ?? portal.frame
            }
            let fixedIndices = try PrimaryDisplayLayout.containedIndices(
                in: currentFrames,
                visibleFrame: primary.visibleFrame,
                minimumGap: portalAppearance.spacing.points
            )
            guard fixedIndices.count != currentFrames.count else {
                lastDisplaySnapshot = snapshot
                return
            }

            var candidates = currentFrames
            for index in candidates.indices where !fixedIndices.contains(index) {
                let sourceDisplay = try LegacyFrameDisplayResolver.resolve(
                    frame: currentFrames[index],
                    in: snapshot
                )
                candidates[index] = try PrimaryDisplayLayout.projectTopLeft(
                    frame: currentFrames[index],
                    from: sourceDisplay.visibleFrame,
                    to: primary.visibleFrame
                )
            }
            let repairedFrames = try PrimaryDisplayLayout.repairOverflow(
                candidateFrames: candidates,
                fixedIndices: fixedIndices,
                visibleFrame: primary.visibleFrame,
                minimumGap: portalAppearance.spacing.points,
                minimumExposedHeight: PortalViewController.tabBarHeight
            )
            let repairedIndices = repairedFrames.indices.filter {
                !fixedIndices.contains($0)
            }
            guard repairedIndices.allSatisfy({ index in
                windows[portalStates[index].id] != nil
            }) else {
                throw PortalCoordinatorError.placementUnavailable
            }

            var updatedPortals = portalStates
            for index in repairedIndices {
                try updatedPortals[index].recordUserPlacement(
                    frame: repairedFrames[index],
                    display: primary
                )
            }
            try await store.save(updatedPortals)

            portalStates = updatedPortals
            var appliedEveryRepair = true
            for index in portalStates.indices {
                let portal = portalStates[index]
                placementSessions[portal.id] = try placementSession(for: portal)
                if fixedIndices.contains(index) {
                    spacingLayoutBaseFrames[portal.id] = currentFrames[index]
                } else {
                    spacingLayoutBaseFrames[portal.id] = repairedFrames[index]
                    guard windows[portal.id]?.applySystemPlacement(
                        frame: repairedFrames[index],
                        animated: true
                    ) == true else {
                        appliedEveryRepair = false
                        deferredTopologyPortals.insert(portal.id)
                        continue
                    }
                    repairedCount += 1
                }
            }
            guard appliedEveryRepair else {
                spacingLayoutNeedsRetry = true
                reconcileDisplayTopology(displaySnapshotProvider())
                throw PortalCoordinatorError.layoutRepairBusy
            }
            lastDisplaySnapshot = snapshot
            displayError = nil
        }
        return repairedCount
    }

    func replaceLayout(with backup: AlcoveLayoutBackup) async throws {
        try await performMutation { [weak self] in
            guard let self else { return }
            guard hasLoadedPersistentState else {
                throw PortalCoordinatorError.persistentStateNotLoaded
            }
            guard pendingUserPlacements.isEmpty,
                  folderSelectionTask == nil,
                  !windows.values.contains(where: \.isUserPlacementInteractionActive) else {
                throw PortalCoordinatorError.layoutImportBusy
            }

            let snapshot = try currentDisplaySnapshot()
            let appearance = PortalAppearancePreferences(
                iconSize: backup.global.iconSize,
                backgroundStyle: backup.global.backgroundStyle,
                surfaceStyle: backup.global.surfaceStyle,
                cornerRadius: backup.global.cornerRadius,
                spacing: backup.global.spacing,
                shadowEnabled: backup.global.shadowEnabled
            )
            let importedPortals = try await layoutImporter.portals(
                from: backup,
                appearance: appearance,
                display: snapshot.primaryDescriptor
            )

            // Persistence is the transaction boundary. Runtime state remains untouched
            // unless the complete imported layout has validated and saved successfully.
            try await store.save(importedPortals)

            deactivatePortal()
            for window in windows.values {
                window.close()
            }
            windows.removeAll()
            placementSessions.removeAll()
            deferredTopologyPortals.removeAll()
            pendingUserPlacements.removeAll()
            pendingPlacementAttempts.removeAll()
            spacingLayoutBaseFrames.removeAll()
            spacingLayoutNeedsRetry = false
            portalAppearance = appearance
            portalStates = importedPortals
            publishPortalMenu()
            applyDisplayTopology(.success(snapshot))
        }
    }

    func stop() {
        deactivatePortal()
        displayObserver.stop()
    }

    func deactivatePortal() {
        guard let foregroundPortalID else { return }
        windows[foregroundPortalID]?.setForeground(false)
        self.foregroundPortalID = nil
    }

    func prepareForTermination() async {
        displayObserver.stop()
        tabFolderPicker.cancel()
        folderSelectionTask?.cancel()
        for task in tabMutationTasks.values {
            task.cancel()
        }
        await waitForTabTasks()
        await waitForMutationQuiescence()
        if !pendingUserPlacements.isEmpty {
            applyDisplayTopology(displaySnapshotProvider())
            await waitForMutationQuiescence()
        }
    }

    func showPortal(_ portalID: PortalID) {
        guard let window = windows[portalID] else { return }
        activatePortal(portalID)
        NSApplication.shared.activate()
        window.present()
    }

    func hidePortal(_ portalID: PortalID) {
        if foregroundPortalID == portalID {
            deactivatePortal()
        }
        windows[portalID]?.hide()
    }

    func showPortalSettings(_ portalID: PortalID) {
        windows[portalID]?.showPortalSettings()
    }

    func confirmPortalRemoval(_ portalID: PortalID) {
        windows[portalID]?.confirmPortalRemoval()
    }

    func removePortal(_ portalID: PortalID) async {
        do {
            try await performMutation { [weak self] in
                guard let self,
                      let index = portalStates.firstIndex(where: { $0.id == portalID }) else {
                    return
                }
                var updatedPortals = portalStates
                updatedPortals.remove(at: index)
                try await store.save(updatedPortals)
                portalStates = updatedPortals
                windows.removeValue(forKey: portalID)?.close()
                removeRuntimeState(for: portalID)
                publishPortalMenu()
            }
            persistenceError = nil
        } catch {
            presentPersistenceError(error)
        }
    }

    private func portalSnappingFrame(
        _ portal: Portal,
        currentSnapshot: DisplaySnapshot?
    ) throws -> Portal {
        var portal = portal
        let homeEntry = portal.placement.homeEntry
        let rememberedHomeDisplay = DisplayDescriptor(
            identity: portal.placement.homeDisplay,
            visibleFrame: homeEntry.referenceVisibleFrame
        )
        // A current home descriptor can be unavailable during snapshot capture or
        // while disconnected; its durable placement must still accept the preference.
        let homeDisplay = currentSnapshot?.display(with: portal.placement.homeDisplay)
            ?? rememberedHomeDisplay
        let adjustedFrame = Self.frameFittingCapacity(
            portal.frame,
            iconLayout: portal.iconLayout,
            visibleFrame: homeDisplay.visibleFrame,
            gridCapacity: portal.gridCapacity,
            anchor: .topLeft
        )
        guard adjustedFrame != portal.frame else { return portal }
        try portal.recordUserPlacement(frame: adjustedFrame, display: homeDisplay)
        return portal
    }

    func setPinned(_ isPinned: Bool, for portalID: PortalID) async {
        do {
            try await performMutation { [weak self] in
                guard let self,
                      let index = portalStates.firstIndex(where: { $0.id == portalID }) else {
                    return
                }
                var portal = portalStates[index]
                portal.updatePinned(isPinned)
                try await commit(portal, at: index)
            }
            persistenceError = nil
        } catch {
            presentPersistenceError(error)
        }
    }

    func setSortOrder(_ sortOrder: PortalSortOrder, for portalID: PortalID) async {
        do {
            try await performMutation { [weak self] in
                guard let self,
                      let index = portalStates.firstIndex(where: { $0.id == portalID }) else {
                    return
                }
                var portal = portalStates[index]
                portal.updateSortOrder(sortOrder)
                try await commit(portal, at: index)
            }
            persistenceError = nil
        } catch {
            restorePortalPresentation(portalID)
            presentPersistenceError(error)
        }
    }

    func setTint(_ tint: PortalTint, for portalID: PortalID) async {
        do {
            try await performMutation { [weak self] in
                guard let self,
                      let index = portalStates.firstIndex(where: { $0.id == portalID }) else {
                    return
                }
                var portal = portalStates[index]
                portal.updateTint(tint)
                try await commit(portal, at: index)
            }
            persistenceError = nil
        } catch {
            restorePortalPresentation(portalID)
            presentPersistenceError(error)
        }
    }

    private func restorePortalPresentation(_ portalID: PortalID) {
        guard let portal = portalStates.first(where: { $0.id == portalID }) else { return }
        windows[portalID]?.updatePortal(portal)
    }

    private func activatePortal(_ portalID: PortalID) {
        guard foregroundPortalID != portalID,
              let window = windows[portalID] else { return }
        deactivatePortal()
        foregroundPortalID = portalID
        window.setForeground(true)
    }

    private func present(_ portal: Portal, transition: PlacementTransition) {
        placementSessions[portal.id] = transition.session
        let window = windowFactory.makeWindow(for: portal)
        // Restoring a key window is not a user request to lift it off the desktop.
        window.onActivationRequested = { [weak self] in
            self?.activatePortal(portal.id)
        }
        window.updateAppearance(portalAppearance)
        window.configureUserPlacementConstraints(
            constrainDrag: { [weak self] currentFrame, proposedFrame, pointer in
                self?.constrainedUserDragFrame(
                    currentFrame: currentFrame,
                    proposedFrame: proposedFrame,
                    pointer: pointer,
                    portalID: portal.id
                ) ?? currentFrame
            },
            isValidFrame: { [weak self] frame in
                self?.isValidUserFrame(frame, portalID: portal.id) ?? false
            }
        )
        window.onUserPlacementCommit = { [weak self] frame in
            self?.recordUserPlacement(frame, portalID: portal.id)
        }
        window.onUserResizeCommit = { [weak self] frame, gridCapacity in
            self?.recordUserPlacement(
                frame,
                gridCapacity: gridCapacity,
                portalID: portal.id
            )
        }
        window.onUserPlacementInteractionCancelled = { [weak self] in
            self?.retryDeferredTopology(for: portal.id)
        }
        window.onSelectTab = { [weak self] tabID in
            self?.startTabMutationTask {
                try await self?.selectTab(tabID, in: portal.id)
            }
        }
        window.onAddTab = { [weak self] in
            self?.startFolderSelectionTask {
                await self?.addTab(to: portal.id)
            }
        }
        window.onCloseTab = { [weak self] tabID in
            self?.startTabMutationTask {
                await self?.closeTab(tabID, in: portal.id)
            }
        }
        window.onMoveTab = { [weak self] tabID, targetIndex in
            self?.startTabMutationTask {
                try await self?.moveTab(tabID, to: targetIndex, in: portal.id)
            }
        }
        window.onLocateFolder = { [weak self] tabID in
            self?.startFolderSelectionTask {
                await self?.relocateTab(tabID, in: portal.id)
            }
        }
        window.onRemovePortal = { [weak self] in
            self?.startTabMutationTask {
                await self?.removePortal(portal.id)
            }
        }
        window.onSetPinned = { [weak self] isPinned in
            self?.startTabMutationTask {
                await self?.setPinned(isPinned, for: portal.id)
            }
        }
        window.onSetSortOrder = { [weak self] sortOrder in
            self?.startTabMutationTask {
                await self?.setSortOrder(sortOrder, for: portal.id)
            }
        }
        window.onSetTint = { [weak self] tint in
            self?.startTabMutationTask {
                await self?.setTint(tint, for: portal.id)
            }
        }
        windows[portal.id] = window
        if let directive = transition.directive {
            if window.applySystemPlacement(frame: directive.frame) {
                spacingLayoutBaseFrames[portal.id] = directive.frame
            } else {
                deferredTopologyPortals.insert(portal.id)
            }
        } else if let presentedFrame = window.presentedFrame {
            spacingLayoutBaseFrames[portal.id] = presentedFrame
        }
        window.present()
    }

    private func recordUserPlacement(
        _ frame: NSRect,
        gridCapacity: GridCapacity? = nil,
        portalID: PortalID
    ) {
        let snapshotResult = displaySnapshotProvider()
        nextUserPlacementGeneration += 1
        let pending = PendingUserPlacement(
            generation: nextUserPlacementGeneration,
            frame: frame,
            gridCapacity: gridCapacity
        )
        pendingUserPlacements[portalID] = pending
        pendingPlacementAttempts[portalID] = pending.generation
        enqueueUserPlacement(
            pending,
            portalID: portalID,
            snapshotResult: snapshotResult
        )
    }

    private func enqueueUserPlacement(
        _ pending: PendingUserPlacement,
        portalID: PortalID,
        snapshotResult: Result<DisplaySnapshot, DisplaySnapshotError>
    ) {
        enqueueMutation { [weak self] in
            guard let self else { return }
            guard let index = portalStates.firstIndex(where: { $0.id == portalID }) else {
                clearPendingUserPlacement(portalID: portalID, generation: pending.generation)
                return
            }
            var resolvedSnapshot: DisplaySnapshot?
            do {
                let displaySnapshot = try snapshotResult.get()
                resolvedSnapshot = displaySnapshot
                let display = displaySnapshot.primaryDescriptor
                var portal = portalStates[index]
                if let gridCapacity = pending.gridCapacity {
                    portal.updateGridCapacity(gridCapacity)
                }
                let captured = try PlacementGeometry.capture(
                    windowFrame: pending.frame,
                    visibleFrame: display.visibleFrame
                )
                let snappedFrame = try PlacementGeometry.restore(
                    record: captured,
                    currentVisibleFrame: display.visibleFrame,
                    gridSpacing: placementGridSpacing(for: portal)
                )
                let committedFrame: NSRect
                if try isValidPortalFrame(
                    snappedFrame,
                    in: displaySnapshot,
                    excluding: portalID
                ) {
                    committedFrame = snappedFrame
                } else if try isValidPortalFrame(
                    pending.frame,
                    in: displaySnapshot,
                    excluding: portalID
                ) {
                    // Grid snapping can push a boundary-flush drag past the edge gap.
                    committedFrame = pending.frame
                } else {
                    clearPendingUserPlacement(
                        portalID: portalID,
                        generation: pending.generation
                    )
                    throw PortalCoordinatorError.placementUnavailable
                }
                try portal.recordUserPlacement(frame: committedFrame, display: display)
                var updatedPortals = portalStates
                updatedPortals[index] = portal
                try await store.save(updatedPortals)
                portalStates = updatedPortals
                placementSessions[portalID] = try placementSession(for: portal)
                spacingLayoutBaseFrames[portalID] = committedFrame
                clearPendingUserPlacement(portalID: portalID, generation: pending.generation)
                displayError = nil
            } catch {
                clearPendingPlacementAttempt(portalID: portalID, generation: pending.generation)
                if error is DisplaySnapshotError
                    || error is PlacementError
                    || error is PortalError {
                    displayError = error
                    return
                }
                if let resolvedSnapshot {
                    clearPendingUserPlacement(
                        portalID: portalID,
                        generation: pending.generation
                    )
                    restorePortalPresentation(portalID)
                    applyDisplayTopology(.success(resolvedSnapshot))
                }
                throw error
            }
            applyDisplayTopology(displaySnapshotProvider())
        }
    }

    private func performMutation(
        _ operation: @escaping @MainActor () async throws -> Void
    ) async throws {
        let mutation = scheduleMutation(operation)
        try await withTaskCancellationHandler {
            try await mutation.value
        } onCancel: {
            mutation.cancel()
        }
    }

    private func enqueueMutation(
        _ operation: @escaping @MainActor () async throws -> Void
    ) {
        _ = scheduleMutation { [weak self] in
            guard let self else { return }
            do {
                try await operation()
                persistenceError = nil
            } catch {
                presentPersistenceError(error)
            }
        }
    }

    private func scheduleMutation(
        _ operation: @escaping @MainActor () async throws -> Void
    ) -> Task<Void, Error> {
        let previous = mutationTail
        mutationGeneration += 1
        pendingMutationCount += 1
        let mutation = Task { @MainActor in
            defer { pendingMutationCount -= 1 }
            await previous?.value
            try Task.checkCancellation()
            try await operation()
        }
        mutationTail = Task { @MainActor in
            _ = try? await mutation.value
        }
        return mutation
    }

    private func waitForMutationQuiescence() async {
        while true {
            let generation = mutationGeneration
            await mutationTail?.value
            guard generation != mutationGeneration else { return }
        }
    }

    private func startFolderSelectionTask(
        _ operation: @escaping @MainActor () async throws -> Void
    ) {
        guard folderSelectionTask == nil else { return }
        folderSelectionTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await operation()
            } catch is CancellationError {
                // The owning workflow is terminating.
            } catch {
                presentPersistenceError(error)
            }
            folderSelectionTask = nil
        }
    }

    private func startTabMutationTask(
        _ operation: @escaping @MainActor () async throws -> Void
    ) {
        let taskID = UUID()
        tabMutationTasks[taskID] = Task { [weak self] in
            guard let self else { return }
            do {
                try await operation()
            } catch is CancellationError {
                // The owning workflow is terminating.
            } catch {
                presentPersistenceError(error)
            }
            tabMutationTasks.removeValue(forKey: taskID)
        }
    }

    private func waitForTabTasks() async {
        while true {
            let tasks = Array(tabMutationTasks.values)
            let folderTask = folderSelectionTask
            for task in tasks {
                await task.value
            }
            await folderTask?.value
            guard tabMutationTasks.isEmpty, folderSelectionTask == nil else { continue }
            return
        }
    }

    func selectTab(_ tabID: FolderTabID, in portalID: PortalID) async throws {
        try await performMutation { [weak self] in
            guard let self,
                  let index = portalStates.firstIndex(where: { $0.id == portalID }) else {
                return
            }
            var portal = portalStates[index]
            try portal.selectTab(tabID)
            try await commit(portal, at: index)
        }
    }

    func moveTab(_ tabID: FolderTabID, to targetIndex: Int, in portalID: PortalID) async throws {
        try await performMutation { [weak self] in
            guard let self,
                  let index = portalStates.firstIndex(where: { $0.id == portalID }) else {
                return
            }
            var portal = portalStates[index]
            guard var currentIndex = portal.tabs.firstIndex(where: { $0.id == tabID }),
                  portal.tabs.indices.contains(targetIndex),
                  currentIndex != targetIndex else {
                return
            }
            while currentIndex > targetIndex {
                try portal.moveTab(tabID, toward: .up)
                currentIndex -= 1
            }
            while currentIndex < targetIndex {
                try portal.moveTab(tabID, toward: .down)
                currentIndex += 1
            }
            try await commit(portal, at: index)
        }
    }

    func addTab(to portalID: PortalID) async {
        guard let portal = portalStates.first(where: { $0.id == portalID }),
              portal.tabs.count < Portal.maximumTabCount else {
            return
        }
        while !Task.isCancelled {
            guard let folderURL = await tabFolderPicker.chooseFolder() else { return }
            do {
                let folderURL = try await locationValidator.validate(folderURL)
                try await performMutation { [weak self] in
                    guard let self,
                          let index = portalStates.firstIndex(where: { $0.id == portalID }) else {
                        return
                    }
                    var portal = portalStates[index]
                    let tabID = try portal.appendTab(folderURL: folderURL)
                    try portal.selectTab(tabID)
                    try await commit(portal, at: index)
                }
                return
            } catch is CancellationError {
                return
            } catch let error as FolderAccessError {
                errorPresenter.present(error)
            } catch {
                presentPersistenceError(error)
                return
            }
        }
    }

    func relocateTab(_ tabID: FolderTabID, in portalID: PortalID) async {
        while !Task.isCancelled {
            guard let folderURL = await tabFolderPicker.chooseFolder() else { return }
            do {
                let folderURL = try await locationValidator.validate(folderURL)
                try await performMutation { [weak self] in
                    guard let self,
                          let index = portalStates.firstIndex(where: { $0.id == portalID }) else {
                        return
                    }
                    let currentPortal = portalStates[index]
                    let selectedFolderURL = currentPortal.tabs.first {
                        $0.id == currentPortal.selectedTabID
                    }?.folderURL
                    let portal = try replacingFolder(
                        for: tabID,
                        with: folderURL,
                        in: currentPortal
                    )
                    try await commit(portal, at: index)
                    if tabID == portal.selectedTabID,
                       selectedFolderURL == folderURL.standardizedFileURL {
                        windows[portalID]?.reloadSelectedFolder()
                    }
                }
                return
            } catch is CancellationError {
                return
            } catch let error as FolderAccessError {
                errorPresenter.present(error)
            } catch {
                presentPersistenceError(error)
                return
            }
        }
    }

    func closeTab(_ tabID: FolderTabID, in portalID: PortalID) async {
        guard let currentPortal = portalStates.first(where: { $0.id == portalID }) else { return }
        let confirmedLastTabRemoval: Bool
        if currentPortal.tabs.count == 1 {
            guard let tab = currentPortal.tabs.first else { return }
            confirmedLastTabRemoval = await lastTabRemovalConfirmer.confirmRemoval(
                folderName: tab.folderURL.lastPathComponent
            )
            guard confirmedLastTabRemoval else { return }
        } else {
            confirmedLastTabRemoval = false
        }
        do {
            try await performMutation { [weak self] in
                guard let self,
                      let index = portalStates.firstIndex(where: { $0.id == portalID }) else {
                    return
                }
                let current = portalStates[index]
                if current.tabs.count == 1 {
                    guard confirmedLastTabRemoval,
                          current.tabs[0].id == tabID else {
                        return
                    }
                    var updatedPortals = portalStates
                    updatedPortals.remove(at: index)
                    try await store.save(updatedPortals)
                    portalStates = updatedPortals
                    windows.removeValue(forKey: portalID)?.close()
                    removeRuntimeState(for: portalID)
                    publishPortalMenu()
                    return
                }

                var portal = current
                try portal.removeTab(tabID)
                try await commit(portal, at: index)
            }
            persistenceError = nil
        } catch {
            presentPersistenceError(error)
        }
    }

    private func commit(_ portal: Portal, at index: Int) async throws {
        var updatedPortals = portalStates
        updatedPortals[index] = portal
        try await store.save(updatedPortals)
        portalStates = updatedPortals
        windows[portal.id]?.updatePortal(portal)
        publishPortalMenu()
        persistenceError = nil
    }

    func reconcileDisplayTopology(
        _ result: Result<DisplaySnapshot, DisplaySnapshotError>
    ) {
        enqueueTopologyMutation { [weak self] in
            self?.applyDisplayTopology(result)
        }
    }

    private func enqueueTopologyMutation(_ operation: @escaping @MainActor () -> Void) {
        _ = scheduleMutation {
            operation()
        }
    }

    private func applyDisplayTopology(
        _ result: Result<DisplaySnapshot, DisplaySnapshotError>
    ) {
        switch result {
        case .success(let snapshot):
            for (portalID, pending) in pendingUserPlacements
            where pendingPlacementAttempts[portalID] != pending.generation {
                pendingPlacementAttempts[portalID] = pending.generation
                enqueueUserPlacement(
                    pending,
                    portalID: portalID,
                    snapshotResult: .success(snapshot)
                )
            }
            if !pendingUserPlacements.isEmpty
                || windows.values.contains(where: \.isUserPlacementInteractionActive) {
                deferredTopologyPortals.formUnion(portalStates.map(\.id))
                spacingLayoutNeedsRetry = true
                return
            }
            do {
                let plan = try primaryDisplayLayoutPlan(snapshot: snapshot)
                var appliedEveryFrame = true
                for portal in portalStates {
                    guard let session = plan.sessions[portal.id],
                          let frame = plan.frames[portal.id] else {
                        continue
                    }
                    let plannedTransition = PlacementTransition(
                        session: session,
                        directive: PlacementDirective(
                            targetDisplay: snapshot.primaryDisplay,
                            frame: frame,
                            reason: .followPrimaryDisplay
                        )
                    )
                    if windows[portal.id] == nil {
                        present(portal, transition: plannedTransition)
                    } else {
                        placementSessions[portal.id] = plannedTransition.session
                        if windows[portal.id]?.applySystemPlacement(frame: frame) == true {
                            spacingLayoutBaseFrames[portal.id] = frame
                            deferredTopologyPortals.remove(portal.id)
                        } else {
                            appliedEveryFrame = false
                            deferredTopologyPortals.insert(portal.id)
                        }
                    }
                }
                if appliedEveryFrame {
                    lastDisplaySnapshot = snapshot
                    deferredTopologyPortals.removeAll()
                    displayError = nil
                    spacingLayoutNeedsRetry = false
                } else {
                    spacingLayoutNeedsRetry = true
                }
            } catch {
                displayError = error
            }
        case .failure(let error) where error == .noScreensAvailable
            || error == .missingPrimaryScreen:
            displayError = error
            for portal in portalStates {
                guard let session = placementSessions[portal.id] else { continue }
                do {
                    let transition = try PlacementStateMachine.reconcileTopology(
                        session: session,
                        displays: [],
                        primaryDisplay: session.homeDisplay
                    )
                    placementSessions[portal.id] = transition.session
                } catch {
                    displayError = error
                }
            }
        case .failure(let error):
            displayError = error
        }
    }

    private func primaryDisplayLayoutPlan(
        snapshot: DisplaySnapshot
    ) throws -> PrimaryDisplayLayoutPlan {
        var sessions: [PortalID: PlacementSession] = [:]
        var candidates: [NSRect] = []
        candidates.reserveCapacity(portalStates.count)
        let primaryChanged = lastDisplaySnapshot?.primaryDisplay != snapshot.primaryDisplay
        let rememberedPrimaryLayout: [PortalID: DisplayPlacementEntry]? = if primaryChanged {
            Dictionary(
                uniqueKeysWithValues: portalStates.compactMap { portal in
                    portal.placement.framesByDisplay[snapshot.primaryDisplay].map {
                        (portal.id, $0)
                    }
                }
            )
        } else {
            nil
        }
        let completeRememberedPrimaryLayout = rememberedPrimaryLayout?.count
            == portalStates.count ? rememberedPrimaryLayout : nil

        for portal in portalStates {
            let session: PlacementSession
            if let existingSession = placementSessions[portal.id] {
                session = existingSession
            } else {
                session = try placementSession(for: portal)
            }
            let updatedSession = try PlacementStateMachine.reconcilePresentation(
                session: session,
                displays: snapshot.displays,
                primaryDisplay: snapshot.primaryDisplay
            )
            sessions[portal.id] = updatedSession

            let source: (frame: NSRect, visibleFrame: NSRect)
            if let previousSnapshot = lastDisplaySnapshot,
               previousSnapshot.primaryDisplay == snapshot.primaryDisplay,
               let baseFrame = spacingLayoutBaseFrames[portal.id]
                    ?? windows[portal.id]?.presentedFrame {
                source = (
                    Self.frame(baseFrame, withSize: portal.frame.size),
                    previousSnapshot.primaryDescriptor.visibleFrame
                )
            } else if let primaryEntry = completeRememberedPrimaryLayout?[portal.id] {
                source = (
                    Self.frame(primaryEntry.absoluteFrame, withSize: portal.frame.size),
                    primaryEntry.referenceVisibleFrame
                )
            } else if let previousSnapshot = lastDisplaySnapshot,
                      let baseFrame = spacingLayoutBaseFrames[portal.id]
                        ?? windows[portal.id]?.presentedFrame {
                source = (
                    Self.frame(baseFrame, withSize: portal.frame.size),
                    previousSnapshot.primaryDescriptor.visibleFrame
                )
            } else {
                let homeEntry = portal.placement.homeEntry
                source = (
                    homeEntry.absoluteFrame,
                    homeEntry.referenceVisibleFrame
                )
            }
            candidates.append(try PrimaryDisplayLayout.projectTopLeft(
                frame: source.frame,
                from: source.visibleFrame,
                to: snapshot.primaryDescriptor.visibleFrame
            ))
        }

        let fixedIndices = try PrimaryDisplayLayout.containedIndices(
            in: candidates,
            visibleFrame: snapshot.primaryDescriptor.visibleFrame,
            minimumGap: portalAppearance.spacing.points
        )
        let repaired = try PrimaryDisplayLayout.repairOverflow(
            candidateFrames: candidates,
            fixedIndices: fixedIndices,
            visibleFrame: snapshot.primaryDescriptor.visibleFrame,
            minimumGap: portalAppearance.spacing.points,
            minimumExposedHeight: PortalViewController.tabBarHeight
        )
        let finalFrames: [NSRect]
        if lastDisplaySnapshot == nil,
           let initialReflow = try PortalFrameReflow.reflowedFrames(
                repaired,
                visibleFrame: snapshot.primaryDescriptor.visibleFrame,
                minimumGap: portalAppearance.spacing.points
           ) {
            finalFrames = initialReflow
        } else {
            finalFrames = repaired
        }
        return PrimaryDisplayLayoutPlan(
            frames: Dictionary(uniqueKeysWithValues: zip(portalStates.map(\.id), finalFrames)),
            sessions: sessions
        )
    }

    private func placementSession(for portal: Portal) throws -> PlacementSession {
        try PlacementSession(
            placements: portal.placement.framesByDisplay,
            homeDisplay: portal.placement.homeDisplay,
            presentation: .active(on: portal.placement.homeDisplay)
        )
    }

    private func placementGridSpacing(for portal: Portal) -> GridSpacing {
        .snap(GridMetrics(iconSize: portal.iconSize).horizontalSpacing)
    }

    private func retryDeferredTopology(for portalID: PortalID) {
        guard deferredTopologyPortals.contains(portalID)
                || spacingLayoutNeedsRetry else {
            return
        }
        reconcileDisplayTopology(displaySnapshotProvider())
    }

    private func clearPendingUserPlacement(portalID: PortalID, generation: UInt64) {
        if pendingUserPlacements[portalID]?.generation == generation {
            pendingUserPlacements.removeValue(forKey: portalID)
        }
        clearPendingPlacementAttempt(portalID: portalID, generation: generation)
    }

    private func clearPendingPlacementAttempt(portalID: PortalID, generation: UInt64) {
        if pendingPlacementAttempts[portalID] == generation {
            pendingPlacementAttempts.removeValue(forKey: portalID)
        }
    }

    private func currentDisplaySnapshot() throws -> DisplaySnapshot {
        try displaySnapshotProvider().get()
    }

    private func constrainedUserDragFrame(
        currentFrame: NSRect,
        proposedFrame: NSRect,
        pointer _: NSPoint,
        portalID: PortalID
    ) -> NSRect {
        guard case .success(let snapshot) = displaySnapshotProvider() else {
            return currentFrame
        }
        let destination = snapshot.primaryDescriptor
        let otherFrames = runtimePortalFrames(excluding: portalID)
        let spacing = portalAppearance.spacing.points

        if destination.visibleFrame.contains(currentFrame) {
            do {
                return try PortalFrameConstraints.constrainedDragFrame(
                    initialFrame: currentFrame,
                    proposedFrame: proposedFrame,
                    visibleFrame: destination.visibleFrame,
                    otherPortalFrames: otherFrames,
                    minimumGap: spacing
                )
            } catch {
                // A layout created before spacing constraints may start invalid.
                // It may leave that state, but no new invalid frame is committed.
            }
        }

        let candidate = Self.frameClampedToVisibleBounds(
            proposedFrame,
            visibleFrame: destination.visibleFrame,
            spacing: spacing
        )
        return (try? PortalFrameConstraints.isValidPlacement(
            frame: candidate,
            visibleFrame: destination.visibleFrame,
            otherPortalFrames: otherFrames,
            minimumGap: spacing
        )) == true ? candidate : currentFrame
    }

    private func isValidUserFrame(_ frame: NSRect, portalID: PortalID) -> Bool {
        guard case .success(let snapshot) = displaySnapshotProvider() else { return false }
        return (try? isValidPortalFrame(frame, in: snapshot, excluding: portalID)) == true
    }

    private func isValidPortalFrame(
        _ frame: NSRect,
        in snapshot: DisplaySnapshot,
        excluding portalID: PortalID?
    ) throws -> Bool {
        let display = snapshot.primaryDescriptor
        return try PortalFrameConstraints.isValidPlacement(
            frame: frame,
            visibleFrame: display.visibleFrame,
            otherPortalFrames: runtimePortalFrames(excluding: portalID),
            minimumGap: portalAppearance.spacing.points
        )
    }

    private func isValidIconResizeFrame(
        _ frame: NSRect,
        snapshot: DisplaySnapshot,
        portalID: PortalID
    ) throws -> Bool {
        let display = snapshot.primaryDescriptor
        let spacing = portalAppearance.spacing.points
        // Existing layouts may predate the screen-edge spacing preference. Icon
        // changes preserve their top-left anchor, while still enforcing screen
        // containment and the full gap from every other portal.
        return try PortalFrameConstraints.isValidPlacement(
            frame: frame,
            visibleFrame: display.visibleFrame.insetBy(dx: -spacing, dy: -spacing),
            otherPortalFrames: runtimePortalFrames(excluding: portalID),
            minimumGap: spacing
        )
    }

    private func runtimePortalFrames(excluding portalID: PortalID?) -> [NSRect] {
        portalStates.compactMap { portal in
            guard portal.id != portalID else { return nil }
            return windows[portal.id]?.presentedFrame ?? portal.frame
        }
    }

    private func portalSpacingLayoutPlan(
        snapshot: DisplaySnapshot,
        spacing: CGFloat
    ) -> [PortalID: NSRect]? {
        guard pendingUserPlacements.isEmpty,
              !windows.values.contains(where: \.isUserPlacementInteractionActive) else {
            return nil
        }

        var entries: [PortalLayoutPlanner.SpacingEntry] = []
        for portal in portalStates {
            guard let window = windows[portal.id],
                  let presentedFrame = window.presentedFrame else {
                continue
            }
            let baseFrame = spacingLayoutBaseFrames[portal.id] ?? presentedFrame
            entries.append(.init(id: portal.id, frame: baseFrame))
        }
        return PortalLayoutPlanner.spacingPlan(
            snapshot: snapshot,
            spacing: spacing,
            entries: entries
        )
    }

    private func portalIconSizeLayoutPlan(
        snapshot: DisplaySnapshot,
        iconSize: IconSize,
        spacing: CGFloat,
        portals: [Portal]? = nil,
        referenceFrames: [PortalID: NSRect]? = nil,
        preserveHomeDisplay: Bool = false
    ) -> [PortalID: NSRect]? {
        var entries: [PortalLayoutPlanner.IconSizeEntry] = []
        for portal in portals ?? portalStates {
            guard let currentFrame = referenceFrames?[portal.id]
                    ?? windows[portal.id]?.presentedFrame else {
                continue
            }
            entries.append(.init(
                id: portal.id,
                gridCapacity: portal.gridCapacity,
                referenceFrame: currentFrame,
                displayIdentity: preserveHomeDisplay ? portal.placement.homeDisplay : nil
            ))
        }
        return PortalLayoutPlanner.iconSizePlan(
            snapshot: snapshot,
            iconSize: iconSize,
            spacing: spacing,
            entries: entries
        )
    }

    private func applyCurrentPortalSpacingLayout(
        snapshot: DisplaySnapshot,
        animated: Bool
    ) {
        guard pendingUserPlacements.isEmpty,
              !windows.values.contains(where: \.isUserPlacementInteractionActive) else {
            spacingLayoutNeedsRetry = true
            return
        }
        guard let plan = portalSpacingLayoutPlan(
            snapshot: snapshot,
            spacing: portalAppearance.spacing.points
        ) else {
            return
        }
        applyPortalSpacingLayout(plan, animated: animated)
        spacingLayoutNeedsRetry = false
    }

    private func applyPortalSpacingLayout(
        _ plan: [PortalID: NSRect],
        animated: Bool
    ) {
        for portal in portalStates {
            guard let frame = plan[portal.id],
                  windows[portal.id]?.presentedFrame != frame else {
                continue
            }
            _ = windows[portal.id]?.applySystemPlacement(frame: frame, animated: animated)
        }
    }

    private static func frameClampedToVisibleBounds(
        _ frame: NSRect,
        visibleFrame: NSRect,
        spacing: CGFloat
    ) -> NSRect {
        let usableFrame = spacing == 0
            ? visibleFrame
            : visibleFrame.insetBy(dx: spacing, dy: spacing)
        guard frame.width <= usableFrame.width, frame.height <= usableFrame.height else {
            return frame
        }
        return NSRect(
            x: min(max(frame.minX, usableFrame.minX), usableFrame.maxX - frame.width),
            y: min(max(frame.minY, usableFrame.minY), usableFrame.maxY - frame.height),
            width: frame.width,
            height: frame.height
        )
    }

    private func presentPersistenceError(_ error: Error) {
        guard !(error is CancellationError) else { return }
        persistenceError = error
        persistenceErrorPresenter.present(error)
    }

    private func replacingFolder(
        for tabID: FolderTabID,
        with folderURL: URL,
        in portal: Portal
    ) throws -> Portal {
        guard let index = portal.tabs.firstIndex(where: { $0.id == tabID }) else {
            throw PortalError.tabNotFound(tabID)
        }
        var tabs = portal.tabs
        tabs[index] = FolderTab(id: tabID, folderURL: folderURL)
        return try Portal(
            id: portal.id,
            tabs: tabs,
            selectedTabID: portal.selectedTabID,
            placement: portal.placement,
            iconLayout: portal.iconLayout,
            backgroundStyle: portal.backgroundStyle,
            gridCapacity: portal.gridCapacity,
            isPinned: portal.isPinned,
            sortOrder: portal.sortOrder,
            tint: portal.tint
        )
    }

    private func removeRuntimeState(for portalID: PortalID) {
        if foregroundPortalID == portalID {
            foregroundPortalID = nil
        }
        placementSessions.removeValue(forKey: portalID)
        deferredTopologyPortals.remove(portalID)
        pendingUserPlacements.removeValue(forKey: portalID)
        pendingPlacementAttempts.removeValue(forKey: portalID)
        spacingLayoutBaseFrames.removeValue(forKey: portalID)
    }

    private func publishPortalMenu() {
        let entries = portalStates.map { portal in
            let title = portal.selectedTab?.folderURL.lastPathComponent
                ?? NSLocalizedString("portal.empty.title", comment: "Empty portal title")
            return PortalMenuEntry(id: portal.id, title: title, isPinned: portal.isPinned)
        }
        onPortalsChanged?(entries)
    }

    private static func defaultFrame(on display: DisplayDescriptor) -> NSRect {
        let size = NSSize(width: 560, height: 480)
        let visibleFrame = display.visibleFrame
        return NSRect(
            x: visibleFrame.midX - size.width / 2,
            y: visibleFrame.midY - size.height / 2,
            width: size.width,
            height: size.height
        )
    }

    private static func frameFittingCapacity(
        _ frame: NSRect,
        iconLayout: PortalIconLayout,
        visibleFrame: NSRect,
        gridCapacity: GridCapacity,
        anchor: FrameResizeAnchor = .bottomLeft,
        spacing: CGFloat = 0
    ) -> NSRect {
        let usableFrame = visibleFrame.insetBy(dx: spacing, dy: spacing)
        let styleMask: NSWindow.StyleMask = [.resizable]
        let snappedContentSize = PortalViewController.contentSize(
            for: gridCapacity,
            iconLayout: iconLayout
        )
        let snappedFrameSize = NSWindow.frameRect(
            forContentRect: NSRect(origin: .zero, size: snappedContentSize),
            styleMask: styleMask
        ).size
        let size = NSSize(
            width: min(snappedFrameSize.width, usableFrame.width),
            height: min(snappedFrameSize.height, usableFrame.height)
        )
        let proposedY = switch anchor {
        case .bottomLeft: frame.minY
        case .topLeft: frame.maxY - size.height
        }
        let origin = NSPoint(
            x: min(max(frame.minX, usableFrame.minX), usableFrame.maxX - size.width),
            y: min(max(proposedY, usableFrame.minY), usableFrame.maxY - size.height)
        )
        return NSRect(origin: origin, size: size)
    }

    private static func needsIconSizeResnap(
        _ portal: Portal,
        targetIconSize: IconSize
    ) -> Bool {
        if portal.iconSize != targetIconSize {
            return true
        }
        let targetFrameSize = expectedFrameSize(
            for: portal.gridCapacity,
            iconSize: targetIconSize
        )
        guard portal.frame.size != targetFrameSize else {
            return false
        }
        // v12 JSON omits icon size, so a stale frame from another preset still
        // matches that preset's geometry even after PortalStore injects targetIconSize.
        return [IconSize.small, .medium, .large].contains { otherSize in
            otherSize != targetIconSize
                && portal.frame.size == expectedFrameSize(
                    for: portal.gridCapacity,
                    iconSize: otherSize
                )
        }
    }

    private static func expectedFrameSize(
        for gridCapacity: GridCapacity,
        iconSize: IconSize
    ) -> NSSize {
        let contentSize = PortalViewController.contentSize(
            for: gridCapacity,
            iconLayout: .fixed(iconSize)
        )
        return NSWindow.frameRect(
            forContentRect: NSRect(origin: .zero, size: contentSize),
            styleMask: [.resizable]
        ).size
    }

    private static func frame(_ frame: NSRect, withSize size: NSSize) -> NSRect {
        NSRect(
            x: frame.minX,
            y: frame.maxY - size.height,
            width: size.width,
            height: size.height
        )
    }

}

private enum FrameResizeAnchor {
    case bottomLeft
    case topLeft
}

private struct PendingUserPlacement {
    let generation: UInt64
    let frame: NSRect
    let gridCapacity: GridCapacity?
}

private struct PrimaryDisplayLayoutPlan {
    let frames: [PortalID: NSRect]
    let sessions: [PortalID: PlacementSession]
}

enum PortalCoordinatorError: Error, Equatable {
    case persistentStateNotLoaded
    case placementUnavailable
    case layoutImportBusy
    case layoutRepairBusy
}

extension PortalCoordinatorError: LocalizedError {
    var errorDescription: String? {
        switch self {
        case .persistentStateNotLoaded:
            NSLocalizedString(
                "portal.state.not_loaded",
                comment: "Portal state unavailable error"
            )
        case .placementUnavailable:
            NSLocalizedString(
                "portal.placement.unavailable.detail",
                comment: "Portal placement conflict detail"
            )
        case .layoutImportBusy:
            NSLocalizedString(
                "application.settings.backup.import_busy",
                comment: "Layout import busy error"
            )
        case .layoutRepairBusy:
            NSLocalizedString(
                "application.settings.position_repair.busy",
                comment: "Panel position repair busy error"
            )
        }
    }
}

enum StartupFolderResolver {
    static func resolve(arguments: [String]) -> URL? {
        guard arguments.count == 3, arguments[1] == "--folder" else { return nil }
        return URL(fileURLWithPath: arguments[2]).standardizedFileURL
    }
}
