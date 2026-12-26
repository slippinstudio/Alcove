import AlcoveCore
import AppKit

@MainActor
enum PortalLayoutPlanner {
    struct SpacingEntry {
        let id: PortalID
        let frame: NSRect
        let isCollapsed: Bool
        let minimumWidth: CGFloat
        let minimumHeight: CGFloat

        init(
            id: PortalID,
            frame: NSRect,
            isCollapsed: Bool = false,
            minimumWidth: CGFloat = 0,
            minimumHeight: CGFloat = 0
        ) {
            self.id = id
            self.frame = frame
            self.isCollapsed = isCollapsed
            self.minimumWidth = minimumWidth
            self.minimumHeight = minimumHeight
        }
    }

    struct IconSizeEntry {
        let id: PortalID
        let gridCapacity: GridCapacity
        let referenceFrame: NSRect
        let displayIdentity: DisplayIdentity?
        let isCollapsed: Bool

        init(
            id: PortalID,
            gridCapacity: GridCapacity,
            referenceFrame: NSRect,
            displayIdentity: DisplayIdentity? = nil,
            isCollapsed: Bool = false
        ) {
            self.id = id
            self.gridCapacity = gridCapacity
            self.referenceFrame = referenceFrame
            self.displayIdentity = displayIdentity
            self.isCollapsed = isCollapsed
        }
    }

    static func spacingPlan(
        snapshot: DisplaySnapshot,
        spacing: CGFloat,
        entries: [SpacingEntry]
    ) -> [PortalID: NSRect]? {
        var entriesByDisplay: [DisplayIdentity: [SpacingEntry]] = [:]
        for entry in entries {
            guard let display = try? LegacyFrameDisplayResolver.resolve(
                frame: entry.frame,
                in: snapshot
            ) else {
                return nil
            }
            entriesByDisplay[display.identity, default: []].append(entry)
        }

        var plan: [PortalID: NSRect] = [:]
        for display in snapshot.displays {
            guard let displayEntries = entriesByDisplay[display.identity] else { continue }
            let usableFrame = display.visibleFrame.insetBy(dx: spacing, dy: spacing)
            let targetFrames = displayEntries.map { entry -> NSRect in
                if entry.isCollapsed {
                    guard entry.frame.width > usableFrame.width,
                          usableFrame.width >= entry.minimumWidth else {
                        return entry.frame
                    }
                    let clampedX = min(
                        max(entry.frame.minX, usableFrame.minX),
                        usableFrame.maxX - usableFrame.width
                    )
                    return NSRect(
                        x: clampedX,
                        y: entry.frame.minY,
                        width: usableFrame.width,
                        height: entry.frame.height
                    )
                }
                guard entry.frame.width > usableFrame.width || entry.frame.height > usableFrame.height,
                      entry.minimumWidth > 0,
                      entry.minimumHeight > 0,
                      usableFrame.width >= entry.minimumWidth,
                      usableFrame.height >= entry.minimumHeight else {
                    return entry.frame
                }
                let clampedWidth = min(entry.frame.width, usableFrame.width)
                let clampedHeight = min(entry.frame.height, usableFrame.height)
                let clampedX = min(
                    max(entry.frame.minX, usableFrame.minX),
                    usableFrame.maxX - clampedWidth
                )
                let clampedY = min(
                    max(entry.frame.maxY - clampedHeight, usableFrame.minY),
                    usableFrame.maxY - clampedHeight
                )
                return NSRect(
                    x: clampedX,
                    y: clampedY,
                    width: clampedWidth,
                    height: clampedHeight
                )
            }
            let result: [NSRect]?
            do {
                result = try PortalFrameReflow.reflowedFrames(
                    targetFrames,
                    attachmentReferenceFrames: displayEntries.map(\.frame),
                    visibleFrame: display.visibleFrame,
                    minimumGap: spacing
                )
            } catch {
                return nil
            }
            guard let reflowedFrames = result else { return nil }
            for (entry, frame) in zip(displayEntries, reflowedFrames) {
                plan[entry.id] = frame
            }
        }
        return plan
    }

    static func iconSizePlan(
        snapshot: DisplaySnapshot,
        iconSize: IconSize,
        spacing: CGFloat,
        entries: [IconSizeEntry]
    ) -> [PortalID: NSRect]? {
        let iconLayout = PortalIconLayout.fixed(iconSize)
        var entriesByDisplay: [DisplayIdentity: [(
            entry: IconSizeEntry,
            targetFrame: NSRect
        )]] = [:]

        for entry in entries {
            guard let display = entry.displayIdentity.flatMap({ snapshot.display(with: $0) })
                ?? (try? LegacyFrameDisplayResolver.resolve(
                    frame: entry.referenceFrame,
                    in: snapshot
                )) else {
                return nil
            }
            let contentSize = PortalViewController.contentSize(
                for: entry.gridCapacity,
                iconLayout: iconLayout
            )
            let expandedFrameSize = NSWindow.frameRect(
                forContentRect: NSRect(origin: .zero, size: contentSize),
                styleMask: PortalWindow.windowStyleMask
            ).size
            let usableFrame = display.visibleFrame.insetBy(dx: spacing, dy: spacing)
            let minimumContentSize = PortalViewController.minimumContentSize(for: iconLayout)
            let minimumFrameSize = NSWindow.frameRect(
                forContentRect: NSRect(origin: .zero, size: minimumContentSize),
                styleMask: PortalWindow.windowStyleMask
            ).size
            let minimumWidth = minimumContentSize.width
            let frameSize: NSSize
            if entry.isCollapsed {
                let collapsedWidth = usableFrame.width >= minimumWidth
                    ? min(expandedFrameSize.width, usableFrame.width)
                    : expandedFrameSize.width
                frameSize = NSSize(width: collapsedWidth, height: PortalViewController.tabBarHeight)
            } else if usableFrame.width >= minimumFrameSize.width,
                      usableFrame.height >= minimumFrameSize.height {
                frameSize = NSSize(
                    width: min(expandedFrameSize.width, usableFrame.width),
                    height: min(expandedFrameSize.height, usableFrame.height)
                )
            } else {
                frameSize = expandedFrameSize
            }
            let targetFrame = NSRect(
                x: entry.referenceFrame.minX,
                y: entry.referenceFrame.maxY - frameSize.height,
                width: frameSize.width,
                height: frameSize.height
            )
            entriesByDisplay[display.identity, default: []].append((entry, targetFrame))
        }

        var plan: [PortalID: NSRect] = [:]
        for display in snapshot.displays {
            guard let displayEntries = entriesByDisplay[display.identity] else { continue }
            let result: [NSRect]?
            do {
                result = try PortalFrameReflow.reflowedFrames(
                    displayEntries.map(\.targetFrame),
                    attachmentReferenceFrames: displayEntries.map(\.entry.referenceFrame),
                    visibleFrame: display.visibleFrame,
                    minimumGap: spacing
                )
            } catch {
                return nil
            }
            guard let reflowedFrames = result else { return nil }
            for (entry, frame) in zip(displayEntries, reflowedFrames) {
                plan[entry.entry.id] = frame
            }
        }
        return plan
    }
}
