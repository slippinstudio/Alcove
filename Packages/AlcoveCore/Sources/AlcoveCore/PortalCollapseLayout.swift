// PortalCollapseLayout.swift
// AlcoveCore — Pure accordion collapse/expand geometry for vertical portal chains.

import CoreGraphics
import Foundation

public enum PortalCollapseLayoutError: Error, Sendable, Equatable {
    case mismatchedCounts(frames: Int, expandedSizes: Int)
    case invalidToggledIndex(Int)
    case invalidCollapsedHeight(CGFloat)
    case invalidMinimumGap(CGFloat)
    case invalidAttachmentThreshold(CGFloat)
    case nonFiniteValue(String)
}

/// Computes durable window frames when one portal collapses to its header bar
/// or expands back to its full height. Vertical downstream chains attached
/// below the toggled portal move together in accordion fashion.
public enum PortalCollapseLayout {
    public static func toggledFrames(
        currentFrames: [CGRect],
        expandedSizes: [CGSize],
        collapsedIndices: Set<Int>,
        toggledIndex: Int,
        visibleFrame: CGRect,
        minimumGap: CGFloat,
        collapsedHeight: CGFloat = PortalLayoutMetrics.tabBarHeight,
        attachmentThreshold: CGFloat = PortalFrameReflow.defaultAttachmentThreshold
    ) throws -> [CGRect]? {
        guard currentFrames.count == expandedSizes.count else {
            throw PortalCollapseLayoutError.mismatchedCounts(
                frames: currentFrames.count,
                expandedSizes: expandedSizes.count
            )
        }
        guard currentFrames.indices.contains(toggledIndex) else {
            throw PortalCollapseLayoutError.invalidToggledIndex(toggledIndex)
        }
        guard collapsedHeight.isFinite, collapsedHeight > 0 else {
            throw PortalCollapseLayoutError.invalidCollapsedHeight(collapsedHeight)
        }
        guard minimumGap.isFinite, minimumGap >= 0 else {
            throw PortalCollapseLayoutError.invalidMinimumGap(minimumGap)
        }
        guard attachmentThreshold.isFinite, attachmentThreshold >= 0 else {
            throw PortalCollapseLayoutError.invalidAttachmentThreshold(attachmentThreshold)
        }
        try validateFinite(visibleFrame, label: "visibleFrame")
        for (index, frame) in currentFrames.enumerated() {
            try validateFinite(frame, label: "currentFrames[\(index)]")
        }
        for (index, size) in expandedSizes.enumerated() {
            guard size.width.isFinite, size.height.isFinite else {
                throw PortalCollapseLayoutError.nonFiniteValue("expandedSizes[\(index)]")
            }
        }

        let isCollapsing = !collapsedIndices.contains(toggledIndex)
        let currentToggled = currentFrames[toggledIndex]
        let targetWidth = isCollapsing
            ? min(currentToggled.width, expandedSizes[toggledIndex].width)
            : expandedSizes[toggledIndex].width
        let targetHeight = isCollapsing ? collapsedHeight : expandedSizes[toggledIndex].height
        let targetMinX: CGFloat
        if isCollapsing, targetWidth < currentToggled.width {
            let minBound = visibleFrame.minX + minimumGap
            let maxBound = visibleFrame.maxX - minimumGap - targetWidth
            targetMinX = min(max(currentToggled.minX, minBound), maxBound)
        } else {
            targetMinX = currentToggled.minX
        }
        let toggledTargetFrame = CGRect(
            x: targetMinX,
            y: currentToggled.maxY - targetHeight,
            width: targetWidth,
            height: targetHeight
        )
        let deltaY = currentToggled.height - targetHeight

        let downstreamChain = findDownstreamChain(
            startingFrom: toggledIndex,
            frames: currentFrames,
            attachmentThreshold: attachmentThreshold
        )

        var directFrames = currentFrames
        directFrames[toggledIndex] = toggledTargetFrame
        for index in downstreamChain {
            directFrames[index] = currentFrames[index].offsetBy(dx: 0, dy: deltaY)
        }

        let changedIndices = Set([toggledIndex]).union(downstreamChain)
        if changedFramesValid(
            directFrames,
            changedIndices: changedIndices,
            visibleFrame: visibleFrame,
            minimumGap: minimumGap
        ) {
            return directFrames
        }

        if isCollapsing {
            let nonChainOthers = currentFrames.enumerated().compactMap { offset, frame in
                offset == toggledIndex || downstreamChain.contains(offset) ? nil : frame
            }
            if (try? PortalFrameConstraints.isValidPlacement(
                frame: toggledTargetFrame,
                visibleFrame: visibleFrame,
                otherPortalFrames: nonChainOthers,
                minimumGap: minimumGap
            )) == true {
                return clampedCollapseFrames(
                    currentFrames: currentFrames,
                    toggledIndex: toggledIndex,
                    toggledTargetFrame: toggledTargetFrame,
                    downstreamChain: downstreamChain,
                    maxDeltaY: max(0, deltaY),
                    visibleFrame: visibleFrame,
                    minimumGap: minimumGap
                )
            }
            // Reject targets that violate screen edges; only reflow portal-to-portal
            // conflicts (such as cascaded overlapping layouts after display shrink).
            guard (try? PortalFrameConstraints.isValidPlacement(
                frame: toggledTargetFrame,
                visibleFrame: visibleFrame,
                otherPortalFrames: [],
                minimumGap: minimumGap
            )) == true else {
                return nil
            }
            return try reflowedToggledFrames(
                currentFrames: currentFrames,
                toggledIndex: toggledIndex,
                toggledTargetFrame: toggledTargetFrame,
                visibleFrame: visibleFrame,
                minimumGap: minimumGap,
                attachmentThreshold: attachmentThreshold
            )
        }

        // Expanding ran into another portal or the bottom screen edge; try reflow
        // with the expanding portal anchored first, then allowing it to move, and
        // finally repacking from the top-left when centered panels cannot fit stacked.
        if let reflowed = try reflowedToggledFrames(
            currentFrames: currentFrames,
            toggledIndex: toggledIndex,
            toggledTargetFrame: toggledTargetFrame,
            visibleFrame: visibleFrame,
            minimumGap: minimumGap,
            attachmentThreshold: attachmentThreshold
        ) {
            return reflowed
        }

        let usableFrame = visibleFrame.insetBy(dx: minimumGap, dy: minimumGap)
        let oversizedOtherIndices = currentFrames.indices.filter { index in
            guard index != toggledIndex else { return false }
            let frame = currentFrames[index]
            return frame.width > usableFrame.width || frame.height > usableFrame.height
        }
        let movableOthers = currentFrames.indices.filter {
            $0 != toggledIndex && !oversizedOtherIndices.contains($0)
        }
        let fixedObstacles = oversizedOtherIndices.map { currentFrames[$0] }
        let movableAnchoredOrder = [toggledIndex] + movableOthers
        let repackedTargets = movableAnchoredOrder.map { index -> CGRect in
            let size = index == toggledIndex ? toggledTargetFrame.size : currentFrames[index].size
            return CGRect(
                x: usableFrame.minX,
                y: usableFrame.maxY - size.height,
                width: size.width,
                height: size.height
            )
        }
        if let repacked = try PortalFrameReflow.reflowedFrames(
            repackedTargets,
            attachmentReferenceFrames: repackedTargets,
            fixedObstacleFrames: fixedObstacles,
            visibleFrame: visibleFrame,
            minimumGap: minimumGap,
            attachmentThreshold: attachmentThreshold
        ) {
            var result = currentFrames
            for (orderedOffset, originalIndex) in movableAnchoredOrder.enumerated() {
                result[originalIndex] = repacked[orderedOffset]
            }
            return result
        }
        return nil
    }

    private static func reflowedToggledFrames(
        currentFrames: [CGRect],
        toggledIndex: Int,
        toggledTargetFrame: CGRect,
        visibleFrame: CGRect,
        minimumGap: CGFloat,
        attachmentThreshold: CGFloat
    ) throws -> [CGRect]? {
        let usableFrame = visibleFrame.insetBy(dx: minimumGap, dy: minimumGap)
        // Treat unrelated portals that exceed the current display's usable bounds
        // (e.g. an oversized expanded window retained after moving to a narrower display)
        // as fixed obstacles so they do not block other portals from expanding.
        let oversizedOtherIndices = currentFrames.indices.filter { index in
            guard index != toggledIndex else { return false }
            let frame = currentFrames[index]
            return frame.width > usableFrame.width || frame.height > usableFrame.height
        }
        let movableOthers = currentFrames.indices.filter {
            $0 != toggledIndex && !oversizedOtherIndices.contains($0)
        }
        let fixedObstacles = oversizedOtherIndices.map { currentFrames[$0] }
        let anchoredOrder = [toggledIndex] + movableOthers
        let movableOrder = movableOthers + [toggledIndex]

        for order in [anchoredOrder, movableOrder] {
            let orderedTargets = order.map { index in
                index == toggledIndex ? toggledTargetFrame : currentFrames[index]
            }
            let orderedReferences = order.map { currentFrames[$0] }
            if let reflowed = try PortalFrameReflow.reflowedFrames(
                orderedTargets,
                attachmentReferenceFrames: orderedReferences,
                fixedObstacleFrames: fixedObstacles,
                visibleFrame: visibleFrame,
                minimumGap: minimumGap,
                attachmentThreshold: attachmentThreshold
            ) {
                var result = currentFrames
                for (orderedOffset, originalIndex) in order.enumerated() {
                    result[originalIndex] = reflowed[orderedOffset]
                }
                return result
            }
        }
        return nil
    }

    public static func downstreamChainIndices(
        startingFrom root: Int,
        frames: [CGRect],
        attachmentThreshold: CGFloat = PortalFrameReflow.defaultAttachmentThreshold
    ) -> Set<Int> {
        guard frames.indices.contains(root) else { return [] }
        return findDownstreamChain(
            startingFrom: root,
            frames: frames,
            attachmentThreshold: attachmentThreshold
        )
    }

    private static func findDownstreamChain(
        startingFrom root: Int,
        frames: [CGRect],
        attachmentThreshold: CGFloat
    ) -> Set<Int> {
        var visited: Set<Int> = [root]
        var queue: [Int] = [root]
        var head = 0

        while head < queue.count {
            let currentIndex = queue[head]
            head += 1
            let current = frames[currentIndex]

            for candidateIndex in frames.indices where !visited.contains(candidateIndex) {
                let candidate = frames[candidateIndex]
                let overlapsHorizontally = current.minX < candidate.maxX
                    && candidate.minX < current.maxX
                guard overlapsHorizontally else { continue }
                let gap = current.minY - candidate.maxY
                guard gap >= 0, gap <= attachmentThreshold else { continue }
                visited.insert(candidateIndex)
                queue.append(candidateIndex)
            }
        }

        visited.remove(root)
        return visited
    }

    private static func clampedCollapseFrames(
        currentFrames: [CGRect],
        toggledIndex: Int,
        toggledTargetFrame: CGRect,
        downstreamChain: Set<Int>,
        maxDeltaY: CGFloat,
        visibleFrame: CGRect,
        minimumGap: CGFloat
    ) -> [CGRect] {
        var result = currentFrames
        result[toggledIndex] = toggledTargetFrame

        let usableFrame = visibleFrame.insetBy(dx: minimumGap, dy: minimumGap)
        let sortedChain = downstreamChain.sorted { first, second in
            if currentFrames[first].maxY != currentFrames[second].maxY {
                return currentFrames[first].maxY > currentFrames[second].maxY
            }
            return first < second
        }

        for index in sortedChain {
            let frame = currentFrames[index]
            var allowedShift = maxDeltaY
            if usableFrame.height >= frame.height {
                let maxTopShift = usableFrame.maxY - frame.maxY
                allowedShift = min(allowedShift, max(0, maxTopShift))
            } else {
                allowedShift = 0
            }

            for otherIndex in result.indices where otherIndex != index {
                let blocker = result[otherIndex]
                let horizontalConflict = frame.maxX + minimumGap > blocker.minX
                    && blocker.maxX + minimumGap > frame.minX
                guard horizontalConflict else { continue }
                // Blockers strictly below this frame cannot impede upward motion.
                guard blocker.maxY > frame.minY else { continue }
                // If already vertically overlapping (e.g. cascaded or legacy layout), refuse upward slide.
                if blocker.minY < frame.maxY {
                    allowedShift = 0
                    break
                }
                let clearance = blocker.minY - minimumGap - frame.maxY
                allowedShift = min(allowedShift, max(0, clearance))
            }

            result[index] = frame.offsetBy(dx: 0, dy: allowedShift)
        }

        return result
    }

    private static func changedFramesValid(
        _ frames: [CGRect],
        changedIndices: Set<Int>,
        visibleFrame: CGRect,
        minimumGap: CGFloat
    ) -> Bool {
        for index in changedIndices {
            let others = frames.enumerated().compactMap { offset, frame in
                offset == index ? nil : frame
            }
            guard (try? PortalFrameConstraints.isValidPlacement(
                frame: frames[index],
                visibleFrame: visibleFrame,
                otherPortalFrames: others,
                minimumGap: minimumGap
            )) == true else {
                return false
            }
        }
        return true
    }

    private static func validateFinite(_ rect: CGRect, label: String) throws {
        guard rect.origin.x.isFinite,
              rect.origin.y.isFinite,
              rect.width.isFinite,
              rect.height.isFinite else {
            throw PortalCollapseLayoutError.nonFiniteValue(label)
        }
    }
}
