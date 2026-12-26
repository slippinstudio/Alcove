import AppKit
import AlcoveCore
import XCTest
@testable import Alcove

final class PortalWindowConfigurationTests: XCTestCase {
    @MainActor
    func testForegroundRequestPreservesNativeControlAction() throws {
        let window = makeWindow()
        let initialFrame = window.frame
        let recorder = ControlActionRecorder()
        let button = NSButton(frame: NSRect(
            x: 20,
            y: (window.contentView?.bounds.maxY ?? window.frame.height) - 34,
            width: 80,
            height: 24
        ))
        button.target = recorder
        button.action = #selector(ControlActionRecorder.performAction)
        window.contentView?.addSubview(button)
        window.onActivationRequested = { [weak window] in
            recorder.events.append("foreground")
            window?.setForeground(true)
        }
        window.orderFront(nil)
        defer { window.close() }
        let point = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
        XCTAssertFalse(window.isPortalDragRegion(at: point))

        NSApplication.shared.postEvent(try event(.leftMouseUp, at: point, in: window), atStart: true)
        NSApplication.shared.sendEvent(try event(.leftMouseDown, at: point, in: window))

        XCTAssertEqual(recorder.events, ["foreground", "action"])
        XCTAssertEqual(window.level, PortalWindowStrategy.foregroundLevel)
        XCTAssertEqual(window.frame, initialFrame)
    }

    @MainActor
    func testNativeControllerBridgeTransfersForegroundAndKeepsSettingsAbovePortal() async throws {
        let snapshot = try DisplaySnapshot(
            displays: [coordinatorTestDisplay],
            primaryDisplay: coordinatorTestDisplay.identity
        )
        let size = PortalViewController.contentSize(
            for: .minimum,
            iconLayout: .fixed(.medium)
        )
        let portals = try [20.0, 520.0].enumerated().map { index, x in
            try Portal(
                folderURL: URL(fileURLWithPath: "/tmp/alcove-activation-\(index)"),
                frame: NSRect(x: x, y: 200, width: size.width, height: size.height),
                display: coordinatorTestDisplay
            )
        }
        let store = PortalStoreSpy(portals: portals)
        let factory = NativePortalWindowFactory()
        let coordinator = PortalCoordinator(
            store: store,
            windowFactory: factory,
            displayNotificationCenter: NotificationCenter(),
            displaySnapshotProvider: { .success(snapshot) }
        )
        try await coordinator.restorePortals()
        defer {
            coordinator.stop()
            for controller in factory.controllers {
                controller.close()
            }
        }
        let first = try XCTUnwrap(factory.controllers[0].window as? PortalWindow)
        let second = try XCTUnwrap(factory.controllers[1].window as? PortalWindow)
        let initialFrames = [first.frame, second.frame]
        let initialState = coordinator.portalStates
        let initialSaves = await store.savedSnapshots()
        XCTAssertEqual(first.level, PortalWindowStrategy.developmentDefault.level)
        XCTAssertEqual(second.level, PortalWindowStrategy.developmentDefault.level)

        try clickTopBackground(in: first)
        XCTAssertEqual(first.level, PortalWindowStrategy.foregroundLevel)
        XCTAssertEqual(second.level, PortalWindowStrategy.developmentDefault.level)
        try clickTopBackground(in: second)
        XCTAssertEqual(first.level, PortalWindowStrategy.developmentDefault.level)
        XCTAssertEqual(second.level, PortalWindowStrategy.foregroundLevel)

        factory.controllers[1].showPortalSettings()
        let contentView = try XCTUnwrap(second.contentView)
        let tabBar = try XCTUnwrap(
            allDescendants(of: contentView).compactMap { $0 as? TabBarView }.first
        )
        let settings = try XCTUnwrap(tabBar.settingsWindowController?.window)
        XCTAssertTrue(settings.isVisible)
        XCTAssertEqual(second.level, PortalWindowStrategy.foregroundLevel)
        try clickTopBackground(in: second)
        XCTAssertLessThan(settings.orderedIndex, second.orderedIndex)

        let delegate = AppDelegate(
            statusMenuController: StatusMenuController(onNewPortal: {}),
            portalCoordinator: coordinator,
            startupFolderURL: nil
        )
        delegate.applicationDidResignActive(
            Notification(name: NSApplication.didResignActiveNotification)
        )
        XCTAssertEqual(first.level, PortalWindowStrategy.developmentDefault.level)
        XCTAssertEqual(second.level, PortalWindowStrategy.developmentDefault.level)
        XCTAssertEqual([first.frame, second.frame], initialFrames)
        XCTAssertEqual(coordinator.portalStates, initialState)
        let finalSaves = await store.savedSnapshots()
        XCTAssertEqual(finalSaves, initialSaves)
    }

    @MainActor
    func testClicksAcrossPinnedAndUnpinnedPortalRegionsRequestForeground() throws {
        let window = makeWindow()
        window.orderFront(nil)
        defer { window.close() }
        var activationCount = 0
        var placementCommits = 0
        window.onActivationRequested = {
            activationCount += 1
            window.setForeground(true)
        }
        window.onUserPlacementCommit = { _ in placementCommits += 1 }
        window.onUserResizeCommit = { _ in placementCommits += 1 }

        for isPinned in [false, true] {
            window.setPinned(isPinned)
            let initialFrame = window.frame
            let points = [
                NSPoint(x: 100, y: (window.contentView?.bounds.maxY ?? window.frame.height) - 20),
                NSPoint(x: 100, y: (window.contentView?.bounds.maxY ?? window.frame.height) / 2),
                NSPoint(x: 100, y: 10),
            ]
            for point in points {
                window.setForeground(false)
                let previousCount = activationCount
                if window.isPortalDragRegion(at: point) {
                    NSApplication.shared.postEvent(
                        try event(.leftMouseUp, at: point, in: window),
                        atStart: true
                    )
                }
                NSApplication.shared.sendEvent(
                    try event(.leftMouseDown, at: point, in: window)
                )

                XCTAssertEqual(activationCount, previousCount + 1)
                XCTAssertEqual(window.level, PortalWindowStrategy.foregroundLevel)
                XCTAssertEqual(window.frame, initialFrame)
                XCTAssertFalse(window.isUserPlacementInteractionActive)
            }
        }
        XCTAssertEqual(placementCommits, 0)
        window.onActivationRequested = nil
    }

    @MainActor
    func testForegroundLevelChangesPreserveFrameAndSpaceBehavior() {
        let window = makeWindow()
        let originalFrame = window.frame
        let originalBehavior = window.collectionBehavior

        window.setForeground(true)
        XCTAssertGreaterThan(window.level, .normal)
        XCTAssertLessThan(window.level, .floating)
        XCTAssertEqual(window.level, PortalWindowStrategy.foregroundLevel)
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
        XCTAssertEqual(window.level, PortalWindowStrategy.foregroundLevel)
        window.setForeground(false)

        XCTAssertEqual(window.level, PortalWindowStrategy.developmentDefault.level)
        XCTAssertEqual(window.frame, originalFrame)
        XCTAssertEqual(window.collectionBehavior, originalBehavior)
    }

    @MainActor
    func testDesktopLevelClearsSystemGradientAcrossAppearanceAndForegroundChanges() throws {
        let controller = PortalWindowController(
            portal: try Portal(
                frame: NSRect(x: 0, y: 0, width: 560, height: 480),
                display: coordinatorTestDisplay
            ),
            loadingCoordinator: FolderLoadingCoordinator()
        )
        let window = try XCTUnwrap(controller.window as? PortalWindow)
        defer { controller.close() }
        // Observed on macOS 27: the desktop-top gradient shares this level with older Portals.
        let systemGradientLevel = Int(CGWindowLevelForKey(.desktopIconWindow)) + 1
        let desktopLevel = window.level
        XCTAssertGreaterThan(desktopLevel.rawValue, systemGradientLevel)
        XCTAssertLessThan(desktopLevel.rawValue, NSWindow.Level.normal.rawValue)
        let initialFrame = window.frame

        for backgroundStyle in PortalBackgroundStyle.selectableCases {
            var appearance = PortalAppearancePreferences.defaults
            appearance.backgroundStyle = backgroundStyle
            controller.updateAppearance(appearance)
            for isPinned in [true, false] {
                window.setPinned(isPinned)
                window.setForeground(true)
                XCTAssertEqual(window.level, PortalWindowStrategy.foregroundLevel)
                window.setForeground(false)
                XCTAssertEqual(window.level, desktopLevel)
                XCTAssertEqual(window.frame, initialFrame)
            }
        }
    }

    @MainActor
    func testDevelopmentStrategyAppliesToKeyEligiblePortalWindow() {
        let strategy = PortalWindowStrategy.developmentDefault
        let contentController = NSViewController()
        contentController.view = NSView()

        let window = PortalWindow(
            contentRect: NSRect(x: 0, y: 0, width: 560, height: 480),
            strategy: strategy,
            contentViewController: contentController
        )

        XCTAssertEqual(window.level, strategy.level)
        XCTAssertEqual(window.collectionBehavior, strategy.collectionBehavior)
        XCTAssertTrue(window.canBecomeKey)
        XCTAssertFalse(window.isMovable)
        XCTAssertFalse(window.isMovableByWindowBackground)
        XCTAssertEqual(window.titlebarSeparatorStyle, .none)
        let originalFrame = window.frame
        window.performZoom(nil)
        window.zoom(nil)
        XCTAssertEqual(window.frame, originalFrame)
        XCTAssertTrue(window.styleMask.contains(.resizable))
        XCTAssertTrue(window.styleMask.contains(.titled))
        XCTAssertTrue(window.styleMask.contains(.fullSizeContentView))
        XCTAssertTrue(window.titlebarAppearsTransparent)
        XCTAssertEqual(window.titleVisibility, .hidden)
        XCTAssertFalse(window.isOpaque)
        XCTAssertEqual(window.backgroundColor, .clear)
        XCTAssertTrue(window.standardWindowButton(.closeButton)?.isHidden == true)
        XCTAssertTrue(window.standardWindowButton(.miniaturizeButton)?.isHidden == true)
        XCTAssertTrue(window.standardWindowButton(.zoomButton)?.isHidden == true)
        let themeFrame = window.contentView?.superview
        let titlebarView = window.standardWindowButton(.closeButton)?.superview
        let titlebarContainer = titlebarView?.superview
        let hiddenTitlebarElement = (titlebarContainer !== themeFrame) ? titlebarContainer : titlebarView
        XCTAssertTrue(hiddenTitlebarElement?.isHidden == true)
        XCTAssertFalse(themeFrame?.isHidden == true)
        XCTAssertEqual(window.minSize, NSSize(width: 240, height: 240))
    }

    @MainActor
    func testWindowAppearanceTogglesNativeSystemShadow() {
        let window = makeWindow()
        defer { window.close() }

        window.updateAppearance(PortalAppearancePreferences(
            cornerRadius: .small,
            spacing: .medium,
            shadowEnabled: false
        ))
        XCTAssertFalse(window.hasShadow)

        window.updateAppearance(PortalAppearancePreferences(
            surfaceStyle: .dots,
            cornerRadius: .maximum,
            spacing: .medium,
            shadowEnabled: true
        ))
        XCTAssertTrue(window.hasShadow)

        window.updateAppearance(PortalAppearancePreferences(
            surfaceStyle: .outline,
            cornerRadius: .maximum,
            spacing: .medium,
            shadowEnabled: true
        ))
        XCTAssertFalse(window.hasShadow)
    }

    @MainActor
    func testKeyEligibilityIsAnIndependentStrategyDimension() {
        let strategy = PortalWindowStrategy(
            level: .normal,
            collectionBehavior: [],
            canBecomeKey: false
        )
        let contentController = NSViewController()
        contentController.view = NSView()

        let window = PortalWindow(
            contentRect: NSRect(x: 0, y: 0, width: 300, height: 300),
            strategy: strategy,
            contentViewController: contentController
        )

        XCTAssertFalse(window.canBecomeKey)
        XCTAssertEqual(window.level, .normal)
        XCTAssertEqual(window.collectionBehavior, [])
    }

    @MainActor
    func testOnlyTopControlRowBackgroundIsADragRegion() {
        let window = makeWindow()
        let contentPoint = NSPoint(
            x: window.contentLayoutRect.midX,
            y: window.contentLayoutRect.midY
        )
        XCTAssertFalse(window.isPortalDragRegion(at: contentPoint))
        XCTAssertTrue(
            window.isPortalDragRegion(
                at: NSPoint(x: window.frame.width - 20, y: window.frame.height - 20)
            )
        )
        XCTAssertFalse(
            window.isPortalDragRegion(
                at: NSPoint(x: window.frame.width / 2, y: window.frame.height - 2)
            )
        )
        XCTAssertFalse(
            window.isPortalDragRegion(
                at: NSPoint(x: 2, y: window.frame.height - 2)
            )
        )
        XCTAssertFalse(
            window.isPortalDragRegion(
                at: NSPoint(x: window.frame.width - 2, y: window.frame.height - 2)
            )
        )

        let button = NSButton(frame: NSRect(x: 20, y: window.frame.height - 34, width: 80, height: 24))
        window.contentView?.addSubview(button)
        let buttonPoint = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
        XCTAssertFalse(window.isPortalDragRegion(at: buttonPoint))
    }

    func testPlacementTrackerCommitsOnlyAfterADragEvent() {
        var tracker = PortalWindowUserPlacementTracker()
        let initialFrame = NSRect(x: 20, y: 30, width: 320, height: 240)

        tracker.begin(at: NSPoint(x: 10, y: 10), frame: initialFrame)
        XCTAssertTrue(tracker.isTracking)
        XCTAssertNil(tracker.finish())
        XCTAssertFalse(tracker.isTracking)

        tracker.begin(at: NSPoint(x: 10, y: 10), frame: initialFrame)
        XCTAssertEqual(
            tracker.drag(to: NSPoint(x: 35, y: 50)),
            NSRect(x: 45, y: 70, width: 320, height: 240)
        )
        XCTAssertEqual(
            tracker.finish(),
            NSRect(x: 45, y: 70, width: 320, height: 240)
        )
        XCTAssertFalse(tracker.isTracking)
    }

    @MainActor
    func testUserDragCommitsOnceOnMouseUpWithoutTrackingRunLoop() throws {
        let pointer = PointerLocation(NSPoint(x: 10, y: 10))
        let window = makeWindow(pointerLocationProvider: { pointer.location })
        var commits: [NSRect] = []
        window.onUserPlacementCommit = { commits.append($0) }
        let initialOrigin = window.frame.origin
        window.beginUserDrag(at: NSPoint(x: 10, y: 10))

        pointer.location = NSPoint(x: 50, y: 70)
        window.handleUserDragEvent(try event(.leftMouseDragged, at: .zero, in: window))
        XCTAssertEqual(
            window.frame.origin,
            NSPoint(x: initialOrigin.x + 40, y: initialOrigin.y + 60)
        )
        XCTAssertTrue(window.isUserPlacementInteractionActive)
        XCTAssertTrue(window.applySystemPlacement(frame: NSRect(x: 100, y: 100, width: 560, height: 480)) == false)

        window.handleUserDragEvent(try event(.leftMouseUp, at: .zero, in: window))
        XCTAssertEqual(commits, [window.frame])
        XCTAssertFalse(window.isUserPlacementInteractionActive)
        XCTAssertTrue(window.applySystemPlacement(frame: NSRect(x: 100, y: 100, width: 560, height: 480)))
        XCTAssertEqual(window.frame, NSRect(x: 100, y: 100, width: 560, height: 480))
    }

    @MainActor
    func testUserDragDisplaysAndCommitsTheConstrainedFrame() throws {
        let pointer = PointerLocation(NSPoint(x: 10, y: 10))
        let window = makeWindow(pointerLocationProvider: { pointer.location })
        let constrainedFrame = window.frame.offsetBy(dx: 12, dy: 18)
        var commits: [NSRect] = []
        window.constrainUserDragFrame = { _, _, _ in constrainedFrame }
        window.onUserPlacementCommit = { commits.append($0) }
        window.beginUserDrag(at: pointer.location)

        pointer.location = NSPoint(x: 200, y: 200)
        window.handleUserDragEvent(try event(.leftMouseDragged, at: .zero, in: window))
        window.handleUserDragEvent(try event(.leftMouseUp, at: .zero, in: window))

        XCTAssertEqual(window.frame, constrainedFrame)
        XCTAssertEqual(commits, [constrainedFrame])
    }

    @MainActor
    func testLiveResizeRestoresTheLastValidFrame() {
        let window = makeWindow()
        let initialFrame = window.frame
        window.isValidUserPlacement = { $0.width <= initialFrame.width + 20 }
        window.beginUserResize()

        let validFrame = NSRect(
            origin: initialFrame.origin,
            size: NSSize(width: initialFrame.width + 20, height: initialFrame.height)
        )
        window.setFrame(validFrame, display: false)
        window.enforceLiveResizeConstraint()
        window.setFrame(
            NSRect(
                origin: initialFrame.origin,
                size: NSSize(width: initialFrame.width + 80, height: initialFrame.height)
            ),
            display: false
        )
        window.enforceLiveResizeConstraint()

        XCTAssertEqual(window.frame, validFrame)
        window.cancelUserPlacementInteraction(notify: false)
    }

    @MainActor
    func testZeroDistanceDragCancelsWithoutCommitting() throws {
        let pointer = PointerLocation(NSPoint(x: 10, y: 10))
        let window = makeWindow(pointerLocationProvider: { pointer.location })
        var commits: [NSRect] = []
        var cancellationCount = 0
        window.onUserPlacementCommit = { commits.append($0) }
        window.onUserPlacementInteractionCancelled = { cancellationCount += 1 }
        window.beginUserDrag(at: pointer.location)

        window.handleUserDragEvent(try event(.leftMouseDragged, at: .zero, in: window))
        window.handleUserDragEvent(try event(.leftMouseUp, at: .zero, in: window))

        XCTAssertTrue(commits.isEmpty)
        XCTAssertEqual(cancellationCount, 1)
    }

    @MainActor
    func testUserResizeCommitsOnceAtLiveResizeEnd() {
        let window = makeWindow()
        var commits: [NSRect] = []
        window.onUserResizeCommit = { commits.append($0) }
        window.beginUserResize()
        window.setFrame(NSRect(x: 80, y: 90, width: 400, height: 300), display: false)

        XCTAssertTrue(window.isUserPlacementInteractionActive)
        XCTAssertFalse(window.applySystemPlacement(frame: NSRect(x: 10, y: 20, width: 300, height: 240)))
        window.endUserResize()
        window.endUserResize()

        XCTAssertEqual(commits, [NSRect(x: 80, y: 90, width: 400, height: 300)])
        XCTAssertFalse(window.isUserPlacementInteractionActive)
    }

    @MainActor
    func testUnchangedUserResizeCancelsWithoutCommitting() {
        let window = makeWindow()
        var commits: [NSRect] = []
        var cancellationCount = 0
        window.onUserResizeCommit = { commits.append($0) }
        window.onUserPlacementInteractionCancelled = { cancellationCount += 1 }

        window.beginUserResize()
        window.endUserResize()

        XCTAssertTrue(commits.isEmpty)
        XCTAssertEqual(cancellationCount, 1)
    }

    @MainActor
    func testPinnedWindowRejectsUserPlacementAndResizeButAcceptsSystemPlacement() throws {
        let pointer = PointerLocation(NSPoint(x: 10, y: 10))
        let window = makeWindow(pointerLocationProvider: { pointer.location })
        let initialFrame = window.frame
        var placementCommits: [NSRect] = []
        var resizeCommits: [NSRect] = []
        window.onUserPlacementCommit = { placementCommits.append($0) }
        window.onUserResizeCommit = { resizeCommits.append($0) }

        window.setPinned(true)

        XCTAssertTrue(window.isPinned)
        XCTAssertFalse(window.styleMask.contains(.resizable))
        XCTAssertFalse(window.isPortalDragRegion(at: NSPoint(x: 100, y: 220)))
        window.beginUserDrag(at: pointer.location)
        pointer.location = NSPoint(x: 50, y: 70)
        window.handleUserDragEvent(try event(.leftMouseDragged, at: .zero, in: window))
        window.beginUserResize()

        XCTAssertEqual(window.frame, initialFrame)
        XCTAssertFalse(window.isUserPlacementInteractionActive)
        XCTAssertTrue(placementCommits.isEmpty)
        XCTAssertTrue(resizeCommits.isEmpty)

        let systemFrame = NSRect(x: 100, y: 120, width: 400, height: 300)
        XCTAssertTrue(window.applySystemPlacement(frame: systemFrame))
        XCTAssertEqual(window.frame, systemFrame)

        window.setPinned(false)
        XCTAssertFalse(window.isPinned)
        XCTAssertTrue(window.styleMask.contains(.resizable))
    }

    @MainActor
    func testAnimatedSystemPlacementDoesNotCommitAsUserResize() throws {
        let portal = try Portal(
            folderURL: URL(fileURLWithPath: "/tmp/portal"),
            frame: NSRect(x: 20, y: 30, width: 428, height: 316),
            display: DisplayDescriptor(
                identity: DisplayIdentity(rawValue: "test-display"),
                visibleFrame: NSRect(x: 0, y: 0, width: 1440, height: 900)
            )
        )
        let controller = PortalWindowController(
            portal: portal,
            loadingCoordinator: FolderLoadingCoordinator(),
            initialFrame: portal.frame
        )
        controller.present()
        defer { controller.close() }
        let window = try XCTUnwrap(controller.window as? PortalWindow)
        var resizeCommitCount = 0
        controller.onUserResizeCommit = { _, _ in resizeCommitCount += 1 }

        let movedFrame = portal.frame.offsetBy(dx: 20, dy: -20)
        XCTAssertTrue(controller.applySystemPlacement(frame: movedFrame, animated: true))
        let resizedFrame = NSRect(
            origin: movedFrame.origin,
            size: NSSize(width: movedFrame.width + 40, height: movedFrame.height + 40)
        )
        XCTAssertTrue(controller.applySystemPlacement(frame: resizedFrame, animated: true))

        XCTAssertEqual(window.frame, resizedFrame)
        XCTAssertFalse(window.isUserPlacementInteractionActive)
        XCTAssertEqual(resizeCommitCount, 0)
    }

    @MainActor
    func testControllerSnapsContentSizeBeforeCommittingLiveResize() throws {
        let portal = try Portal(
            folderURL: URL(fileURLWithPath: "/tmp/portal"),
            frame: NSRect(x: 20, y: 30, width: 560, height: 480),
            display: DisplayDescriptor(
                identity: DisplayIdentity(rawValue: "test-display"),
                visibleFrame: NSRect(x: 0, y: 0, width: 1440, height: 900)
            ),
            iconSize: .medium
        )
        let controller = PortalWindowController(
            portal: portal,
            loadingCoordinator: FolderLoadingCoordinator(),
            initialFrame: portal.frame
        )
        let window = try XCTUnwrap(controller.window as? PortalWindow)
        let minimum = PortalViewController.minimumContentSize(for: .medium)
        var commits: [(NSRect, GridCapacity)] = []
        controller.onUserResizeCommit = { commits.append(($0, $1)) }

        controller.windowWillStartLiveResize(Notification(name: NSWindow.willStartLiveResizeNotification))
        window.setContentSize(NSSize(width: minimum.width + 41, height: minimum.height + 73))
        controller.windowDidEndLiveResize(Notification(name: NSWindow.didEndLiveResizeNotification))

        XCTAssertEqual(
            window.contentRect(forFrameRect: window.frame).size,
            PortalViewController.snappedContentSize(
                NSSize(width: minimum.width + 41, height: minimum.height + 73),
                for: .medium
            )
        )
        XCTAssertEqual(commits.count, 1)
        XCTAssertEqual(commits[0].0, window.frame)
        XCTAssertEqual(commits[0].1, try GridCapacity(columns: 3, rows: 2))
    }

    @MainActor
    func testControllerDoesNotSnapOrCommitAnUnchangedLiveResize() throws {
        let portal = try Portal(
            folderURL: URL(fileURLWithPath: "/tmp/portal"),
            frame: NSRect(x: 20, y: 30, width: 560, height: 480),
            display: DisplayDescriptor(
                identity: DisplayIdentity(rawValue: "test-display"),
                visibleFrame: NSRect(x: 0, y: 0, width: 1440, height: 900)
            )
        )
        let controller = PortalWindowController(
            portal: portal,
            loadingCoordinator: FolderLoadingCoordinator(),
            initialFrame: portal.frame
        )
        let window = try XCTUnwrap(controller.window as? PortalWindow)
        let initialFrame = window.frame
        var commitCount = 0
        controller.onUserResizeCommit = { _, _ in commitCount += 1 }

        controller.windowWillStartLiveResize(Notification(name: NSWindow.willStartLiveResizeNotification))
        controller.windowDidEndLiveResize(Notification(name: NSWindow.didEndLiveResizeNotification))

        XCTAssertEqual(window.frame, initialFrame)
        XCTAssertEqual(commitCount, 0)
    }

    @MainActor
    func testRevertedLiveResizeRestoresGridColumnsToCommittedCapacity() throws {
        let initialCapacity = try GridCapacity(columns: 3, rows: 1)
        let initialContent = PortalViewController.contentSize(
            for: initialCapacity,
            iconLayout: .fixed(.medium)
        )
        let portal = try Portal(
            folderURL: URL(fileURLWithPath: "/tmp/portal"),
            frame: NSRect(
                origin: NSPoint(x: 20, y: 30),
                size: NSWindow.frameRect(
                    forContentRect: NSRect(origin: .zero, size: initialContent),
                    styleMask: [.resizable]
                ).size
            ),
            display: DisplayDescriptor(
                identity: DisplayIdentity(rawValue: "test-display"),
                visibleFrame: NSRect(x: 0, y: 0, width: 1440, height: 900)
            ),
            iconLayout: .fixed(.medium),
            gridCapacity: initialCapacity
        )
        let controller = PortalWindowController(
            portal: portal,
            loadingCoordinator: FolderLoadingCoordinator(),
            initialFrame: portal.frame
        )
        let window = try XCTUnwrap(controller.window as? PortalWindow)
        let gridLayout = allDescendants(of: try XCTUnwrap(window.contentView))
            .compactMap { ($0 as? NSCollectionView)?.collectionViewLayout as? PortalGridCollectionViewLayout }
            .first
        XCTAssertEqual(gridLayout?.visibleColumns, 3)

        let expandedContent = PortalViewController.contentSize(
            for: try GridCapacity(columns: 4, rows: 1),
            iconLayout: .fixed(.medium)
        )
        let expandedFrameSize = frameSize(for: expandedContent, in: window)

        window.setFrame(portal.frame, display: false)
        controller.windowWillStartLiveResize(Notification(name: NSWindow.willStartLiveResizeNotification))
        _ = controller.windowWillResize(window, toFrameSize: expandedFrameSize)
        XCTAssertEqual(gridLayout?.visibleColumns, 4)

        controller.windowDidEndLiveResize(Notification(name: NSWindow.didEndLiveResizeNotification))

        XCTAssertEqual(gridLayout?.visibleColumns, 3)
    }

    @MainActor
    func testBlockedLiveResizeImmediatelyRevertsGridColumnsDuringDrag() throws {
        let initialCapacity = try GridCapacity(columns: 3, rows: 1)
        let initialContent = PortalViewController.contentSize(
            for: initialCapacity,
            iconLayout: .fixed(.medium)
        )
        let portal = try Portal(
            folderURL: URL(fileURLWithPath: "/tmp/portal"),
            frame: NSRect(
                origin: NSPoint(x: 20, y: 30),
                size: NSWindow.frameRect(
                    forContentRect: NSRect(origin: .zero, size: initialContent),
                    styleMask: [.resizable]
                ).size
            ),
            display: DisplayDescriptor(
                identity: DisplayIdentity(rawValue: "test-display"),
                visibleFrame: NSRect(x: 0, y: 0, width: 1440, height: 900)
            ),
            iconLayout: .fixed(.medium),
            gridCapacity: initialCapacity
        )
        let controller = PortalWindowController(
            portal: portal,
            loadingCoordinator: FolderLoadingCoordinator(),
            initialFrame: portal.frame
        )
        controller.configureUserPlacementConstraints(
            constrainDrag: { _, proposed, _ in proposed },
            isValidFrame: { $0.size == portal.frame.size }
        )
        let window = try XCTUnwrap(controller.window as? PortalWindow)
        let gridLayout = allDescendants(of: try XCTUnwrap(window.contentView))
            .compactMap { ($0 as? NSCollectionView)?.collectionViewLayout as? PortalGridCollectionViewLayout }
            .first
        let expandedContent = PortalViewController.contentSize(
            for: try GridCapacity(columns: 4, rows: 1),
            iconLayout: .fixed(.medium)
        )
        let expandedFrameSize = frameSize(for: expandedContent, in: window)

        window.setFrame(portal.frame, display: false)
        controller.windowWillStartLiveResize(Notification(name: NSWindow.willStartLiveResizeNotification))
        _ = controller.windowWillResize(window, toFrameSize: expandedFrameSize)
        XCTAssertEqual(gridLayout?.visibleColumns, 4)

        window.setFrame(
            NSRect(origin: portal.frame.origin, size: expandedFrameSize),
            display: false
        )
        controller.windowDidResize(Notification(name: NSWindow.didResizeNotification, object: window))

        XCTAssertEqual(window.frame.size, portal.frame.size)
        XCTAssertEqual(gridLayout?.visibleColumns, 3)
    }

    @MainActor
    func testControllerSwitchesCapacityAtHalfCellThresholdsDuringLiveResize() throws {
        let portal = try Portal(
            folderURL: URL(fileURLWithPath: "/tmp/portal"),
            frame: NSRect(x: 20, y: 30, width: 560, height: 480),
            display: DisplayDescriptor(
                identity: DisplayIdentity(rawValue: "test-display"),
                visibleFrame: NSRect(x: 0, y: 0, width: 1440, height: 900)
            )
        )
        let controller = PortalWindowController(
            portal: portal,
            loadingCoordinator: FolderLoadingCoordinator(),
            initialFrame: portal.frame
        )
        let window = try XCTUnwrap(controller.window)
        let minimum = PortalViewController.contentSize(
            for: .minimum,
            iconLayout: portal.iconLayout
        )
        let metrics = GridMetrics(iconSize: portal.iconSize, labelFontSize: portal.textSize)
        let columnPitch = metrics.itemSize.width + metrics.horizontalSpacing
        let rowPitch = metrics.itemSize.height + metrics.verticalSpacing

        let belowThreshold = frameSize(
            for: NSSize(
                width: minimum.width + columnPitch * 0.2,
                height: minimum.height + rowPitch * 0.2
            ),
            in: window
        )
        let belowResult = controller.windowWillResize(window, toFrameSize: belowThreshold)
        XCTAssertEqual(contentSize(for: belowResult, in: window), minimum)

        let threshold = frameSize(
            for: NSSize(
                width: minimum.width + columnPitch * 0.5,
                height: minimum.height + rowPitch * 0.5
            ),
            in: window
        )
        let thresholdResult = controller.windowWillResize(window, toFrameSize: threshold)
        XCTAssertEqual(
            contentSize(for: thresholdResult, in: window),
            PortalViewController.contentSize(
                for: try GridCapacity(columns: 4, rows: 2),
                iconLayout: portal.iconLayout
            )
        )
    }

    @MainActor
    func testPresentReinstallsQuickLookAfterWindowClose() throws {
        let portal = try Portal(
            folderURL: URL(fileURLWithPath: "/tmp/portal"),
            frame: NSRect(x: 20, y: 30, width: 560, height: 480),
            display: DisplayDescriptor(
                identity: DisplayIdentity(rawValue: "test-display"),
                visibleFrame: NSRect(x: 0, y: 0, width: 1440, height: 900)
            )
        )
        let quickLook = QuickLookIntegration(panelProvider: { nil })
        let controller = PortalWindowController(
            portal: portal,
            loadingCoordinator: FolderLoadingCoordinator(),
            initialFrame: portal.frame,
            quickLookIntegration: quickLook
        )
        let window = try XCTUnwrap(controller.window)
        XCTAssertTrue(window.nextResponder === quickLook)

        NotificationCenter.default.post(name: NSWindow.willCloseNotification, object: window)
        XCTAssertFalse(window.nextResponder === quickLook)

        controller.present()
        XCTAssertTrue(window.nextResponder === quickLook)
        controller.close()
    }

    @MainActor
    func testControllerPortalSettingsDoNotExposeGlobalBackgroundControl() throws {
        let portal = try Portal(
            folderURL: URL(fileURLWithPath: "/tmp/portal"),
            frame: NSRect(x: 20, y: 30, width: 560, height: 480),
            display: DisplayDescriptor(
                identity: DisplayIdentity(rawValue: "test-display"),
                visibleFrame: NSRect(x: 0, y: 0, width: 1440, height: 900)
            )
        )
        let controller = PortalWindowController(
            portal: portal,
            loadingCoordinator: FolderLoadingCoordinator(),
            initialFrame: portal.frame
        )
        let contentView = try XCTUnwrap(controller.window?.contentView)
        let tabBar = try XCTUnwrap(
            allDescendants(of: contentView).compactMap { $0 as? TabBarView }.first
        )
        tabBar.showSettingsWindow()
        let settingsController = try XCTUnwrap(tabBar.settingsWindowController)
        let settingsViewController = settingsController.settingsViewController
        settingsController.selectCategory(.style)
        let settingsRoot = settingsViewController.view
        settingsController.close()
        XCTAssertFalse(allDescendants(of: settingsRoot).contains {
            $0.identifier?.rawValue == "portal-settings.background"
        })
    }

    @MainActor
    func testCancelledDragClearsInteractionWithoutCommitting() {
        let window = makeWindow()
        var commits: [NSRect] = []
        var cancellationCount = 0
        window.onUserPlacementCommit = { commits.append($0) }
        window.onUserPlacementInteractionCancelled = { cancellationCount += 1 }
        window.beginUserDrag(at: NSPoint(x: 10, y: 10))

        window.handleUserDragEvent(nil)

        XCTAssertFalse(window.isUserPlacementInteractionActive)
        XCTAssertTrue(commits.isEmpty)
        XCTAssertEqual(cancellationCount, 1)
    }

    @MainActor
    func testCancellingResizeClearsInteractionWithoutCommitting() {
        let window = makeWindow()
        var commits: [NSRect] = []
        var cancellationCount = 0
        window.onUserResizeCommit = { commits.append($0) }
        window.onUserPlacementInteractionCancelled = { cancellationCount += 1 }
        window.beginUserResize()

        window.cancelUserPlacementInteraction()
        window.endUserResize()

        XCTAssertFalse(window.isUserPlacementInteractionActive)
        XCTAssertTrue(commits.isEmpty)
        XCTAssertEqual(cancellationCount, 1)
    }

    @MainActor
    private func makeWindow(
        pointerLocationProvider: @escaping () -> NSPoint = { NSEvent.mouseLocation }
    ) -> PortalWindow {
        let contentController = NSViewController()
        contentController.view = NSView()
        return PortalWindow(
            contentRect: NSRect(x: 0, y: 0, width: 560, height: 480),
            strategy: .developmentDefault,
            contentViewController: contentController,
            pointerLocationProvider: pointerLocationProvider
        )
    }

    @MainActor
    private func clickTopBackground(in window: PortalWindow) throws {
        let maxY = window.contentView?.bounds.maxY ?? window.frame.height
        let point = NSPoint(x: 10, y: maxY - 20)
        XCTAssertTrue(window.isPortalDragRegion(at: point))
        NSApplication.shared.postEvent(try event(.leftMouseUp, at: point, in: window), atStart: true)
        NSApplication.shared.sendEvent(try event(.leftMouseDown, at: point, in: window))
    }

    @MainActor
    private func frameSize(for contentSize: NSSize, in window: NSWindow) -> NSSize {
        window.frameRect(
            forContentRect: NSRect(origin: .zero, size: contentSize)
        ).size
    }

    @MainActor
    private func contentSize(for frameSize: NSSize, in window: NSWindow) -> NSSize {
        window.contentRect(
            forFrameRect: NSRect(origin: .zero, size: frameSize)
        ).size
    }

    @MainActor
    private func allDescendants(of view: NSView) -> [NSView] {
        view.subviews + view.subviews.flatMap(allDescendants)
    }

    @MainActor
    func testDoubleClickHeaderBlankRegionTogglesCollapseEvenWhenPinned() throws {
        let controller = NSViewController()
        let contentView = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 240))
        let button = NSButton(title: "Tab", target: nil, action: nil)
        button.frame = NSRect(x: 100, y: 205, width: 60, height: 24)
        contentView.addSubview(button)
        controller.view = contentView

        let window = PortalWindow(
            contentRect: NSRect(x: 100, y: 100, width: 320, height: 240),
            strategy: .developmentDefault,
            contentViewController: controller,
            dragRegionHeight: 40
        )
        defer { window.close() }
        var toggleCount = 0
        window.onToggleCollapse = { toggleCount += 1 }
        window.setPinned(true)

        let headerDoubleClick = try XCTUnwrap(
            NSEvent.mouseEvent(
                with: .leftMouseDown,
                location: NSPoint(x: 260, y: 215),
                modifierFlags: [],
                timestamp: 0,
                windowNumber: window.windowNumber,
                context: nil,
                eventNumber: 0,
                clickCount: 2,
                pressure: 1
            )
        )
        window.sendEvent(headerDoubleClick)
        XCTAssertEqual(toggleCount, 1)

        let buttonPoint = NSPoint(x: 130, y: 215)
        XCTAssertFalse(window.isPortalHeaderBlankRegion(at: buttonPoint))
        let buttonDoubleClick = try XCTUnwrap(
            NSEvent.mouseEvent(
                with: .leftMouseDown,
                location: buttonPoint,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: window.windowNumber,
                context: nil,
                eventNumber: 0,
                clickCount: 2,
                pressure: 1
            )
        )
        NSApplication.shared.postEvent(try event(.leftMouseUp, at: buttonPoint, in: window), atStart: true)
        window.sendEvent(buttonDoubleClick)
        XCTAssertEqual(toggleCount, 1)

        window.setCollapsed(true)
        XCTAssertFalse(window.styleMask.contains(.resizable))
        window.setPinned(false)
        XCTAssertFalse(window.styleMask.contains(.resizable))
        window.setCollapsed(false)
        XCTAssertTrue(window.styleMask.contains(.resizable))
    }

    @MainActor
    func testColdStartCollapsedPortalWindowLaunchesAt40ptAndPreservesMinSize() throws {
        let iconLayout = PortalIconLayout.fixed(.large)
        let expectedMin = PortalViewController.minimumContentSize(for: iconLayout)
        let portal = try Portal(
            folderURL: URL(fileURLWithPath: "/tmp/collapse-cold-start"),
            frame: CGRect(x: 100, y: 500, width: expectedMin.width, height: PortalViewController.tabBarHeight),
            display: coordinatorTestDisplay,
            iconLayout: iconLayout,
            isCollapsed: true
        )
        let controller = PortalWindowController(
            portal: portal,
            loadingCoordinator: FolderLoadingCoordinator(),
            initialFrame: portal.frame
        )
        let window = try XCTUnwrap(controller.window as? PortalWindow)
        defer { window.close() }
        window.contentView?.layoutSubtreeIfNeeded()

        XCTAssertTrue(controller.isCollapsed)
        XCTAssertTrue(window.isCollapsed)
        XCTAssertEqual(window.frame.height, PortalViewController.tabBarHeight)
        XCTAssertEqual(window.minSize.height, PortalViewController.tabBarHeight)
        XCTAssertEqual(window.contentMinSize.height, PortalViewController.tabBarHeight)
        XCTAssertFalse(window.styleMask.contains(.resizable))

        let expandedFrame = NSRect(
            x: portal.frame.minX,
            y: portal.frame.maxY - expectedMin.height,
            width: expectedMin.width,
            height: expectedMin.height
        )
        XCTAssertTrue(controller.applySystemPlacement(frame: expandedFrame, animated: false))
        controller.setCollapsed(false)
        XCTAssertEqual(window.minSize, expectedMin)
        XCTAssertEqual(window.contentMinSize, expectedMin)
        XCTAssertTrue(window.styleMask.contains(.resizable))
    }

    @MainActor
    func testClickingTabButtonInRealPortalWindowWorksExpandedAndCollapsed() throws {
        for isPinned in [false, true] {
            var portal = try Portal(
                folderURL: URL(fileURLWithPath: "/tmp/sunrise"),
                frame: CGRect(x: 100, y: 300, width: 428, height: 316),
                display: coordinatorTestDisplay,
                gridCapacity: try GridCapacity(columns: 4, rows: 2),
                isPinned: isPinned
            )
            let secondTabID = try portal.appendTab(folderURL: URL(fileURLWithPath: "/tmp/Repos"))
            let controller = PortalWindowController(
                portal: portal,
                loadingCoordinator: FolderLoadingCoordinator(),
                initialFrame: portal.frame
            )
            var selected: [FolderTabID] = []
            controller.onSelectTab = { selected.append($0) }
            let window = try XCTUnwrap(controller.window as? PortalWindow)
            window.onActivationRequested = { [weak window] in
                window?.setForeground(true)
            }
            XCTAssertTrue(controller.applySystemPlacement(frame: portal.frame, animated: false))
            window.makeKeyAndOrderFront(nil)
            defer { window.close() }
            window.contentView?.layoutSubtreeIfNeeded()

            let contentView = try XCTUnwrap(window.contentView)
            let frameView = try XCTUnwrap(contentView.superview)
            let tabBar = try XCTUnwrap(allDescendants(of: contentView).compactMap { $0 as? TabBarView }.first)
            tabBar.layoutSubtreeIfNeeded()
            let reposButton = try XCTUnwrap(tabBar.tabButtons[secondTabID])

            // Expanded state
            let point = reposButton.convert(
                NSPoint(x: reposButton.bounds.midX, y: reposButton.bounds.midY),
                to: nil
            )
            XCTAssertTrue(frameView.hitTest(frameView.convert(point, from: nil)) === reposButton)
            XCTAssertTrue(contentView.hitTest(contentView.convert(point, from: nil)) === reposButton)
            XCTAssertFalse(window.isPortalHeaderBlankRegion(at: point))
            XCTAssertFalse(window.isPortalDragRegion(at: point))
            reposButton.performClick(nil)
            XCTAssertEqual(selected, [secondTabID], "Failed expanded click when isPinned=\(isPinned)")

            // Collapsed state
            selected.removeAll()
            controller.setCollapsed(true)
            let collapsedFrame = NSRect(
                x: portal.frame.minX,
                y: portal.frame.maxY - PortalViewController.tabBarHeight,
                width: portal.frame.width,
                height: PortalViewController.tabBarHeight
            )
            XCTAssertTrue(controller.applySystemPlacement(frame: collapsedFrame, animated: false))
            window.contentView?.layoutSubtreeIfNeeded()
            tabBar.layoutSubtreeIfNeeded()
            let collapsedPoint = reposButton.convert(
                NSPoint(x: reposButton.bounds.midX, y: reposButton.bounds.midY),
                to: nil
            )
            XCTAssertTrue(frameView.hitTest(frameView.convert(collapsedPoint, from: nil)) === reposButton)
            XCTAssertTrue(contentView.hitTest(contentView.convert(collapsedPoint, from: nil)) === reposButton)
            XCTAssertFalse(window.isPortalHeaderBlankRegion(at: collapsedPoint))
            XCTAssertFalse(window.isPortalDragRegion(at: collapsedPoint))
            reposButton.performClick(nil)
            XCTAssertEqual(selected, [secondTabID], "Failed collapsed click when isPinned=\(isPinned)")
        }
    }

    @MainActor
    private func event(
        _ type: NSEvent.EventType,
        at location: NSPoint,
        in window: NSWindow
    ) throws -> NSEvent {
        try XCTUnwrap(
            NSEvent.mouseEvent(
                with: type,
                location: location,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: window.windowNumber,
                context: nil,
                eventNumber: 0,
                clickCount: 1,
                pressure: 1
            )
        )
    }

    @MainActor
    private final class PointerLocation {
        var location: NSPoint

        init(_ location: NSPoint) {
            self.location = location
        }
    }

    @MainActor
    func testCollapsedHeaderHitTestLimitsToTopDragRegionWhileWindowIsStillTall() throws {
        let display = DisplayDescriptor(
            identity: DisplayIdentity(rawValue: "header-hit-test-display"),
            visibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 900)
        )
        let portal = try Portal(
            frame: CGRect(x: 100, y: 500, width: 360, height: 240),
            display: display
        )
        let controller = PortalWindowController(
            portal: portal,
            loadingCoordinator: FolderLoadingCoordinator(),
            initialFrame: portal.frame
        )
        let window = try XCTUnwrap(controller.window as? PortalWindow)
        defer { window.close() }
        window.contentView?.layoutSubtreeIfNeeded()
        window.setCollapsed(true)
        let contentView = try XCTUnwrap(window.contentView)
        let topBlankPoint = NSPoint(x: contentView.bounds.midX, y: contentView.bounds.maxY - 12)
        let lowerBodyPoint = NSPoint(x: contentView.bounds.midX, y: 60)

        XCTAssertTrue(window.isPortalHeaderBlankRegion(at: topBlankPoint))
        XCTAssertFalse(window.isPortalHeaderBlankRegion(at: lowerBodyPoint))
        XCTAssertFalse(window.isPortalDragRegion(at: lowerBodyPoint))
    }

    private final class NativePortalWindowFactory: PortalWindowBuilding {
        private(set) var controllers: [PortalWindowController] = []

        func makeWindow(for portal: Portal) -> any PortalWindowPresenting {
            let controller = PortalWindowController(
                portal: portal,
                loadingCoordinator: FolderLoadingCoordinator(),
                initialFrame: portal.frame
            )
            controllers.append(controller)
            return controller
        }
    }

    @MainActor
    private final class ControlActionRecorder: NSObject {
        var events: [String] = []

        @objc func performAction() {
            events.append("action")
        }
    }
}
