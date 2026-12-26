import AlcoveCore
import AppKit
import XCTest
@testable import Alcove

final class PortalCoordinatorTests: XCTestCase {
    func testStartupFolderResolverAcceptsOnlyExplicitFolderArgument() {
        XCTAssertNil(StartupFolderResolver.resolve(arguments: ["Alcove"]))
        XCTAssertNil(StartupFolderResolver.resolve(arguments: ["Alcove", "--unknown", "/tmp"]))
        XCTAssertNil(StartupFolderResolver.resolve(arguments: ["Alcove", "--folder"]))

        let result = StartupFolderResolver.resolve(
            arguments: ["Alcove", "--folder", "/tmp/example/../folder"]
        )
        XCTAssertEqual(result, URL(fileURLWithPath: "/tmp/folder"))
    }

    @MainActor
    func testRestorePresentsPortalsInStoredOrder() async throws {
        var first = try makePortal(path: "/tmp/first", x: 10)
        first.updateBackgroundStyle(.highTransparency)
        var second = try makePortal(path: "/tmp/second", x: 400)
        second.updateBackgroundStyle(.lowTransparency)
        let portals = [first, second]
        let store = PortalStoreSpy(portals: portals)
        let factory = PortalWindowFactorySpy()
        let coordinator = PortalCoordinator(store: store, windowFactory: factory)

        try await coordinator.restorePortals()

        XCTAssertEqual(coordinator.portalStates.map(\.id), portals.map(\.id))
        XCTAssertTrue(coordinator.portalStates.allSatisfy { $0.backgroundStyle == .highTransparency })
        XCTAssertEqual(factory.createdPortalIDs, portals.map(\.id))
        XCTAssertEqual(factory.createdPortals.map(\.backgroundStyle), [
            .highTransparency,
            .highTransparency,
        ])
        XCTAssertEqual(factory.windows.map(\.presentCount), [1, 1])
        XCTAssertTrue(factory.windows.allSatisfy { !$0.isForeground })
        XCTAssertTrue(factory.windows.allSatisfy { $0.foregroundChanges.isEmpty })
    }

    @MainActor
    func testClicksTransferExclusiveForegroundWithoutSavingOrMovingPortals() async throws {
        let portals = [
            try makePortal(path: "/tmp/first", x: 10),
            try makePortal(path: "/tmp/second", x: 400),
        ]
        let store = PortalStoreSpy(portals: portals)
        let factory = PortalWindowFactorySpy()
        let coordinator = PortalCoordinator(store: store, windowFactory: factory)
        try await coordinator.restorePortals()
        let initialState = coordinator.portalStates
        let initialFrames = factory.windows.map(\.presentedFrame)
        let initialSaves = await store.savedSnapshots()
        let firstActivation = try XCTUnwrap(factory.windows[0].onActivationRequested)
        let secondActivation = try XCTUnwrap(factory.windows[1].onActivationRequested)

        firstActivation()
        XCTAssertEqual(factory.windows.map(\.isForeground), [true, false])

        secondActivation()
        XCTAssertEqual(factory.windows.map(\.isForeground), [false, true])
        XCTAssertEqual(factory.windows[0].foregroundChanges, [true, false])

        secondActivation()
        XCTAssertEqual(factory.windows[1].foregroundChanges, [true])

        coordinator.deactivatePortal()
        XCTAssertEqual(factory.windows.map(\.isForeground), [false, false])

        firstActivation()
        XCTAssertEqual(factory.windows.map(\.isForeground), [true, false])
        XCTAssertEqual(factory.windows.map(\.presentedFrame), initialFrames)
        XCTAssertEqual(coordinator.portalStates, initialState)
        let finalSaves = await store.savedSnapshots()
        XCTAssertEqual(finalSaves, initialSaves)
    }

    @MainActor
    func testMenuShowAndHideShareForegroundOwnership() async throws {
        let portals = [
            try makePortal(path: "/tmp/first", x: 10),
            try makePortal(path: "/tmp/second", x: 400),
        ]
        let factory = PortalWindowFactorySpy()
        let coordinator = PortalCoordinator(
            store: PortalStoreSpy(portals: portals),
            windowFactory: factory
        )
        try await coordinator.restorePortals()

        coordinator.showPortal(portals[0].id)
        XCTAssertEqual(factory.windows.map(\.isForeground), [true, false])
        XCTAssertEqual(factory.windows[0].presentCount, 2)

        coordinator.showPortalSettings(portals[0].id)
        XCTAssertTrue(factory.windows[0].isForeground)
        XCTAssertEqual(factory.windows[0].showPortalSettingsCount, 1)

        coordinator.showPortal(portals[1].id)
        XCTAssertEqual(factory.windows.map(\.isForeground), [false, true])

        coordinator.hidePortal(portals[0].id)
        XCTAssertTrue(factory.windows[1].isForeground)
        coordinator.hidePortal(portals[1].id)
        XCTAssertEqual(factory.windows.map(\.isForeground), [false, false])

        coordinator.showPortal(portals[0].id)
        XCTAssertEqual(factory.windows.map(\.isForeground), [true, false])
    }

    @MainActor
    func testRemovedPortalCannotReclaimForegroundThroughAnOldCallback() async throws {
        let portals = [
            try makePortal(path: "/tmp/first", x: 10),
            try makePortal(path: "/tmp/second", x: 400),
        ]
        let factory = PortalWindowFactorySpy()
        let coordinator = PortalCoordinator(
            store: PortalStoreSpy(portals: portals),
            windowFactory: factory
        )
        try await coordinator.restorePortals()
        let firstActivation = try XCTUnwrap(factory.windows[0].onActivationRequested)
        firstActivation()

        await coordinator.removePortal(portals[0].id)
        XCTAssertEqual(factory.windows[0].closeCount, 1)
        coordinator.showPortal(portals[1].id)
        firstActivation()

        XCTAssertTrue(factory.windows[1].isForeground)
        coordinator.deactivatePortal()
        XCTAssertFalse(factory.windows[1].isForeground)
    }

    @MainActor
    func testCreatePersistsBeforePresenting() async throws {
        try await withPortalDirectory { folder in
            let store = PortalStoreSpy(portals: [])
            let factory = PortalWindowFactorySpy()
            let coordinator = PortalCoordinator(store: store, windowFactory: factory)
            let frame = NSRect(x: 30, y: 40, width: 320, height: 240)
            let capacity = try GridCapacity(columns: 4, rows: 2)
            try await coordinator.restorePortals()

            try await coordinator.createPortal(
                for: folder,
                frame: frame,
                gridCapacity: capacity
            )

            let saves = await store.savedSnapshots()
            XCTAssertEqual(saves.count, 1)
            XCTAssertEqual(saves[0], coordinator.portalStates)
            let createdPortal = try XCTUnwrap(coordinator.portalStates.first)
            XCTAssertEqual(createdPortal.gridCapacity, capacity)
            let contentSize = NSWindow.contentRect(
                forFrameRect: createdPortal.frame,
                styleMask: [.resizable]
            ).size
            XCTAssertEqual(
                contentSize,
                PortalViewController.contentSize(
                    for: capacity,
                    iconLayout: .fixed(.medium)
                )
            )
            XCTAssertEqual(factory.windows.first?.presentCount, 1)
        }
    }

    @MainActor
    func testLayoutImportPersistsCompleteReplacementBeforeSwappingRuntimeWindows() async throws {
        let existing = try makePortal(path: "/tmp/existing", x: 10)
        let store = PortalStoreSpy(portals: [existing])
        let factory = PortalWindowFactorySpy()
        let snapshot = try DisplaySnapshot(
            displays: [coordinatorTestDisplay],
            primaryDisplay: coordinatorTestDisplay.identity
        )
        let coordinator = PortalCoordinator(
            store: store,
            windowFactory: factory,
            displaySnapshotProvider: { .success(snapshot) }
        )
        try await coordinator.restorePortals()
        let importedID = PortalID(rawValue: UUID())
        let backup = try makeLayoutBackup(portalID: importedID)
        coordinator.showPortal(existing.id)
        XCTAssertTrue(factory.windows[0].isForeground)

        try await coordinator.replaceLayout(with: backup)

        let saves = await store.savedSnapshots()
        XCTAssertEqual(saves.count, 1)
        XCTAssertEqual(saves[0], coordinator.portalStates)
        let imported = try XCTUnwrap(coordinator.portalStates.first)
        XCTAssertEqual(imported.id, importedID)
        XCTAssertEqual(imported.iconSize, .large)
        XCTAssertEqual(imported.backgroundStyle, .highTransparency)
        XCTAssertEqual(imported.sortOrder, .creationDate)
        XCTAssertEqual(imported.tint, .mist)
        XCTAssertTrue(imported.isPinned)
        XCTAssertEqual(imported.selectedTabID, imported.tabs[1].id)
        XCTAssertEqual(
            imported.tabs.map(\.folderURL),
            [URL(fileURLWithPath: "/missing/one"), URL(fileURLWithPath: "/missing/two")]
        )
        XCTAssertEqual(factory.windows.count, 2)
        XCTAssertEqual(factory.windows[0].closeCount, 1)
        XCTAssertFalse(factory.windows[0].isForeground)
        XCTAssertEqual(factory.windows[1].presentCount, 1)
        XCTAssertFalse(factory.windows[1].isForeground)
        XCTAssertEqual(factory.windows[1].updatedAppearances.last?.spacing, .maximum)
        XCTAssertEqual(factory.windows[1].updatedAppearances.last?.surfaceStyle, .frosted)
    }

    @MainActor
    func testLayoutImportSaveFailureLeavesRuntimeStateUntouched() async throws {
        let existing = try makePortal(path: "/tmp/existing", x: 10)
        let store = PortalStoreSpy(portals: [existing], saveError: .rejected)
        let factory = PortalWindowFactorySpy()
        let snapshot = try DisplaySnapshot(
            displays: [coordinatorTestDisplay],
            primaryDisplay: coordinatorTestDisplay.identity
        )
        let coordinator = PortalCoordinator(
            store: store,
            windowFactory: factory,
            displaySnapshotProvider: { .success(snapshot) }
        )
        try await coordinator.restorePortals()

        do {
            try await coordinator.replaceLayout(
                with: try makeLayoutBackup(portalID: PortalID(rawValue: UUID()))
            )
            XCTFail("A failed replacement save must be reported")
        } catch let error as PortalStoreFixtureError {
            XCTAssertEqual(error, .rejected)
        }

        XCTAssertEqual(coordinator.portalStates, [existing])
        XCTAssertEqual(factory.windows.count, 1)
        XCTAssertEqual(factory.windows[0].closeCount, 0)
        XCTAssertEqual(factory.windows[0].presentCount, 1)
        let saves = await store.savedSnapshots()
        XCTAssertTrue(saves.isEmpty)
    }

    @MainActor
    func testLayoutImportValidatesExistingFoldersBeforeReplacingRuntimeState() async throws {
        let existing = try makePortal(path: "/tmp/existing", x: 10)
        let store = PortalStoreSpy(portals: [existing])
        let factory = PortalWindowFactorySpy()
        let snapshot = try DisplaySnapshot(
            displays: [coordinatorTestDisplay],
            primaryDisplay: coordinatorTestDisplay.identity
        )
        let coordinator = PortalCoordinator(
            store: store,
            windowFactory: factory,
            displaySnapshotProvider: { .success(snapshot) }
        )
        try await coordinator.restorePortals()
        let fileURL = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
        try Data().write(to: fileURL)
        defer { try? FileManager.default.removeItem(at: fileURL) }

        do {
            try await coordinator.replaceLayout(
                with: try makeLayoutBackup(
                    portalID: PortalID(rawValue: UUID()),
                    folderURLs: [fileURL]
                )
            )
            XCTFail("An imported non-folder path must fail validation")
        } catch let error as FolderAccessError {
            guard case .notDirectory = error else {
                return XCTFail("Expected notDirectory, got \(error)")
            }
        }

        XCTAssertEqual(coordinator.portalStates, [existing])
        XCTAssertEqual(factory.windows.count, 1)
        XCTAssertEqual(factory.windows[0].closeCount, 0)
        let saves = await store.savedSnapshots()
        XCTAssertTrue(saves.isEmpty)
    }

    @MainActor
    func testLayoutBackupRoundTripOnSameDisplayPreservesExactOriginWithSpacing() async throws {
        let appearance = PortalAppearancePreferences(
            iconSize: .medium,
            backgroundStyle: .lowTransparency,
            surfaceStyle: .frosted,
            cornerRadius: .medium,
            spacing: .large,
            shadowEnabled: true
        )
        let capacity = try GridCapacity(columns: 4, rows: 2)
        let contentSize = PortalViewController.contentSize(
            for: capacity,
            iconLayout: .fixed(appearance.iconSize)
        )
        let frameSize = NSWindow.frameRect(
            forContentRect: NSRect(origin: .zero, size: contentSize),
            styleMask: [.resizable]
        ).size
        let originalFrame = NSRect(origin: NSPoint(x: 200, y: 150), size: frameSize)
        let portal = try Portal(
            folderURL: URL(fileURLWithPath: "/missing/roundtrip"),
            frame: originalFrame,
            display: coordinatorTestDisplay,
            iconLayout: .fixed(appearance.iconSize),
            gridCapacity: capacity
        )
        let store = PortalStoreSpy(portals: [portal])
        let snapshot = try DisplaySnapshot(
            displays: [coordinatorTestDisplay],
            primaryDisplay: coordinatorTestDisplay.identity
        )
        let coordinator = PortalCoordinator(
            store: store,
            windowFactory: PortalWindowFactorySpy(),
            portalAppearance: appearance,
            displaySnapshotProvider: { .success(snapshot) }
        )
        try await coordinator.restorePortals()

        let exportedData = try AlcoveLayoutBackupCodec.encode(
            portals: coordinator.portalStates,
            appearance: appearance,
            homeDirectory: URL(fileURLWithPath: "/Users/test", isDirectory: true)
        )
        let decoded = try AlcoveLayoutBackupCodec.decode(
            exportedData,
            homeDirectory: URL(fileURLWithPath: "/Users/test", isDirectory: true)
        )
        try await coordinator.replaceLayout(with: decoded)

        let imported = try XCTUnwrap(coordinator.portalStates.first)
        XCTAssertEqual(imported.frame.origin.x, originalFrame.origin.x, accuracy: 0.001)
        XCTAssertEqual(imported.frame.origin.y, originalFrame.origin.y, accuracy: 0.001)
        XCTAssertEqual(imported.frame.size, originalFrame.size)
    }

    @MainActor
    func testSameScreenBackupRoundTripPreservesLegalNearEdgePositionWithoutSnapping() async throws {
        let appearance = PortalAppearancePreferences(
            iconSize: .medium,
            backgroundStyle: .lowTransparency,
            surfaceStyle: .frosted,
            cornerRadius: .medium,
            spacing: .medium,
            shadowEnabled: true
        )
        let capacity = try GridCapacity(columns: 3, rows: 1)
        let contentSize = PortalViewController.contentSize(
            for: capacity,
            iconLayout: .fixed(appearance.iconSize)
        )
        let frameSize = NSWindow.frameRect(
            forContentRect: NSRect(origin: .zero, size: contentSize),
            styleMask: [.resizable]
        ).size
        // 16pt from left edge is legal under 6pt spacing, though inside the 20pt reflow threshold.
        let originalFrame = NSRect(origin: NSPoint(x: 16, y: 120), size: frameSize)
        let portal = try Portal(
            folderURL: URL(fileURLWithPath: "/missing/near-edge"),
            frame: originalFrame,
            display: coordinatorTestDisplay,
            iconLayout: .fixed(appearance.iconSize),
            gridCapacity: capacity
        )
        let snapshot = try DisplaySnapshot(
            displays: [coordinatorTestDisplay],
            primaryDisplay: coordinatorTestDisplay.identity
        )
        let coordinator = PortalCoordinator(
            store: PortalStoreSpy(portals: []),
            windowFactory: PortalWindowFactorySpy(),
            portalAppearance: appearance,
            displaySnapshotProvider: { .success(snapshot) }
        )
        try await coordinator.restorePortals()

        let exportedData = try AlcoveLayoutBackupCodec.encode(
            portals: [portal],
            appearance: appearance,
            homeDirectory: URL(fileURLWithPath: "/Users/test", isDirectory: true)
        )
        let decoded = try AlcoveLayoutBackupCodec.decode(
            exportedData,
            homeDirectory: URL(fileURLWithPath: "/Users/test", isDirectory: true)
        )
        try await coordinator.replaceLayout(with: decoded)

        let imported = try XCTUnwrap(coordinator.portalStates.first)
        XCTAssertEqual(imported.frame.origin.x, 16, accuracy: 0.001)
        XCTAssertEqual(imported.frame.origin.y, 120, accuracy: 0.001)
    }

    @MainActor
    func testLayoutImportPreflightFailureDoesNotSaveOrChangeRuntimeState() async throws {
        let existing = try makePortal(path: "/tmp/existing", x: 10)
        let store = PortalStoreSpy(portals: [existing])
        let factory = PortalWindowFactorySpy()
        let snapshot = try DisplaySnapshot(
            displays: [coordinatorTestDisplay],
            primaryDisplay: coordinatorTestDisplay.identity
        )
        let coordinator = PortalCoordinator(
            store: store,
            windowFactory: factory,
            displaySnapshotProvider: { .success(snapshot) }
        )
        try await coordinator.restorePortals()
        let oversizedCapacity = try GridCapacity(columns: 100, rows: 100)

        do {
            try await coordinator.replaceLayout(
                with: try makeLayoutBackup(
                    portalID: PortalID(rawValue: UUID()),
                    gridCapacity: oversizedCapacity
                )
            )
            XCTFail("An imported layout that cannot fit must fail preflight")
        } catch let error as PortalCoordinatorError {
            XCTAssertEqual(error, .placementUnavailable)
        }

        XCTAssertEqual(coordinator.portalStates, [existing])
        XCTAssertEqual(factory.windows.count, 1)
        XCTAssertEqual(factory.windows[0].closeCount, 0)
        let saves = await store.savedSnapshots()
        XCTAssertTrue(saves.isEmpty)
    }

    @MainActor
    private func makeLayoutBackup(
        portalID: PortalID,
        gridCapacity: GridCapacity = .minimum,
        folderURLs: [URL] = [
            URL(fileURLWithPath: "/missing/one"),
            URL(fileURLWithPath: "/missing/two"),
        ]
    ) throws -> AlcoveLayoutBackup {
        AlcoveLayoutBackup(
            global: AlcoveLayoutBackupGlobal(
                iconSize: .large,
                backgroundStyle: .highTransparency,
                surfaceStyle: .frosted,
                spacing: .maximum,
                cornerRadius: .small,
                shadowEnabled: false
            ),
            portals: [
                AlcoveLayoutBackupPortal(
                    id: portalID,
                    sortOrder: .creationDate,
                    tint: .mist,
                    isPinned: true,
                    normalizedAnchor: try NormalizedAnchor(x: 0.25, y: 0.75),
                    size: CGSize(width: 1, height: 1),
                    gridCapacity: gridCapacity,
                    folderURLs: folderURLs,
                    selectedFolderIndex: folderURLs.isEmpty ? nil : folderURLs.count - 1
                ),
            ]
        )
    }

    @MainActor
    func testCancelledQueuedMutationDoesNotSaveOrChangeState() async throws {
        var portal = try makePortal(path: "/tmp/existing", x: 10)
        let secondTab = try portal.appendTab(folderURL: URL(fileURLWithPath: "/tmp/second"))
        let portalID = portal.id
        let originalSelection = portal.selectedTabID
        let store = SuspendingPortalStore(portals: [portal])
        let factory = PortalWindowFactorySpy()
        let snapshot = try DisplaySnapshot(
            displays: [coordinatorTestDisplay],
            primaryDisplay: coordinatorTestDisplay.identity
        )
        let coordinator = PortalCoordinator(
            store: store,
            windowFactory: factory,
            displaySnapshotProvider: { .success(snapshot) }
        )
        try await coordinator.restorePortals()
        await store.suspendNextSave()
        factory.windows[0].simulateUserPlacementCommit(
            CGRect(x: 80, y: 90, width: 360, height: 280)
        )
        await store.waitUntilSaveIsSuspended()

        let selectionTask = Task {
            try await coordinator.selectTab(secondTab, in: portalID)
        }
        await Task.yield()
        selectionTask.cancel()
        await store.resumeSave()
        do {
            try await selectionTask.value
            XCTFail("A cancelled queued mutation must not execute")
        } catch is CancellationError {
            // Expected.
        }
        await coordinator.waitForPersistenceForTesting()
        let saves = await store.savedSnapshots()

        XCTAssertEqual(coordinator.portalStates[0].selectedTabID, originalSelection)
        XCTAssertEqual(saves.count, 1)
    }

    @MainActor
    func testSaveFailureDoesNotCreatePartialPortal() async throws {
        try await withPortalDirectory { folder in
            let store = PortalStoreSpy(portals: [], saveError: .rejected)
            let factory = PortalWindowFactorySpy()
            let coordinator = PortalCoordinator(store: store, windowFactory: factory)
            try await coordinator.restorePortals()

            do {
                try await coordinator.createPortal(
                    for: folder,
                    frame: NSRect(x: 0, y: 0, width: 320, height: 240)
                )
                XCTFail("Persistence failure must abort portal creation")
            } catch let error as PortalStoreFixtureError {
                XCTAssertEqual(error, .rejected)
            }

            XCTAssertTrue(coordinator.portalStates.isEmpty)
            XCTAssertTrue(factory.windows.isEmpty)
        }
    }

    func makePortal(path: String, x: CGFloat) throws -> Portal {
        try Portal(
            folderURL: URL(fileURLWithPath: path),
            frame: CGRect(x: x, y: 20, width: 320, height: 240),
            display: coordinatorTestDisplay
        )
    }

    func snappedPlacementFrame(_ frame: CGRect) throws -> CGRect {
        let entry = try PlacementGeometry.capture(
            windowFrame: frame,
            visibleFrame: coordinatorTestDisplay.visibleFrame
        )
        return try PlacementGeometry.restore(
            record: entry,
            currentVisibleFrame: coordinatorTestDisplay.visibleFrame,
            gridSpacing: .snap(GridMetrics(iconSize: .medium).horizontalSpacing)
        )
    }

    @MainActor
    func testCollapsePersistsStateMovesDownstreamAndAllowsCreateAndResizeInFreedSpace() async throws {
        let snapshot = try DisplaySnapshot(
            displays: [coordinatorTestDisplay],
            primaryDisplay: coordinatorTestDisplay.identity
        )
        let topFrame = CGRect(x: 40, y: 600, width: 320, height: 240)
        let bottomFrame = CGRect(x: 40, y: 352, width: 320, height: 240)
        let top = try Portal(
            folderURL: URL(fileURLWithPath: "/tmp/top"),
            frame: topFrame,
            display: coordinatorTestDisplay
        )
        let bottom = try Portal(
            folderURL: URL(fileURLWithPath: "/tmp/bottom"),
            frame: bottomFrame,
            display: coordinatorTestDisplay
        )
        let store = PortalStoreSpy(portals: [top, bottom])
        let factory = PortalWindowFactorySpy()
        let coordinator = PortalCoordinator(
            store: store,
            windowFactory: factory,
            displayNotificationCenter: NotificationCenter(),
            displaySnapshotProvider: { .success(snapshot) }
        )
        try await coordinator.restorePortals()
        let initialTopFrame = try XCTUnwrap(factory.windows[0].presentedFrame)
        let initialBottomFrame = try XCTUnwrap(factory.windows[1].presentedFrame)
        let expectedDeltaY = initialTopFrame.height - PortalViewController.tabBarHeight

        let collapsed = await coordinator.setCollapsed(true, for: top.id, animated: false)
        XCTAssertTrue(collapsed)
        XCTAssertTrue(coordinator.portalStates[0].isCollapsed)
        XCTAssertEqual(coordinator.portalStates[0].frame.height, PortalViewController.tabBarHeight)
        XCTAssertEqual(coordinator.portalStates[0].frame.maxY, initialTopFrame.maxY)
        XCTAssertEqual(coordinator.portalStates[1].frame, initialBottomFrame.offsetBy(dx: 0, dy: expectedDeltaY))
        // Persisted snapshot reflects real single-coordinate collapsed layout.
        let snapshots = await store.savedSnapshots()
        let savedAfterCollapse = try XCTUnwrap(snapshots.last)
        XCTAssertTrue(savedAfterCollapse[0].isCollapsed)
        XCTAssertEqual(savedAfterCollapse[0].frame.height, PortalViewController.tabBarHeight)
        XCTAssertEqual(savedAfterCollapse[1].frame, initialBottomFrame.offsetBy(dx: 0, dy: expectedDeltaY))

        // Occupied frames match real visible frames (no dual-coordinate mismatch).
        XCTAssertEqual(
            coordinator.occupiedPortalFrames(),
            [coordinator.portalStates[0].frame, coordinator.portalStates[1].frame]
        )

        // Creating a new portal in the space freed below the shifted bottom portal succeeds.
        try await coordinator.createPortal(
            for: nil,
            frame: CGRect(x: 40, y: 200, width: 320, height: 240)
        )
        XCTAssertEqual(coordinator.portalStates.count, 3)

        // Repairing panel positions preserves unrelated collapsed portal state.
        _ = try await coordinator.repairPanelPositions()
        XCTAssertTrue(coordinator.portalStates[0].isCollapsed)

        // Expanding pushes or reflows cleanly when space is available.
        let expanded = await coordinator.setCollapsed(false, for: top.id, animated: false)
        XCTAssertTrue(expanded)
        XCTAssertFalse(coordinator.portalStates[0].isCollapsed)
        XCTAssertGreaterThan(coordinator.portalStates[0].frame.height, PortalViewController.tabBarHeight)
    }

    @MainActor
    func testCollapsedBarCanBeDraggedToBottomEdgeAndPersists() async throws {
        let snapshot = try DisplaySnapshot(
            displays: [coordinatorTestDisplay],
            primaryDisplay: coordinatorTestDisplay.identity
        )
        let topFrame = CGRect(x: 40, y: 600, width: 320, height: 240)
        let portal = try Portal(
            folderURL: URL(fileURLWithPath: "/tmp/drag-collapsed"),
            frame: topFrame,
            display: coordinatorTestDisplay
        )
        let store = PortalStoreSpy(portals: [portal])
        let factory = PortalWindowFactorySpy()
        let coordinator = PortalCoordinator(
            store: store,
            windowFactory: factory,
            displayNotificationCenter: NotificationCenter(),
            displaySnapshotProvider: { .success(snapshot) }
        )
        try await coordinator.restorePortals()
        let collapsed = await coordinator.setCollapsed(true, for: portal.id, animated: false)
        XCTAssertTrue(collapsed)

        let window = try XCTUnwrap(factory.windows.first)
        let bottomBarFrame = CGRect(x: 40, y: 8, width: 320, height: PortalViewController.tabBarHeight)
        window.simulateUserPlacementCommit(bottomBarFrame)
        await coordinator.waitForPersistenceForTesting()

        XCTAssertTrue(coordinator.portalStates[0].isCollapsed)
        XCTAssertEqual(coordinator.portalStates[0].frame.height, PortalViewController.tabBarHeight)
        XCTAssertEqual(coordinator.portalStates[0].frame.minY, 8)
    }

    @MainActor
    func testSelectTabAndShowPortalAutoExpandCollapsedPortal() async throws {
        let snapshot = try DisplaySnapshot(
            displays: [coordinatorTestDisplay],
            primaryDisplay: coordinatorTestDisplay.identity
        )
        var portal = try Portal(
            folderURL: URL(fileURLWithPath: "/tmp/tab-a"),
            frame: CGRect(x: 40, y: 500, width: 320, height: 240),
            display: coordinatorTestDisplay
        )
        let secondTabID = try portal.appendTab(folderURL: URL(fileURLWithPath: "/tmp/tab-b"))
        let store = PortalStoreSpy(portals: [portal])
        let factory = PortalWindowFactorySpy()
        let coordinator = PortalCoordinator(
            store: store,
            windowFactory: factory,
            displayNotificationCenter: NotificationCenter(),
            displaySnapshotProvider: { .success(snapshot) }
        )
        try await coordinator.restorePortals()

        let collapsedFirst = await coordinator.setCollapsed(true, for: portal.id, animated: false)
        XCTAssertTrue(collapsedFirst)
        try await coordinator.selectTab(secondTabID, in: portal.id)
        XCTAssertFalse(coordinator.portalStates[0].isCollapsed)
        XCTAssertEqual(coordinator.portalStates[0].selectedTabID, secondTabID)
        XCTAssertGreaterThan(coordinator.portalStates[0].frame.height, PortalViewController.tabBarHeight)

        let collapsedSecond = await coordinator.setCollapsed(true, for: portal.id, animated: false)
        XCTAssertTrue(collapsedSecond)
        coordinator.showPortal(portal.id)
        await coordinator.waitForTabMutationForTesting()
        await coordinator.waitForPersistenceForTesting()
        XCTAssertFalse(coordinator.portalStates[0].isCollapsed)
    }

    @MainActor
    func testExpandRejectedWhenFullScreenLeavesNoRoom() async throws {
        let tinyDisplay = DisplayDescriptor(
            identity: DisplayIdentity(rawValue: "tiny-display"),
            visibleFrame: CGRect(x: 0, y: 0, width: 360, height: 320)
        )
        let snapshot = try DisplaySnapshot(
            displays: [tinyDisplay],
            primaryDisplay: tinyDisplay.identity
        )
        let top = try Portal(
            folderURL: URL(fileURLWithPath: "/tmp/tiny-top"),
            frame: CGRect(x: 8, y: 272, width: 320, height: PortalViewController.tabBarHeight),
            display: tinyDisplay,
            isCollapsed: true
        )
        let filler = try Portal(
            folderURL: URL(fileURLWithPath: "/tmp/tiny-filler"),
            frame: CGRect(x: 8, y: 8, width: 320, height: 256),
            display: tinyDisplay
        )
        let store = PortalStoreSpy(portals: [top, filler])
        let factory = PortalWindowFactorySpy()
        let coordinator = PortalCoordinator(
            store: store,
            windowFactory: factory,
            displayNotificationCenter: NotificationCenter(),
            displaySnapshotProvider: { .success(snapshot) }
        )
        try await coordinator.restorePortals()

        let expanded = await coordinator.setCollapsed(false, for: top.id, animated: false)
        XCTAssertFalse(expanded)
        XCTAssertTrue(coordinator.portalStates[0].isCollapsed)
        XCTAssertEqual(coordinator.portalStates[0].frame.height, PortalViewController.tabBarHeight)
    }

    @MainActor
    func testTopologyRefreshDuringExpandAnimationSynchronizesWindowCollapsedState() async throws {
        let snapshot = try DisplaySnapshot(
            displays: [coordinatorTestDisplay],
            primaryDisplay: coordinatorTestDisplay.identity
        )
        let portal = try Portal(
            folderURL: URL(fileURLWithPath: "/tmp/expand-interrupt"),
            frame: CGRect(x: 40, y: 500, width: 320, height: 240),
            display: coordinatorTestDisplay
        )
        let store = PortalStoreSpy(portals: [portal])
        let factory = PortalWindowFactorySpy()
        let coordinator = PortalCoordinator(
            store: store,
            windowFactory: factory,
            displayNotificationCenter: NotificationCenter(),
            displaySnapshotProvider: { .success(snapshot) }
        )
        try await coordinator.restorePortals()
        let didCollapse = await coordinator.setCollapsed(true, for: portal.id, animated: false)
        XCTAssertTrue(didCollapse)
        XCTAssertTrue(factory.windows[0].isCollapsed)

        // Start animated expand, then immediately interrupt with topology refresh.
        let didExpand = await coordinator.setCollapsed(false, for: portal.id, animated: true)
        XCTAssertTrue(didExpand)
        coordinator.reconcileDisplayTopology(.success(snapshot))
        await coordinator.waitForPersistenceForTesting()

        XCTAssertFalse(coordinator.portalStates[0].isCollapsed)
        XCTAssertFalse(factory.windows[0].isCollapsed)
    }

    @MainActor
    func testRapidDoubleToggleFlipsBackToExpandedState() async throws {
        let snapshot = try DisplaySnapshot(
            displays: [coordinatorTestDisplay],
            primaryDisplay: coordinatorTestDisplay.identity
        )
        let portal = try Portal(
            folderURL: URL(fileURLWithPath: "/tmp/double-toggle"),
            frame: CGRect(x: 40, y: 500, width: 320, height: 240),
            display: coordinatorTestDisplay
        )
        let store = SuspendingPortalStore(portals: [portal])
        let factory = PortalWindowFactorySpy()
        let coordinator = PortalCoordinator(
            store: store,
            windowFactory: factory,
            displayNotificationCenter: NotificationCenter(),
            displaySnapshotProvider: { .success(snapshot) }
        )
        try await coordinator.restorePortals()

        await store.suspendNextSave()
        let first = Task { @MainActor in
            await coordinator.toggleCollapsed(for: portal.id, animated: false)
        }
        await store.waitUntilSaveIsSuspended()
        let second = Task { @MainActor in
            await coordinator.toggleCollapsed(for: portal.id, animated: false)
        }
        await store.resumeSave()
        let firstResult = await first.value
        let secondResult = await second.value

        XCTAssertTrue(firstResult)
        XCTAssertTrue(secondResult)
        XCTAssertFalse(coordinator.portalStates[0].isCollapsed)
        XCTAssertFalse(factory.windows[0].isCollapsed)
    }

    @MainActor
    func testCollapsedNeighborRejectingPlacementDuringSaveMarksDeferredTopologyRetry() async throws {
        let snapshot = try DisplaySnapshot(
            displays: [coordinatorTestDisplay],
            primaryDisplay: coordinatorTestDisplay.identity
        )
        let top = try Portal(
            folderURL: URL(fileURLWithPath: "/tmp/acc-top"),
            frame: CGRect(x: 40, y: 600, width: 320, height: 240),
            display: coordinatorTestDisplay
        )
        let bottom = try Portal(
            folderURL: URL(fileURLWithPath: "/tmp/acc-bottom"),
            frame: CGRect(x: 40, y: 352, width: 320, height: 240),
            display: coordinatorTestDisplay
        )
        let store = SuspendingPortalStore(portals: [top, bottom])
        let factory = PortalWindowFactorySpy()
        let coordinator = PortalCoordinator(
            store: store,
            windowFactory: factory,
            displayNotificationCenter: NotificationCenter(),
            displaySnapshotProvider: { .success(snapshot) }
        )
        try await coordinator.restorePortals()

        await store.suspendNextSave()
        let collapseTask = Task { @MainActor in
            await coordinator.setCollapsed(true, for: top.id, animated: false)
        }
        await store.waitUntilSaveIsSuspended()
        // Simulate user starting a drag on the neighbor window while store.save is suspended.
        factory.windows[1].acceptsSystemPlacement = false
        await store.resumeSave()
        let result = await collapseTask.value

        XCTAssertTrue(result)
        // Re-allow system placement and trigger cancellation callback -> deferred topology converges.
        factory.windows[1].acceptsSystemPlacement = true
        factory.windows[1].onUserPlacementInteractionCancelled?()
        await coordinator.waitForPersistenceForTesting()
        XCTAssertEqual(factory.windows[1].presentedFrame, coordinator.portalStates[1].frame)
    }

    @MainActor
    func testResizingNeighborIntoFreedSpaceAndRepairingOverflowPreserveCollapsedState() async throws {
        let snapshot = try DisplaySnapshot(
            displays: [coordinatorTestDisplay],
            primaryDisplay: coordinatorTestDisplay.identity
        )
        let top = try Portal(
            folderURL: URL(fileURLWithPath: "/tmp/resize-top"),
            frame: CGRect(x: 40, y: 600, width: 320, height: 240),
            display: coordinatorTestDisplay
        )
        let bottom = try Portal(
            folderURL: URL(fileURLWithPath: "/tmp/resize-bottom"),
            frame: CGRect(x: 40, y: 352, width: 320, height: 240),
            display: coordinatorTestDisplay
        )
        let store = PortalStoreSpy(portals: [top, bottom])
        let factory = PortalWindowFactorySpy()
        let coordinator = PortalCoordinator(
            store: store,
            windowFactory: factory,
            displayNotificationCenter: NotificationCenter(),
            displaySnapshotProvider: { .success(snapshot) }
        )
        try await coordinator.restorePortals()
        let didCollapse = await coordinator.setCollapsed(true, for: top.id, animated: false)
        XCTAssertTrue(didCollapse)

        let expandedBottomFrame = CGRect(x: 40, y: 400, width: 320, height: 390)
        factory.windows[1].simulateUserResizeCommit(
            expandedBottomFrame,
            capacity: try GridCapacity(columns: 4, rows: 3)
        )
        await coordinator.waitForPersistenceForTesting()
        XCTAssertTrue(coordinator.portalStates[0].isCollapsed)
        XCTAssertEqual(coordinator.portalStates[1].gridCapacity, try GridCapacity(columns: 4, rows: 3))

        // Move neighbor out of bounds and verify repair fixes it while keeping top collapsed.
        factory.windows[1].presentedFrame = CGRect(x: 40, y: -120, width: 320, height: 390)
        let repaired = try await coordinator.repairPanelPositions()
        XCTAssertGreaterThan(repaired, 0)
        XCTAssertTrue(coordinator.portalStates[0].isCollapsed)
    }

    @MainActor
    func testDisplayRoundTripWithExpandResolvesRememberedCollapsedLayoutWithoutOverlap() async throws {
        let displayA = DisplayDescriptor(
            identity: DisplayIdentity(rawValue: "display-a"),
            visibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 900)
        )
        let displayB = DisplayDescriptor(
            identity: DisplayIdentity(rawValue: "display-b"),
            visibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 900)
        )
        let snapshotA = try DisplaySnapshot(displays: [displayA], primaryDisplay: displayA.identity)
        let snapshotB = try DisplaySnapshot(displays: [displayB], primaryDisplay: displayB.identity)
        let snapshotBox = DisplaySnapshotResultBox(.success(snapshotA))

        let top = try Portal(
            folderURL: URL(fileURLWithPath: "/tmp/rt-top"),
            frame: CGRect(x: 40, y: 600, width: 320, height: 240),
            display: displayA
        )
        let bottom = try Portal(
            folderURL: URL(fileURLWithPath: "/tmp/rt-bottom"),
            frame: CGRect(x: 40, y: 352, width: 320, height: 240),
            display: displayA
        )
        let store = PortalStoreSpy(portals: [top, bottom])
        let factory = PortalWindowFactorySpy()
        let coordinator = PortalCoordinator(
            store: store,
            windowFactory: factory,
            displayNotificationCenter: NotificationCenter(),
            displaySnapshotProvider: { snapshotBox.result }
        )
        try await coordinator.restorePortals()
        let didCollapse = await coordinator.setCollapsed(true, for: top.id, animated: false)
        XCTAssertTrue(didCollapse)

        // Switch to B and expand.
        snapshotBox.result = .success(snapshotB)
        coordinator.reconcileDisplayTopology(.success(snapshotB))
        await coordinator.waitForPersistenceForTesting()
        let didExpand = await coordinator.setCollapsed(false, for: top.id, animated: false)
        XCTAssertTrue(didExpand)

        // Switch back to A: remembered A frames were collapsed, current state is expanded.
        snapshotBox.result = .success(snapshotA)
        coordinator.reconcileDisplayTopology(.success(snapshotA))
        await coordinator.waitForPersistenceForTesting()

        let frameTop = try XCTUnwrap(factory.windows[0].presentedFrame)
        let frameBottom = try XCTUnwrap(factory.windows[1].presentedFrame)
        XCTAssertTrue(try PortalFrameConstraints.isValidPlacement(
            frame: frameTop,
            visibleFrame: displayA.visibleFrame,
            otherPortalFrames: [frameBottom],
            minimumGap: PortalAppearancePreferences.defaults.spacing.points
        ))
    }

    @MainActor
    func testDragCompletingDuringCollapseSaveNormalizesHeightToCollapsedBar() async throws {
        let snapshot = try DisplaySnapshot(
            displays: [coordinatorTestDisplay],
            primaryDisplay: coordinatorTestDisplay.identity
        )
        let portal = try Portal(
            folderURL: URL(fileURLWithPath: "/tmp/drag-during-collapse-save"),
            frame: CGRect(x: 40, y: 500, width: 320, height: 240),
            display: coordinatorTestDisplay
        )
        let store = SuspendingPortalStore(portals: [portal])
        let factory = PortalWindowFactorySpy()
        let coordinator = PortalCoordinator(
            store: store,
            windowFactory: factory,
            displayNotificationCenter: NotificationCenter(),
            displaySnapshotProvider: { .success(snapshot) }
        )
        try await coordinator.restorePortals()

        await store.suspendNextSave()
        let collapseTask = Task { @MainActor in
            await coordinator.setCollapsed(true, for: portal.id, animated: false)
        }
        await store.waitUntilSaveIsSuspended()
        // Drag commit carries stale expanded height (240pt) from before collapse finished saving.
        factory.windows[0].simulateUserPlacementCommit(CGRect(x: 120, y: 500, width: 320, height: 240))
        await store.resumeSave()
        let didCollapse = await collapseTask.value
        await coordinator.waitForPersistenceForTesting()

        XCTAssertTrue(didCollapse)
        XCTAssertTrue(coordinator.portalStates[0].isCollapsed)
        XCTAssertEqual(coordinator.portalStates[0].frame.height, PortalViewController.tabBarHeight)
        XCTAssertEqual(coordinator.portalStates[0].frame.minX, 120)
    }

    @MainActor
    func testNeighborCollapseDuringExpandAnimationFinishesExpandingWindow() async throws {
        let snapshot = try DisplaySnapshot(
            displays: [coordinatorTestDisplay],
            primaryDisplay: coordinatorTestDisplay.identity
        )
        let top = try Portal(
            folderURL: URL(fileURLWithPath: "/tmp/neighbor-top"),
            frame: CGRect(x: 40, y: 600, width: 320, height: 240),
            display: coordinatorTestDisplay
        )
        let bottom = try Portal(
            folderURL: URL(fileURLWithPath: "/tmp/neighbor-bottom"),
            frame: CGRect(x: 40, y: 552, width: 320, height: PortalViewController.tabBarHeight),
            display: coordinatorTestDisplay,
            isCollapsed: true
        )
        let store = PortalStoreSpy(portals: [top, bottom])
        let factory = PortalWindowFactorySpy()
        let coordinator = PortalCoordinator(
            store: store,
            windowFactory: factory,
            displayNotificationCenter: NotificationCenter(),
            displaySnapshotProvider: { .success(snapshot) }
        )
        try await coordinator.restorePortals()

        let expandBottom = await coordinator.setCollapsed(false, for: bottom.id, animated: true)
        XCTAssertTrue(expandBottom)
        let collapseTop = await coordinator.setCollapsed(true, for: top.id, animated: true)
        XCTAssertTrue(collapseTop)
        try await Task.sleep(for: .milliseconds(350))

        XCTAssertFalse(coordinator.portalStates[1].isCollapsed)
        XCTAssertFalse(factory.windows[1].isCollapsed)
        XCTAssertTrue(coordinator.portalStates[0].isCollapsed)
        XCTAssertTrue(factory.windows[0].isCollapsed)
    }

    @MainActor
    func testSameDisplayHeightIncreaseRestoresClampedExpandedPortalAndKeepsIt() async throws {
        let capacity = try GridCapacity(columns: 4, rows: 3)
        let idealContent = PortalViewController.contentSize(for: capacity, iconLayout: .fixed(.medium))
        let idealFrameSize = NSWindow.frameRect(
            forContentRect: NSRect(origin: .zero, size: idealContent),
            styleMask: PortalWindow.windowStyleMask
        ).size
        let spacing = PortalAppearancePreferences.defaults.spacing.points
        let shortDisplay = DisplayDescriptor(
            identity: DisplayIdentity(rawValue: "same-display"),
            visibleFrame: CGRect(x: 0, y: 0, width: 1200, height: idealFrameSize.height - 60)
        )
        let tallDisplay = DisplayDescriptor(
            identity: DisplayIdentity(rawValue: "same-display"),
            visibleFrame: CGRect(x: 0, y: 0, width: 1200, height: idealFrameSize.height + 200)
        )
        let snapshotBox = DisplaySnapshotResultBox(.success(try DisplaySnapshot(
            displays: [shortDisplay],
            primaryDisplay: shortDisplay.identity
        )))
        let collapsedPortal = try Portal(
            folderURL: URL(fileURLWithPath: "/tmp/clamped-same-display"),
            frame: CGRect(x: 40, y: shortDisplay.visibleFrame.maxY - spacing - PortalViewController.tabBarHeight, width: idealFrameSize.width, height: PortalViewController.tabBarHeight),
            display: shortDisplay,
            gridCapacity: capacity,
            isCollapsed: true
        )
        let store = PortalStoreSpy(portals: [collapsedPortal])
        let factory = PortalWindowFactorySpy()
        let coordinator = PortalCoordinator(
            store: store,
            windowFactory: factory,
            displayNotificationCenter: NotificationCenter(),
            displaySnapshotProvider: { snapshotBox.result }
        )
        try await coordinator.restorePortals()
        let didExpand = await coordinator.setCollapsed(false, for: collapsedPortal.id, animated: false)
        XCTAssertTrue(didExpand)
        XCTAssertLessThan(coordinator.portalStates[0].frame.height, idealFrameSize.height)

        // Same DisplayIdentity switches to taller visibleFrame.
        let tallSnapshot = try DisplaySnapshot(displays: [tallDisplay], primaryDisplay: tallDisplay.identity)
        snapshotBox.result = .success(tallSnapshot)
        coordinator.reconcileDisplayTopology(.success(tallSnapshot))
        await coordinator.waitForPersistenceForTesting()
        XCTAssertEqual(factory.windows[0].presentedFrame?.height, idealFrameSize.height)

        // Subsequent same-display topology refresh must keep the restored height.
        coordinator.reconcileDisplayTopology(.success(tallSnapshot))
        await coordinator.waitForPersistenceForTesting()
        XCTAssertEqual(factory.windows[0].presentedFrame?.height, idealFrameSize.height)
    }

    @MainActor
    func testReplaceLayoutWithSameIDCollapsedPortalIgnoresStaleExpandAnimation() async throws {
        let snapshot = try DisplaySnapshot(
            displays: [coordinatorTestDisplay],
            primaryDisplay: coordinatorTestDisplay.identity
        )
        let portal = try Portal(
            folderURL: URL(fileURLWithPath: "/tmp/replace-same-id"),
            frame: CGRect(x: 40, y: 500, width: 320, height: PortalViewController.tabBarHeight),
            display: coordinatorTestDisplay,
            isCollapsed: true
        )
        let store = PortalStoreSpy(portals: [portal])
        let factory = PortalWindowFactorySpy()
        let coordinator = PortalCoordinator(
            store: store,
            windowFactory: factory,
            displayNotificationCenter: NotificationCenter(),
            displaySnapshotProvider: { .success(snapshot) }
        )
        try await coordinator.restorePortals()

        let didExpand = await coordinator.setCollapsed(false, for: portal.id, animated: true)
        XCTAssertTrue(didExpand)

        let backup = AlcoveLayoutBackup(
            global: AlcoveLayoutBackupGlobal(
                iconSize: .medium,
                backgroundStyle: .highTransparency,
                surfaceStyle: .liquidGlass,
                spacing: .medium,
                cornerRadius: .medium,
                shadowEnabled: false
            ),
            portals: [
                AlcoveLayoutBackupPortal(
                    id: portal.id,
                    sortOrder: .name,
                    tint: .default,
                    isPinned: false,
                    isCollapsed: true,
                    normalizedAnchor: try NormalizedAnchor(x: 0.2, y: 0.8),
                    size: CGSize(width: 320, height: PortalViewController.tabBarHeight),
                    gridCapacity: .minimum,
                    folderURLs: [],
                    selectedFolderIndex: nil
                ),
            ]
        )
        try await coordinator.replaceLayout(with: backup)
        try await Task.sleep(for: .milliseconds(350))

        XCTAssertTrue(coordinator.portalStates[0].isCollapsed)
        XCTAssertTrue(factory.windows.last?.isCollapsed == true)
    }

    @MainActor
    func testDragDuringExpandAnimationNormalizesIntermediateHeightToExpandedHeight() async throws {
        let snapshot = try DisplaySnapshot(
            displays: [coordinatorTestDisplay],
            primaryDisplay: coordinatorTestDisplay.identity
        )
        let portal = try Portal(
            folderURL: URL(fileURLWithPath: "/tmp/drag-mid-expand"),
            frame: CGRect(x: 40, y: 700, width: 320, height: PortalViewController.tabBarHeight),
            display: coordinatorTestDisplay,
            isCollapsed: true
        )
        let store = PortalStoreSpy(portals: [portal])
        let factory = PortalWindowFactorySpy()
        let coordinator = PortalCoordinator(
            store: store,
            windowFactory: factory,
            displayNotificationCenter: NotificationCenter(),
            displaySnapshotProvider: { .success(snapshot) }
        )
        try await coordinator.restorePortals()

        let didExpand = await coordinator.setCollapsed(false, for: portal.id, animated: true)
        XCTAssertTrue(didExpand)
        let expectedExpandedHeight = coordinator.portalStates[0].frame.height
        // Simulate a drag committing an interpolated mid-animation height (140pt).
        factory.windows[0].simulateUserPlacementCommit(CGRect(x: 80, y: 600, width: 320, height: 140))
        await coordinator.waitForPersistenceForTesting()

        XCTAssertFalse(coordinator.portalStates[0].isCollapsed)
        XCTAssertEqual(coordinator.portalStates[0].frame.height, expectedExpandedHeight)
    }

    @MainActor
    func testWideToNarrowToWideRestoresClampedWidthAndHeight() async throws {
        let capacity = try GridCapacity(columns: 4, rows: 3)
        let idealContent = PortalViewController.contentSize(for: capacity, iconLayout: .fixed(.medium))
        let idealFrameSize = NSWindow.frameRect(
            forContentRect: NSRect(origin: .zero, size: idealContent),
            styleMask: PortalWindow.windowStyleMask
        ).size
        let spacing = PortalAppearancePreferences.defaults.spacing.points
        let wideDisplay = DisplayDescriptor(
            identity: DisplayIdentity(rawValue: "wide-display"),
            visibleFrame: CGRect(x: 0, y: 0, width: idealFrameSize.width + 400, height: idealFrameSize.height + 300)
        )
        let narrowShortDisplay = DisplayDescriptor(
            identity: DisplayIdentity(rawValue: "narrow-short-display"),
            visibleFrame: CGRect(x: 0, y: 0, width: idealFrameSize.width - 40, height: idealFrameSize.height - 40)
        )
        let snapshotWide = try DisplaySnapshot(displays: [wideDisplay], primaryDisplay: wideDisplay.identity)
        let snapshotNarrow = try DisplaySnapshot(displays: [narrowShortDisplay], primaryDisplay: narrowShortDisplay.identity)
        let snapshotBox = DisplaySnapshotResultBox(.success(snapshotWide))

        let portal = try Portal(
            folderURL: URL(fileURLWithPath: "/tmp/wide-narrow-wide"),
            frame: CGRect(
                x: 40,
                y: wideDisplay.visibleFrame.maxY - spacing - PortalViewController.tabBarHeight,
                width: idealFrameSize.width,
                height: PortalViewController.tabBarHeight
            ),
            display: wideDisplay,
            gridCapacity: capacity,
            isCollapsed: true
        )
        let store = PortalStoreSpy(portals: [portal])
        let factory = PortalWindowFactorySpy()
        let coordinator = PortalCoordinator(
            store: store,
            windowFactory: factory,
            displayNotificationCenter: NotificationCenter(),
            displaySnapshotProvider: { snapshotBox.result }
        )
        try await coordinator.restorePortals()

        snapshotBox.result = .success(snapshotNarrow)
        coordinator.reconcileDisplayTopology(.success(snapshotNarrow))
        await coordinator.waitForPersistenceForTesting()
        let didExpand = await coordinator.setCollapsed(false, for: portal.id, animated: false)
        XCTAssertTrue(didExpand)
        XCTAssertLessThan(coordinator.portalStates[0].frame.width, idealFrameSize.width)
        XCTAssertLessThan(coordinator.portalStates[0].frame.height, idealFrameSize.height)

        snapshotBox.result = .success(snapshotWide)
        coordinator.reconcileDisplayTopology(.success(snapshotWide))
        await coordinator.waitForPersistenceForTesting()
        XCTAssertEqual(factory.windows[0].presentedFrame?.size, idealFrameSize)
    }

    @MainActor
    func testDisplayRoundTripKeepsStackedNeighborsInSameColumn() async throws {
        let displayA = DisplayDescriptor(
            identity: DisplayIdentity(rawValue: "stack-a"),
            visibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 900)
        )
        let displayB = DisplayDescriptor(
            identity: DisplayIdentity(rawValue: "stack-b"),
            visibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 900)
        )
        let snapshotA = try DisplaySnapshot(displays: [displayA], primaryDisplay: displayA.identity)
        let snapshotB = try DisplaySnapshot(displays: [displayB], primaryDisplay: displayB.identity)
        let snapshotBox = DisplaySnapshotResultBox(.success(snapshotA))

        let top = try Portal(
            folderURL: URL(fileURLWithPath: "/tmp/stack-top"),
            frame: CGRect(x: 40, y: 560, width: 320, height: 300),
            display: displayA
        )
        let bottom = try Portal(
            folderURL: URL(fileURLWithPath: "/tmp/stack-bottom"),
            frame: CGRect(x: 40, y: 252, width: 320, height: 300),
            display: displayA
        )
        let store = PortalStoreSpy(portals: [top, bottom])
        let factory = PortalWindowFactorySpy()
        let coordinator = PortalCoordinator(
            store: store,
            windowFactory: factory,
            displayNotificationCenter: NotificationCenter(),
            displaySnapshotProvider: { snapshotBox.result }
        )
        try await coordinator.restorePortals()
        let didCollapse = await coordinator.setCollapsed(true, for: top.id, animated: false)
        XCTAssertTrue(didCollapse)

        snapshotBox.result = .success(snapshotB)
        coordinator.reconcileDisplayTopology(.success(snapshotB))
        await coordinator.waitForPersistenceForTesting()
        let didExpand = await coordinator.setCollapsed(false, for: top.id, animated: false)
        XCTAssertTrue(didExpand)

        snapshotBox.result = .success(snapshotA)
        coordinator.reconcileDisplayTopology(.success(snapshotA))
        await coordinator.waitForPersistenceForTesting()

        let frameTop = try XCTUnwrap(factory.windows[0].presentedFrame)
        let frameBottom = try XCTUnwrap(factory.windows[1].presentedFrame)
        XCTAssertEqual(frameTop.minX, 40)
        XCTAssertEqual(frameBottom.minX, 40)
        XCTAssertLessThan(frameBottom.maxY, frameTop.minY)
    }

    @MainActor
    func testRestoreNormalizesMalformedCollapsedAndExpandedHeights() async throws {
        let snapshot = try DisplaySnapshot(
            displays: [coordinatorTestDisplay],
            primaryDisplay: coordinatorTestDisplay.identity
        )
        let malformedCollapsed = try Portal(
            folderURL: URL(fileURLWithPath: "/tmp/malformed-collapsed"),
            frame: CGRect(x: 40, y: 500, width: 320, height: 240),
            display: coordinatorTestDisplay,
            isCollapsed: true
        )
        let malformedExpanded = try Portal(
            folderURL: URL(fileURLWithPath: "/tmp/malformed-expanded"),
            frame: CGRect(x: 420, y: 500, width: 320, height: PortalViewController.tabBarHeight),
            display: coordinatorTestDisplay,
            isCollapsed: false
        )
        let store = PortalStoreSpy(portals: [malformedCollapsed, malformedExpanded])
        let factory = PortalWindowFactorySpy()
        let coordinator = PortalCoordinator(
            store: store,
            windowFactory: factory,
            displayNotificationCenter: NotificationCenter(),
            displaySnapshotProvider: { .success(snapshot) }
        )
        try await coordinator.restorePortals()

        XCTAssertEqual(factory.windows[0].presentedFrame?.height, PortalViewController.tabBarHeight)
        XCTAssertGreaterThan(factory.windows[1].presentedFrame?.height ?? 0, PortalViewController.tabBarHeight)
    }

    @MainActor
    func testShowPortalWhileCollapseSaveIsSuspendedStillExpandsPortal() async throws {
        let snapshot = try DisplaySnapshot(
            displays: [coordinatorTestDisplay],
            primaryDisplay: coordinatorTestDisplay.identity
        )
        let portal = try Portal(
            folderURL: URL(fileURLWithPath: "/tmp/show-during-collapse-save"),
            frame: CGRect(x: 40, y: 500, width: 320, height: 240),
            display: coordinatorTestDisplay
        )
        let store = SuspendingPortalStore(portals: [portal])
        let factory = PortalWindowFactorySpy()
        let coordinator = PortalCoordinator(
            store: store,
            windowFactory: factory,
            displayNotificationCenter: NotificationCenter(),
            displaySnapshotProvider: { .success(snapshot) }
        )
        try await coordinator.restorePortals()

        await store.suspendNextSave()
        let collapseTask = Task { @MainActor in
            await coordinator.setCollapsed(true, for: portal.id, animated: false)
        }
        await store.waitUntilSaveIsSuspended()
        coordinator.showPortal(portal.id)
        await store.resumeSave()
        _ = await collapseTask.value
        await coordinator.waitForTabMutationForTesting()
        await coordinator.waitForPersistenceForTesting()

        XCTAssertFalse(coordinator.portalStates[0].isCollapsed)
        XCTAssertFalse(factory.windows[0].isCollapsed)
    }

    @MainActor
    func testLateResizeDuringCollapseSaveNormalizesCollapsedHeightToTabBarHeight() async throws {
        let snapshot = try DisplaySnapshot(
            displays: [coordinatorTestDisplay],
            primaryDisplay: coordinatorTestDisplay.identity
        )
        let portal = try Portal(
            folderURL: URL(fileURLWithPath: "/tmp/late-resize-collapse"),
            frame: CGRect(x: 40, y: 500, width: 320, height: 240),
            display: coordinatorTestDisplay
        )
        let store = SuspendingPortalStore(portals: [portal])
        let factory = PortalWindowFactorySpy()
        let coordinator = PortalCoordinator(
            store: store,
            windowFactory: factory,
            displayNotificationCenter: NotificationCenter(),
            displaySnapshotProvider: { .success(snapshot) }
        )
        try await coordinator.restorePortals()

        await store.suspendNextSave()
        let collapseTask = Task { @MainActor in
            await coordinator.setCollapsed(true, for: portal.id, animated: false)
        }
        await store.waitUntilSaveIsSuspended()
        let resizedCapacity = try GridCapacity(columns: 4, rows: 3)
        factory.windows[0].simulateUserResizeCommit(
            CGRect(x: 40, y: 400, width: 420, height: 340),
            capacity: resizedCapacity
        )
        await store.resumeSave()
        let didCollapse = await collapseTask.value
        await coordinator.waitForPersistenceForTesting()

        XCTAssertTrue(didCollapse)
        XCTAssertTrue(coordinator.portalStates[0].isCollapsed)
        XCTAssertEqual(coordinator.portalStates[0].gridCapacity, resizedCapacity)
        XCTAssertEqual(coordinator.portalStates[0].frame.height, PortalViewController.tabBarHeight)
        XCTAssertEqual(coordinator.portalStates[0].frame.width, 420)
    }

    @MainActor
    func testClampedCollapsedPortalExportsAndReimportsOnSameNarrowDisplay() async throws {
        let narrowDisplay = DisplayDescriptor(
            identity: DisplayIdentity(rawValue: "narrow-import"),
            visibleFrame: CGRect(x: 0, y: 0, width: 1000, height: 800)
        )
        let snapshot = try DisplaySnapshot(
            displays: [narrowDisplay],
            primaryDisplay: narrowDisplay.identity
        )
        let oversizedWidthCapacity = try GridCapacity(columns: 12, rows: 2)
        let clampedPortal = try Portal(
            frame: CGRect(x: 8, y: 700, width: 984, height: PortalViewController.tabBarHeight),
            display: narrowDisplay,
            gridCapacity: oversizedWidthCapacity,
            isCollapsed: true
        )
        let store = PortalStoreSpy(portals: [clampedPortal])
        let factory = PortalWindowFactorySpy()
        let coordinator = PortalCoordinator(
            store: store,
            windowFactory: factory,
            displayNotificationCenter: NotificationCenter(),
            displaySnapshotProvider: { .success(snapshot) }
        )
        try await coordinator.restorePortals()

        let exportedData = try AlcoveLayoutBackupCodec.encode(
            portals: coordinator.exportablePortals(),
            appearance: .defaults
        )
        let decoded = try AlcoveLayoutBackupCodec.decode(exportedData)
        try await coordinator.replaceLayout(with: decoded)

        XCTAssertEqual(coordinator.portalStates.count, 1)
        XCTAssertTrue(coordinator.portalStates[0].isCollapsed)
        XCTAssertEqual(coordinator.portalStates[0].gridCapacity, oversizedWidthCapacity)
        XCTAssertEqual(coordinator.portalStates[0].frame.height, PortalViewController.tabBarHeight)
        let narrowUsableWidth = narrowDisplay.visibleFrame.width - PortalAppearancePreferences.defaults.spacing.points * 2
        XCTAssertLessThanOrEqual(coordinator.portalStates[0].frame.width, narrowUsableWidth)
    }

    @MainActor
    func testShowPortalRetriesAfterConcurrentNeighborDragFinishes() async throws {
        let snapshot = try DisplaySnapshot(
            displays: [coordinatorTestDisplay],
            primaryDisplay: coordinatorTestDisplay.identity
        )
        let portalA = try Portal(
            folderURL: URL(fileURLWithPath: "/tmp/show-retry-a"),
            frame: CGRect(x: 40, y: 500, width: 320, height: 240),
            display: coordinatorTestDisplay
        )
        let portalB = try Portal(
            folderURL: URL(fileURLWithPath: "/tmp/show-retry-b"),
            frame: CGRect(x: 420, y: 500, width: 320, height: 240),
            display: coordinatorTestDisplay
        )
        let store = SuspendingPortalStore(portals: [portalA, portalB])
        let factory = PortalWindowFactorySpy()
        let coordinator = PortalCoordinator(
            store: store,
            windowFactory: factory,
            displayNotificationCenter: NotificationCenter(),
            displaySnapshotProvider: { .success(snapshot) }
        )
        try await coordinator.restorePortals()

        await store.suspendNextSave()
        let collapseTask = Task { @MainActor in
            await coordinator.setCollapsed(true, for: portalA.id, animated: false)
        }
        await store.waitUntilSaveIsSuspended()
        coordinator.showPortal(portalA.id)
        // Finish dragging B while A's collapse save is still suspended.
        factory.windows[1].simulateUserPlacementCommit(CGRect(x: 460, y: 500, width: 320, height: 240))
        await store.resumeSave()
        _ = await collapseTask.value
        await coordinator.waitForTabMutationForTesting()
        await coordinator.waitForPersistenceForTesting()

        XCTAssertFalse(coordinator.portalStates[0].isCollapsed)
        XCTAssertFalse(factory.windows[0].isCollapsed)
    }

    @MainActor
    func testCollapsedWidePortalClampsWidthOnNarrowDisplayAndImportsCrossDisplay() async throws {
        let wideDisplay = DisplayDescriptor(
            identity: DisplayIdentity(rawValue: "wide-collapsed"),
            visibleFrame: CGRect(x: 0, y: 0, width: 1000, height: 800)
        )
        let narrowDisplay = DisplayDescriptor(
            identity: DisplayIdentity(rawValue: "narrow-collapsed"),
            visibleFrame: CGRect(x: 0, y: 0, width: 388, height: 388)
        )
        let snapshotWide = try DisplaySnapshot(displays: [wideDisplay], primaryDisplay: wideDisplay.identity)
        let snapshotNarrow = try DisplaySnapshot(displays: [narrowDisplay], primaryDisplay: narrowDisplay.identity)
        let snapshotBox = DisplaySnapshotResultBox(.success(snapshotWide))

        let capacity = try GridCapacity(columns: 4, rows: 3)
        let wideCollapsed = try Portal(
            frame: CGRect(x: 40, y: 700, width: 428, height: PortalViewController.tabBarHeight),
            display: wideDisplay,
            gridCapacity: capacity,
            isCollapsed: true
        )
        let store = PortalStoreSpy(portals: [wideCollapsed])
        let factory = PortalWindowFactorySpy()
        let coordinator = PortalCoordinator(
            store: store,
            windowFactory: factory,
            displayNotificationCenter: NotificationCenter(),
            displaySnapshotProvider: { snapshotBox.result }
        )
        try await coordinator.restorePortals()

        let exportedData = try AlcoveLayoutBackupCodec.encode(
            portals: coordinator.exportablePortals(),
            appearance: .defaults
        )
        let decoded = try AlcoveLayoutBackupCodec.decode(exportedData)

        // Switching to narrow display clamps collapsed bar width into usable bounds (376pt).
        snapshotBox.result = .success(snapshotNarrow)
        coordinator.reconcileDisplayTopology(.success(snapshotNarrow))
        await coordinator.waitForPersistenceForTesting()
        let spacing = PortalAppearancePreferences.defaults.spacing.points
        let narrowUsableWidth = narrowDisplay.visibleFrame.width - spacing * 2
        XCTAssertLessThanOrEqual(factory.windows[0].presentedFrame?.width ?? 0, narrowUsableWidth)

        // Importing the wide-screen collapsed backup directly onto the narrow display succeeds.
        try await coordinator.replaceLayout(with: decoded)
        XCTAssertEqual(coordinator.portalStates.count, 1)
        XCTAssertTrue(coordinator.portalStates[0].isCollapsed)
        XCTAssertLessThanOrEqual(coordinator.portalStates[0].frame.width, narrowUsableWidth)
    }

    @MainActor
    func testShowPortalRetriesWhenConcurrentInteractionCancelsWithoutCommit() async throws {
        let snapshot = try DisplaySnapshot(
            displays: [coordinatorTestDisplay],
            primaryDisplay: coordinatorTestDisplay.identity
        )
        let portalA = try Portal(
            folderURL: URL(fileURLWithPath: "/tmp/show-cancel-a"),
            frame: CGRect(x: 40, y: 500, width: 320, height: PortalViewController.tabBarHeight),
            display: coordinatorTestDisplay,
            isCollapsed: true
        )
        let portalB = try Portal(
            folderURL: URL(fileURLWithPath: "/tmp/show-cancel-b"),
            frame: CGRect(x: 420, y: 500, width: 320, height: 240),
            display: coordinatorTestDisplay
        )
        let store = PortalStoreSpy(portals: [portalA, portalB])
        let factory = PortalWindowFactorySpy()
        let coordinator = PortalCoordinator(
            store: store,
            windowFactory: factory,
            displayNotificationCenter: NotificationCenter(),
            displaySnapshotProvider: { .success(snapshot) }
        )
        try await coordinator.restorePortals()

        factory.windows[1].isUserPlacementInteractionActive = true
        coordinator.showPortal(portalA.id)
        await coordinator.waitForTabMutationForTesting()
        await coordinator.waitForPersistenceForTesting()
        XCTAssertTrue(coordinator.portalStates[0].isCollapsed)

        // Simulate drag cancelled (no movement commit).
        factory.windows[1].isUserPlacementInteractionActive = false
        factory.windows[1].onUserPlacementInteractionCancelled?()
        await coordinator.waitForTabMutationForTesting()
        await coordinator.waitForPersistenceForTesting()

        XCTAssertFalse(coordinator.portalStates[0].isCollapsed)
        XCTAssertFalse(factory.windows[0].isCollapsed)
    }

    @MainActor
    func testRepairPanelPositionsSyncsWindowCollapsedStateWhenInterruptingExpandAnimation() async throws {
        let wideDisplay = DisplayDescriptor(
            identity: DisplayIdentity(rawValue: "repair-expand-display"),
            visibleFrame: CGRect(x: 0, y: 0, width: 1200, height: 900)
        )
        let snapshotBox = DisplaySnapshotResultBox(.success(try DisplaySnapshot(
            displays: [wideDisplay],
            primaryDisplay: wideDisplay.identity
        )))
        let portal = try Portal(
            frame: CGRect(x: 100, y: 760, width: 320, height: PortalViewController.tabBarHeight),
            display: wideDisplay,
            isCollapsed: true
        )
        let store = PortalStoreSpy(portals: [portal])
        let factory = PortalWindowFactorySpy()
        let coordinator = PortalCoordinator(
            store: store,
            windowFactory: factory,
            displayNotificationCenter: NotificationCenter(),
            displaySnapshotProvider: { snapshotBox.result }
        )
        try await coordinator.restorePortals()
        XCTAssertTrue(factory.windows[0].isCollapsed)

        let didExpand = await coordinator.setCollapsed(false, for: portal.id, animated: true)
        XCTAssertTrue(didExpand)
        XCTAssertFalse(coordinator.portalStates[0].isCollapsed)
        // Simulate the mid-expand state where model state is already expanded while
        // the window awaits the 0.22s animation completion to uncollapse content.
        factory.windows[0].setCollapsed(true)

        // Shrink visible frame before the animation finishes so repair takes ownership
        // of the frame and invalidates the pending animation generation.
        let shorterDisplay = DisplayDescriptor(
            identity: DisplayIdentity(rawValue: "repair-expand-display"),
            visibleFrame: CGRect(x: 0, y: 0, width: 1200, height: 700)
        )
        snapshotBox.result = .success(try DisplaySnapshot(
            displays: [shorterDisplay],
            primaryDisplay: shorterDisplay.identity
        ))
        let repaired = try await coordinator.repairPanelPositions()
        XCTAssertEqual(repaired, 1)
        XCTAssertFalse(factory.windows[0].isCollapsed)

        // Let any invalidated animation completion fire and confirm state stays expanded.
        try await Task.sleep(for: .milliseconds(320))
        XCTAssertFalse(coordinator.portalStates[0].isCollapsed)
        XCTAssertFalse(factory.windows[0].isCollapsed)
    }

    @MainActor
    func testNarrowClampedExpandedPortalExportsAndReimportsOnSameNarrowDisplay() async throws {
        let wideDisplay = DisplayDescriptor(
            identity: DisplayIdentity(rawValue: "wide-roundtrip"),
            visibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080)
        )
        let narrowDisplay = DisplayDescriptor(
            identity: DisplayIdentity(rawValue: "narrow-roundtrip"),
            visibleFrame: CGRect(x: 0, y: 0, width: 520, height: 600)
        )
        let wideSnapshot = try DisplaySnapshot(
            displays: [wideDisplay],
            primaryDisplay: wideDisplay.identity
        )
        let narrowSnapshot = try DisplaySnapshot(
            displays: [narrowDisplay],
            primaryDisplay: narrowDisplay.identity
        )
        let snapshotBox = DisplaySnapshotResultBox(.success(wideSnapshot))
        let wideCapacity = try GridCapacity(columns: 6, rows: 3)
        let collapsedPortal = try Portal(
            frame: CGRect(x: 40, y: 500, width: 620, height: PortalViewController.tabBarHeight),
            display: wideDisplay,
            gridCapacity: wideCapacity,
            isCollapsed: true
        )
        let store = PortalStoreSpy(portals: [collapsedPortal])
        let factory = PortalWindowFactorySpy()
        let coordinator = PortalCoordinator(
            store: store,
            windowFactory: factory,
            displayNotificationCenter: NotificationCenter(),
            displaySnapshotProvider: { snapshotBox.result }
        )
        try await coordinator.restorePortals()

        snapshotBox.result = .success(narrowSnapshot)
        coordinator.reconcileDisplayTopology(.success(narrowSnapshot))
        await coordinator.waitForPersistenceForTesting()

        let expanded = await coordinator.setCollapsed(false, for: collapsedPortal.id, animated: false)
        XCTAssertTrue(expanded)
        XCTAssertFalse(coordinator.portalStates[0].isCollapsed)
        XCTAssertEqual(coordinator.portalStates[0].gridCapacity, wideCapacity)
        let spacing = PortalAppearancePreferences.defaults.spacing.points
        let narrowUsable = narrowDisplay.visibleFrame.insetBy(dx: spacing, dy: spacing)
        XCTAssertLessThanOrEqual(coordinator.portalStates[0].frame.width, narrowUsable.width)
        XCTAssertLessThanOrEqual(coordinator.portalStates[0].frame.height, narrowUsable.height)

        let exportedData = try AlcoveLayoutBackupCodec.encode(
            portals: coordinator.exportablePortals(),
            appearance: .defaults
        )
        let decoded = try AlcoveLayoutBackupCodec.decode(exportedData)
        try await coordinator.replaceLayout(with: decoded)

        XCTAssertEqual(coordinator.portalStates.count, 1)
        XCTAssertFalse(coordinator.portalStates[0].isCollapsed)
        XCTAssertEqual(coordinator.portalStates[0].gridCapacity, wideCapacity)
        XCTAssertLessThanOrEqual(coordinator.portalStates[0].frame.width, narrowUsable.width)
        XCTAssertLessThanOrEqual(coordinator.portalStates[0].frame.height, narrowUsable.height)
    }

    @MainActor
    func testCollapsedBarAllowsSpacingIncreaseAndIconSizeChangeOnNarrowDisplay() async throws {
        let narrowDisplay = DisplayDescriptor(
            identity: DisplayIdentity(rawValue: "narrow-appearance"),
            visibleFrame: CGRect(x: 0, y: 0, width: 520, height: 600)
        )
        let snapshot = try DisplaySnapshot(
            displays: [narrowDisplay],
            primaryDisplay: narrowDisplay.identity
        )
        let wideCapacity = try GridCapacity(columns: 10, rows: 2)
        let initialSpacing = PortalSpacing.small
        let initialUsableWidth = narrowDisplay.visibleFrame.width - initialSpacing.points * 2
        let clampedPortal = try Portal(
            frame: CGRect(
                x: initialSpacing.points,
                y: 500,
                width: initialUsableWidth,
                height: PortalViewController.tabBarHeight
            ),
            display: narrowDisplay,
            gridCapacity: wideCapacity,
            isCollapsed: true
        )
        let store = PortalStoreSpy(portals: [clampedPortal])
        let factory = PortalWindowFactorySpy()
        var initialAppearance = PortalAppearancePreferences.defaults
        initialAppearance.spacing = initialSpacing
        let coordinator = PortalCoordinator(
            store: store,
            windowFactory: factory,
            portalAppearance: initialAppearance,
            displayNotificationCenter: NotificationCenter(),
            displaySnapshotProvider: { .success(snapshot) }
        )
        try await coordinator.restorePortals()

        var largerIcon = initialAppearance
        largerIcon.iconSize = .large
        XCTAssertTrue(coordinator.updatePortalAppearance(largerIcon))
        await coordinator.waitForPersistenceForTesting()
        let initialSpacingUsableWidth = narrowDisplay.visibleFrame.width - initialSpacing.points * 2
        XCTAssertLessThanOrEqual(try XCTUnwrap(factory.windows[0].presentedFrame?.width), initialSpacingUsableWidth)
        XCTAssertLessThanOrEqual(coordinator.portalStates[0].frame.width, initialSpacingUsableWidth)
        XCTAssertEqual(coordinator.portalStates[0].gridCapacity, wideCapacity)

        var largerSpacing = largerIcon
        largerSpacing.spacing = .maximum
        XCTAssertTrue(coordinator.updatePortalAppearance(largerSpacing))
        await coordinator.waitForPersistenceForTesting()
        let maxUsableWidth = narrowDisplay.visibleFrame.width - PortalSpacing.maximum.points * 2
        XCTAssertLessThanOrEqual(try XCTUnwrap(factory.windows[0].presentedFrame?.width), maxUsableWidth)
        XCTAssertEqual(coordinator.portalStates[0].gridCapacity, wideCapacity)
    }

    @MainActor
    func testSelectTabOnCollapsedPortalStillSwitchesTabWhenExpandCannotFit() async throws {
        let tightDisplay = DisplayDescriptor(
            identity: DisplayIdentity(rawValue: "tight-select-tab"),
            visibleFrame: CGRect(x: 0, y: 0, width: 400, height: 340)
        )
        let snapshot = try DisplaySnapshot(
            displays: [tightDisplay],
            primaryDisplay: tightDisplay.identity
        )
        var collapsedPortal = try Portal(
            folderURL: URL(fileURLWithPath: "/tmp/tight-tab-a"),
            frame: CGRect(x: 8, y: 292, width: 320, height: PortalViewController.tabBarHeight),
            display: tightDisplay,
            isCollapsed: true
        )
        let secondTab = try collapsedPortal.appendTab(folderURL: URL(fileURLWithPath: "/tmp/tight-tab-b"))
        try collapsedPortal.selectTab(try XCTUnwrap(collapsedPortal.tabs.first?.id))
        let blocker = try Portal(
            frame: CGRect(x: 8, y: 8, width: 320, height: 276),
            display: tightDisplay
        )
        let store = PortalStoreSpy(portals: [collapsedPortal, blocker])
        let factory = PortalWindowFactorySpy()
        let coordinator = PortalCoordinator(
            store: store,
            windowFactory: factory,
            displayNotificationCenter: NotificationCenter(),
            displaySnapshotProvider: { .success(snapshot) }
        )
        try await coordinator.restorePortals()

        try await coordinator.selectTab(secondTab, in: collapsedPortal.id)

        XCTAssertEqual(coordinator.portalStates[0].selectedTabID, secondTab)
        XCTAssertTrue(coordinator.portalStates[0].isCollapsed)
        XCTAssertTrue(factory.windows[0].isCollapsed)
        let saves = await store.savedSnapshots()
        let saved = try XCTUnwrap(saves.last)
        XCTAssertEqual(saved[0].selectedTabID, secondTab)
        XCTAssertTrue(saved[0].isCollapsed)
    }

    @MainActor
    func testTwoPortalNarrowExpandedRoundTripPreservesBackupSizeOnSameScreen() async throws {
        let narrow520 = DisplayDescriptor(
            identity: DisplayIdentity(rawValue: "roundtrip-520"),
            visibleFrame: CGRect(x: 0, y: 0, width: 520, height: 600)
        )
        let medium900 = DisplayDescriptor(
            identity: DisplayIdentity(rawValue: "roundtrip-900"),
            visibleFrame: CGRect(x: 0, y: 0, width: 900, height: 440)
        )
        let snapshot520 = try DisplaySnapshot(displays: [narrow520], primaryDisplay: narrow520.identity)
        let snapshot900 = try DisplaySnapshot(displays: [medium900], primaryDisplay: medium900.identity)
        let snapshotBox = DisplaySnapshotResultBox(.success(snapshot520))
        let wideCapacity = try GridCapacity(columns: 10, rows: 2)
        let spacing = PortalAppearancePreferences.defaults.spacing.points
        let widePortal = try Portal(
            frame: CGRect(x: spacing, y: 200, width: 520 - spacing * 2, height: 316),
            display: narrow520,
            gridCapacity: wideCapacity
        )
        let store = PortalStoreSpy(portals: [widePortal])
        let factory = PortalWindowFactorySpy()
        let coordinator = PortalCoordinator(
            store: store,
            windowFactory: factory,
            displayNotificationCenter: NotificationCenter(),
            displaySnapshotProvider: { snapshotBox.result }
        )
        try await coordinator.restorePortals()

        snapshotBox.result = .success(snapshot900)
        coordinator.reconcileDisplayTopology(.success(snapshot900))
        await coordinator.waitForPersistenceForTesting()

        let firstWidth = coordinator.portalStates[0].frame.width
        try await coordinator.createPortal(
            for: nil,
            frame: CGRect(
                x: coordinator.portalStates[0].frame.maxX + spacing,
                y: 80,
                width: 328,
                height: 316
            )
        )
        XCTAssertEqual(coordinator.portalStates.count, 2)

        let exportedData = try AlcoveLayoutBackupCodec.encode(
            portals: coordinator.exportablePortals(),
            appearance: .defaults
        )
        let decoded = try AlcoveLayoutBackupCodec.decode(exportedData)
        try await coordinator.replaceLayout(with: decoded)

        XCTAssertEqual(coordinator.portalStates.count, 2)
        XCTAssertEqual(coordinator.portalStates[0].frame.width, firstWidth, accuracy: 0.5)
        XCTAssertEqual(coordinator.portalStates[0].gridCapacity, wideCapacity)
    }

    @MainActor
    func testQueuedShowPortalFromOldEpochDoesNotExpandSameIDPortalAfterReplaceLayout() async throws {
        let snapshot = try DisplaySnapshot(
            displays: [coordinatorTestDisplay],
            primaryDisplay: coordinatorTestDisplay.identity
        )
        let sharedID = PortalID(rawValue: UUID())
        let oldPortal = try Portal(
            id: sharedID,
            tabs: [],
            selectedTabID: nil,
            placement: try PlacementRecord(
                frame: CGRect(x: 40, y: 500, width: 320, height: PortalViewController.tabBarHeight),
                display: coordinatorTestDisplay
            ),
            isCollapsed: true
        )
        let store = SuspendingPortalStore(portals: [oldPortal])
        let factory = PortalWindowFactorySpy()
        let coordinator = PortalCoordinator(
            store: store,
            windowFactory: factory,
            displayNotificationCenter: NotificationCenter(),
            displaySnapshotProvider: { .success(snapshot) }
        )
        try await coordinator.restorePortals()

        let backup = AlcoveLayoutBackup(
            global: AlcoveLayoutBackupGlobal(
                iconSize: .medium,
                backgroundStyle: .highTransparency,
                surfaceStyle: .liquidGlass,
                spacing: .medium,
                cornerRadius: .medium,
                shadowEnabled: false
            ),
            portals: [
                AlcoveLayoutBackupPortal(
                    id: sharedID,
                    sortOrder: .name,
                    tint: .default,
                    isPinned: false,
                    isCollapsed: true,
                    normalizedAnchor: try NormalizedAnchor(x: 0.2, y: 0.8),
                    size: CGSize(width: 320, height: PortalViewController.tabBarHeight),
                    gridCapacity: .minimum,
                    folderURLs: [],
                    selectedFolderIndex: nil
                ),
            ]
        )

        await store.suspendNextSave()
        let replaceTask = Task { @MainActor in
            try await coordinator.replaceLayout(with: backup)
        }
        await store.waitUntilSaveIsSuspended()

        // Queue Show and double-click toggle against the old layout epoch while replaceLayout is awaiting save.
        coordinator.showPortal(sharedID)
        factory.windows[0].onToggleCollapse?()
        await store.resumeSave()
        try await replaceTask.value
        await coordinator.waitForTabMutationForTesting()
        await coordinator.waitForPersistenceForTesting()

        XCTAssertTrue(coordinator.portalStates[0].isCollapsed)
        XCTAssertEqual(factory.windows.count, 2)
        XCTAssertEqual(factory.windows.last?.isCollapsed, true)
    }

    @MainActor
    func testNarrowClampedExpandedPortalAllowsSmallerIconAndLargerSpacing() async throws {
        let narrowDisplay = DisplayDescriptor(
            identity: DisplayIdentity(rawValue: "narrow-expanded-appearance"),
            visibleFrame: CGRect(x: 0, y: 0, width: 520, height: 600)
        )
        let snapshot = try DisplaySnapshot(
            displays: [narrowDisplay],
            primaryDisplay: narrowDisplay.identity
        )
        let wideCapacity = try GridCapacity(columns: 10, rows: 2)
        let initialSpacing = PortalSpacing.medium
        let initialUsableWidth = narrowDisplay.visibleFrame.width - initialSpacing.points * 2
        let clampedExpanded = try Portal(
            frame: CGRect(
                x: initialSpacing.points,
                y: 200,
                width: initialUsableWidth,
                height: 316
            ),
            display: narrowDisplay,
            gridCapacity: wideCapacity,
            isCollapsed: false
        )
        let store = PortalStoreSpy(portals: [clampedExpanded])
        let factory = PortalWindowFactorySpy()
        var appearance = PortalAppearancePreferences.defaults
        appearance.spacing = initialSpacing
        let coordinator = PortalCoordinator(
            store: store,
            windowFactory: factory,
            portalAppearance: appearance,
            displayNotificationCenter: NotificationCenter(),
            displaySnapshotProvider: { .success(snapshot) }
        )
        try await coordinator.restorePortals()

        var smallerIcon = appearance
        smallerIcon.iconSize = .small
        XCTAssertTrue(coordinator.updatePortalAppearance(smallerIcon))
        await coordinator.waitForPersistenceForTesting()
        XCTAssertLessThanOrEqual(
            try XCTUnwrap(factory.windows[0].presentedFrame?.width),
            initialUsableWidth
        )
        XCTAssertEqual(coordinator.portalStates[0].gridCapacity, wideCapacity)

        var largerSpacing = smallerIcon
        largerSpacing.spacing = .maximum
        XCTAssertTrue(coordinator.updatePortalAppearance(largerSpacing))
        await coordinator.waitForPersistenceForTesting()
        let maxUsableWidth = narrowDisplay.visibleFrame.width - PortalSpacing.maximum.points * 2
        XCTAssertLessThanOrEqual(
            try XCTUnwrap(factory.windows[0].presentedFrame?.width),
            maxUsableWidth
        )
        XCTAssertEqual(coordinator.portalStates[0].gridCapacity, wideCapacity)

        // Same-display topology refresh must preserve the spacing-clamped expanded width.
        coordinator.reconcileDisplayTopology(.success(snapshot))
        await coordinator.waitForPersistenceForTesting()
        XCTAssertLessThanOrEqual(
            try XCTUnwrap(factory.windows[0].presentedFrame?.width),
            maxUsableWidth
        )
    }

    @MainActor
    func testRestoreRepairsMalformedShortExpandedPortalAndCollapsesCleanly() async throws {
        let snapshot = try DisplaySnapshot(
            displays: [coordinatorTestDisplay],
            primaryDisplay: coordinatorTestDisplay.identity
        )
        let shortExpanded = try Portal(
            frame: CGRect(x: 80, y: 500, width: 350, height: 60),
            display: coordinatorTestDisplay,
            isCollapsed: false
        )
        let minimumExpandedHeight = NSWindow.frameRect(
            forContentRect: NSRect(
                origin: .zero,
                size: PortalViewController.minimumContentSize(for: shortExpanded.iconLayout)
            ),
            styleMask: PortalWindow.windowStyleMask
        ).height
        let store = PortalStoreSpy(portals: [shortExpanded])
        let factory = PortalWindowFactorySpy()
        let coordinator = PortalCoordinator(
            store: store,
            windowFactory: factory,
            displayNotificationCenter: NotificationCenter(),
            displaySnapshotProvider: { .success(snapshot) }
        )
        try await coordinator.restorePortals()

        XCTAssertGreaterThanOrEqual(
            try XCTUnwrap(factory.windows[0].presentedFrame?.height),
            minimumExpandedHeight
        )
        XCTAssertFalse(coordinator.portalStates[0].isCollapsed)

        let collapsed = await coordinator.setCollapsed(true, for: shortExpanded.id, animated: false)
        XCTAssertTrue(collapsed)
        XCTAssertEqual(coordinator.portalStates[0].frame.height, PortalViewController.tabBarHeight)
        XCTAssertEqual(factory.windows[0].presentedFrame?.height, PortalViewController.tabBarHeight)
    }

    @MainActor
    func testMidExpandDragNearBottomEdgeClampsIntoUsableFrameWithoutError() async throws {
        let snapshot = try DisplaySnapshot(
            displays: [coordinatorTestDisplay],
            primaryDisplay: coordinatorTestDisplay.identity
        )
        let portal = try Portal(
            frame: CGRect(x: 40, y: 60, width: 320, height: PortalViewController.tabBarHeight),
            display: coordinatorTestDisplay,
            isCollapsed: true
        )
        let store = PortalStoreSpy(portals: [portal])
        let factory = PortalWindowFactorySpy()
        let coordinator = PortalCoordinator(
            store: store,
            windowFactory: factory,
            displayNotificationCenter: NotificationCenter(),
            displaySnapshotProvider: { .success(snapshot) }
        )
        try await coordinator.restorePortals()

        let didExpand = await coordinator.setCollapsed(false, for: portal.id, animated: true)
        XCTAssertTrue(didExpand)
        let spacing = PortalAppearancePreferences.defaults.spacing.points
        // Simulate a drag committing an intermediate height near the bottom edge
        // where maxY - targetHeight would otherwise fall below zero.
        factory.windows[0].simulateUserPlacementCommit(CGRect(x: 80, y: 54, width: 320, height: 140))
        await coordinator.waitForPersistenceForTesting()

        XCTAssertNil(coordinator.persistenceError)
        XCTAssertGreaterThanOrEqual(coordinator.portalStates[0].frame.minY, spacing)
    }

    @MainActor
    func testQueuedCollapseProjectsStaleFramesWhenDisplayShrinksBeforeExecution() async throws {
        let tallDisplay = DisplayDescriptor(
            identity: DisplayIdentity(rawValue: "shrink-during-collapse"),
            visibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 900)
        )
        let shortDisplay = DisplayDescriptor(
            identity: DisplayIdentity(rawValue: "shrink-during-collapse"),
            visibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 600)
        )
        let snapshotBox = DisplaySnapshotResultBox(.success(try DisplaySnapshot(
            displays: [tallDisplay],
            primaryDisplay: tallDisplay.identity
        )))
        let portal = try Portal(
            frame: CGRect(x: 40, y: 600, width: 320, height: 240),
            display: tallDisplay,
            isCollapsed: false
        )
        let store = SuspendingPortalStore(portals: [portal])
        let factory = PortalWindowFactorySpy()
        let coordinator = PortalCoordinator(
            store: store,
            windowFactory: factory,
            displayNotificationCenter: NotificationCenter(),
            displaySnapshotProvider: { snapshotBox.result }
        )
        try await coordinator.restorePortals()

        await store.suspendNextSave()
        let priorSaveTask = Task { @MainActor in
            await coordinator.setPinned(true, for: portal.id)
        }
        await store.waitUntilSaveIsSuspended()

        // Queue collapse behind the suspended save, then shrink display before
        // the queued collapse executes.
        let collapseTask = Task { @MainActor in
            await coordinator.toggleCollapsed(for: portal.id, animated: false)
        }
        snapshotBox.result = .success(try DisplaySnapshot(
            displays: [shortDisplay],
            primaryDisplay: shortDisplay.identity
        ))
        await store.resumeSave()
        await priorSaveTask.value
        let collapsedFirst = await collapseTask.value
        XCTAssertTrue(collapsedFirst)
        XCTAssertTrue(coordinator.portalStates[0].isCollapsed)
        XCTAssertLessThanOrEqual(coordinator.portalStates[0].frame.maxY, shortDisplay.visibleFrame.maxY)
    }
}

actor PortalStoreSpy: PortalStoring {
    private var portals: [Portal]
    private var saves: [[Portal]] = []
    private let saveError: PortalStoreFixtureError?

    init(portals: [Portal], saveError: PortalStoreFixtureError? = nil) {
        self.portals = portals
        self.saveError = saveError
    }

    func load() async throws -> [Portal] {
        portals
    }

    func save(_ portals: [Portal]) async throws {
        switch saveError {
        case .rejected:
            throw PortalStoreFixtureError.rejected
        case .cancelled:
            throw CancellationError()
        case nil:
            break
        }
        self.portals = portals
        saves.append(portals)
    }

    func savedSnapshots() -> [[Portal]] {
        saves
    }
}

actor SuspendingPortalStore: PortalStoring {
    private var portals: [Portal]
    private var saves: [[Portal]] = []
    private var shouldSuspendNextSave = false
    private var isSaveSuspended = false
    private var startWaiters: [CheckedContinuation<Void, Never>] = []
    private var saveContinuation: CheckedContinuation<Void, Never>?

    init(portals: [Portal]) {
        self.portals = portals
    }

    func load() async throws -> [Portal] {
        portals
    }

    func save(_ portals: [Portal]) async throws {
        if shouldSuspendNextSave {
            shouldSuspendNextSave = false
            isSaveSuspended = true
            let waiters = startWaiters
            startWaiters = []
            for waiter in waiters {
                waiter.resume()
            }
            await withCheckedContinuation { continuation in
                saveContinuation = continuation
            }
            isSaveSuspended = false
        }
        self.portals = portals
        saves.append(portals)
    }

    func suspendNextSave() {
        shouldSuspendNextSave = true
    }

    func waitUntilSaveIsSuspended() async {
        guard !isSaveSuspended else { return }
        await withCheckedContinuation { continuation in
            startWaiters.append(continuation)
        }
    }

    func resumeSave() {
        saveContinuation?.resume()
        saveContinuation = nil
    }

    func savedSnapshots() -> [[Portal]] {
        saves
    }
}

enum PortalStoreFixtureError: Error, Equatable {
    case rejected
    case cancelled
}

@MainActor
final class PortalWindowFactorySpy: PortalWindowBuilding {
    private(set) var createdPortalIDs: [PortalID] = []
    private(set) var createdPortals: [Portal] = []
    private(set) var windows: [PortalWindowPresenterSpy] = []

    func makeWindow(for portal: Portal) -> any PortalWindowPresenting {
        createdPortalIDs.append(portal.id)
        createdPortals.append(portal)
        let window = PortalWindowPresenterSpy()
        window.presentedFrame = portal.frame
        window.isCollapsed = portal.isCollapsed
        windows.append(window)
        return window
    }
}

@MainActor
final class PortalWindowPresenterSpy: PortalWindowPresenting {
    var isUserPlacementInteractionActive = false
    var isCollapsed = false
    var presentedFrame: NSRect?
    var onActivationRequested: (() -> Void)?
    var onToggleCollapse: (() -> Void)?
    var onExpandRequested: ((@escaping @MainActor (Bool) -> Void) -> Void)?
    var onUserPlacementCommit: ((NSRect) -> Void)?
    var onUserResizeCommit: ((NSRect, GridCapacity) -> Void)?
    var onUserPlacementInteractionCancelled: (() -> Void)?
    var onSelectTab: ((FolderTabID) -> Void)?
    var onAddTab: (() -> Void)?
    var onCloseTab: ((FolderTabID) -> Void)?
    var onMoveTab: ((FolderTabID, Int) -> Void)?
    var onLocateFolder: ((FolderTabID) -> Void)?
    var onSetBackgroundStyle: ((PortalBackgroundStyle) -> Void)?
    var onSetIconSize: ((IconSize) -> Void)?
    var onRemovePortal: (() -> Void)?
    var onSetPinned: ((Bool) -> Void)?
    var onSetSortOrder: ((PortalSortOrder) -> Void)?
    var onSetTint: ((PortalTint) -> Void)?
    private(set) var presentCount = 0
    private(set) var isForeground = false
    private(set) var foregroundChanges: [Bool] = []
    private(set) var hideCount = 0
    private(set) var updateCount = 0
    private(set) var closeCount = 0
    private(set) var updatedPortals: [Portal] = []
    private(set) var updatedAppearances: [PortalAppearancePreferences] = []
    private(set) var systemFrames: [NSRect] = []
    private(set) var systemPlacementAnimations: [Bool] = []
    private(set) var selectedFolderReloadCount = 0
    private(set) var showPortalSettingsCount = 0
    private(set) var confirmPortalRemovalCount = 0
    private(set) var constrainDrag: ((NSRect, NSRect, NSPoint) -> NSRect)?
    private(set) var isValidFrame: ((NSRect) -> Bool)?
    var acceptsSystemPlacement = true

    func present() {
        presentCount += 1
    }

    func hide() {
        hideCount += 1
    }

    func setForeground(_ isForeground: Bool) {
        self.isForeground = isForeground
        foregroundChanges.append(isForeground)
    }

    func setCollapsed(_ isCollapsed: Bool) {
        self.isCollapsed = isCollapsed
    }

    func updatePortal(_ portal: Portal) {
        updateCount += 1
        updatedPortals.append(portal)
    }

    func updateAppearance(_ appearance: PortalAppearancePreferences) {
        updatedAppearances.append(appearance)
    }

    func configureUserPlacementConstraints(
        constrainDrag: @escaping (NSRect, NSRect, NSPoint) -> NSRect,
        isValidFrame: @escaping (NSRect) -> Bool
    ) {
        self.constrainDrag = constrainDrag
        self.isValidFrame = isValidFrame
    }

    func reloadSelectedFolder() {
        selectedFolderReloadCount += 1
    }

    func showPortalSettings() {
        showPortalSettingsCount += 1
    }

    func confirmPortalRemoval() {
        confirmPortalRemovalCount += 1
    }

    func applySystemPlacement(
        frame: NSRect,
        animated: Bool,
        useAnimationContext _: Bool
    ) -> Bool {
        guard acceptsSystemPlacement else { return false }
        systemFrames.append(frame)
        systemPlacementAnimations.append(animated)
        presentedFrame = frame
        return true
    }

    func close() {
        closeCount += 1
    }

    func simulateUserPlacementCommit(_ frame: NSRect) {
        onUserPlacementCommit?(frame)
    }

    func simulateUserResizeCommit(_ frame: NSRect, capacity: GridCapacity) {
        onUserResizeCommit?(frame, capacity)
    }
}

let coordinatorTestDisplay = DisplayDescriptor(
    identity: DisplayIdentity(rawValue: "test-display"),
    visibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 900)
)

@MainActor
final class DisplaySnapshotResultBox {
    var result: Result<DisplaySnapshot, DisplaySnapshotError>

    init(_ result: Result<DisplaySnapshot, DisplaySnapshotError>) {
        self.result = result
    }
}

@MainActor
final class TabFolderPickerStub: FolderPicking {
    private var folders: [URL]

    init(folders: [URL]) {
        self.folders = folders
    }

    func chooseFolder() async -> URL? {
        guard !folders.isEmpty else { return nil }
        return folders.removeFirst()
    }

    func cancel() {}
}

@MainActor
final class SuspendedTabFolderPicker: FolderPicking {
    private var continuation: CheckedContinuation<URL?, Never>?
    private(set) var selectionCount = 0

    func chooseFolder() async -> URL? {
        selectionCount += 1
        return await withCheckedContinuation { continuation in
            self.continuation = continuation
        }
    }

    func cancel() {
        complete(with: nil)
    }

    func complete(with url: URL?) {
        guard let continuation else { return }
        self.continuation = nil
        continuation.resume(returning: url)
    }
}

@MainActor
final class LastTabConfirmerStub: LastTabRemovalConfirming {
    private var responses: [Bool]

    init(responses: [Bool]) {
        self.responses = responses
    }

    func confirmRemoval(folderName: String) async -> Bool {
        guard !responses.isEmpty else { return false }
        return responses.removeFirst()
    }
}

@MainActor
final class CoordinatorErrorPresenterSpy: PortalCreationErrorPresenting {
    private(set) var errors: [Error] = []

    func present(_ error: Error) {
        errors.append(error)
    }
}

@MainActor
final class PersistenceErrorPresenterSpy: PortalPersistenceErrorPresenting {
    private(set) var errors: [Error] = []

    func present(_ error: Error) {
        errors.append(error)
    }
}

@MainActor
func withPortalDirectory(
    _ body: (URL) async throws -> Void
) async throws {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("alcove-portal-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    do {
        try await body(directory)
    } catch {
        let bodyError = error
        do {
            try FileManager.default.removeItem(at: directory)
        } catch {
            throw PortalCoordinatorFixtureError.bodyAndCleanup(
                body: String(describing: bodyError),
                cleanup: String(describing: error)
            )
        }
        throw bodyError
    }
    try FileManager.default.removeItem(at: directory)
}

enum PortalCoordinatorFixtureError: Error {
    case bodyAndCleanup(body: String, cleanup: String)
}
