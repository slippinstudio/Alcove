import AlcoveCore
import AppKit

@MainActor
struct PortalLayoutImporter {
    private let locationValidator: FolderLocationValidator

    init(locationValidator: FolderLocationValidator) {
        self.locationValidator = locationValidator
    }

    func portals(
        from backup: AlcoveLayoutBackup,
        appearance: PortalAppearancePreferences,
        display: DisplayDescriptor
    ) async throws -> [Portal] {
        let backup = try await backupWithValidatedFolderLocations(backup)
        let visibleFrame = display.visibleFrame
        let spacing = appearance.spacing.points
        let usableFrame = visibleFrame.insetBy(dx: spacing, dy: spacing)
        let iconLayout = PortalIconLayout.fixed(appearance.iconSize)
        var portals: [Portal] = []
        var desiredFrames: [NSRect] = []
        portals.reserveCapacity(backup.portals.count)
        desiredFrames.reserveCapacity(backup.portals.count)

        for importedPortal in backup.portals {
            let contentSize = PortalViewController.contentSize(
                for: importedPortal.gridCapacity,
                iconLayout: iconLayout
            )
            let expandedFrameSize = NSWindow.frameRect(
                forContentRect: NSRect(origin: .zero, size: contentSize),
                styleMask: PortalWindow.windowStyleMask
            ).size
            let minimumContentSize = PortalViewController.minimumContentSize(for: iconLayout)
            let minimumFrameSize = NSWindow.frameRect(
                forContentRect: NSRect(origin: .zero, size: minimumContentSize),
                styleMask: PortalWindow.windowStyleMask
            ).size
            let minimumWidth = minimumContentSize.width
            let frameSize: NSSize
            if importedPortal.isCollapsed {
                let collapsedWidth: CGFloat
                if expandedFrameSize.width <= usableFrame.width {
                    collapsedWidth = expandedFrameSize.width
                } else if importedPortal.size.width >= minimumWidth,
                          importedPortal.size.width <= usableFrame.width,
                          importedPortal.size.width <= expandedFrameSize.width {
                    collapsedWidth = importedPortal.size.width
                } else if usableFrame.width >= minimumWidth {
                    collapsedWidth = usableFrame.width
                } else {
                    collapsedWidth = expandedFrameSize.width
                }
                frameSize = NSSize(width: collapsedWidth, height: PortalViewController.tabBarHeight)
            } else if expandedFrameSize.width <= usableFrame.width,
                      expandedFrameSize.height <= usableFrame.height {
                frameSize = expandedFrameSize
            } else if importedPortal.size.width >= minimumFrameSize.width,
                      importedPortal.size.height >= minimumFrameSize.height,
                      importedPortal.size.width <= usableFrame.width,
                      importedPortal.size.height <= usableFrame.height,
                      importedPortal.size.width <= expandedFrameSize.width,
                      importedPortal.size.height <= expandedFrameSize.height {
                frameSize = importedPortal.size
            } else {
                frameSize = expandedFrameSize
            }
            guard frameSize.width <= usableFrame.width,
                  frameSize.height <= usableFrame.height else {
                throw PortalCoordinatorError.placementUnavailable
            }
            let frame = NSRect(
                x: visibleFrame.minX
                    + CGFloat(importedPortal.normalizedAnchor.x)
                    * (visibleFrame.width - frameSize.width),
                y: visibleFrame.minY
                    + CGFloat(importedPortal.normalizedAnchor.y)
                    * (visibleFrame.height - frameSize.height),
                width: frameSize.width,
                height: frameSize.height
            )
            let tabs = importedPortal.folderURLs.map { FolderTab(folderURL: $0) }
            let selectedTabID = importedPortal.selectedFolderIndex.map { tabs[$0].id }
            let placement = try PlacementRecord(frame: frame, display: display)
            portals.append(try Portal(
                id: importedPortal.id,
                tabs: tabs,
                selectedTabID: selectedTabID,
                placement: placement,
                iconLayout: iconLayout,
                backgroundStyle: appearance.backgroundStyle,
                gridCapacity: importedPortal.gridCapacity,
                isPinned: importedPortal.isPinned,
                isCollapsed: importedPortal.isCollapsed,
                sortOrder: importedPortal.sortOrder,
                tint: importedPortal.tint
            ))
            desiredFrames.append(frame)
        }

        let allDesiredFramesValid = try desiredFrames.indices.allSatisfy { index in
            let otherFrames = desiredFrames.enumerated().compactMap { otherIndex, otherFrame in
                otherIndex == index ? nil : otherFrame
            }
            return try PortalFrameConstraints.isValidPlacement(
                frame: desiredFrames[index],
                visibleFrame: visibleFrame,
                otherPortalFrames: otherFrames,
                minimumGap: spacing
            )
        }
        let resolvedFrames: [NSRect]
        if allDesiredFramesValid {
            resolvedFrames = desiredFrames
        } else {
            guard let reflowedFrames = try PortalFrameReflow.reflowedFrames(
                desiredFrames,
                visibleFrame: visibleFrame,
                minimumGap: spacing
            ) else {
                throw PortalCoordinatorError.placementUnavailable
            }
            resolvedFrames = reflowedFrames
        }
        for index in portals.indices {
            try portals[index].recordUserPlacement(
                frame: resolvedFrames[index],
                display: display
            )
        }
        return portals
    }

    private func backupWithValidatedFolderLocations(
        _ backup: AlcoveLayoutBackup
    ) async throws -> AlcoveLayoutBackup {
        var validatedPortals: [AlcoveLayoutBackupPortal] = []
        validatedPortals.reserveCapacity(backup.portals.count)
        for portal in backup.portals {
            var validatedFolderURLs: [URL] = []
            validatedFolderURLs.reserveCapacity(portal.folderURLs.count)
            for folderURL in portal.folderURLs {
                validatedFolderURLs.append(
                    try await locationValidator.validateForRestoration(folderURL)
                )
            }
            validatedPortals.append(AlcoveLayoutBackupPortal(
                id: portal.id,
                sortOrder: portal.sortOrder,
                tint: portal.tint,
                isPinned: portal.isPinned,
                isCollapsed: portal.isCollapsed,
                normalizedAnchor: portal.normalizedAnchor,
                size: portal.size,
                gridCapacity: portal.gridCapacity,
                folderURLs: validatedFolderURLs,
                selectedFolderIndex: portal.selectedFolderIndex
            ))
        }
        return AlcoveLayoutBackup(global: backup.global, portals: validatedPortals)
    }
}
