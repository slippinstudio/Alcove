import AlcoveCore
import CoreGraphics
import Testing

@Test
func collapseSinglePortalKeepsTopEdgeAnchored() throws {
    let visible = CGRect(x: 0, y: 0, width: 1200, height: 900)
    let original = CGRect(x: 40, y: 500, width: 320, height: 240)
    let result = try PortalCollapseLayout.toggledFrames(
        currentFrames: [original],
        expandedSizes: [original.size],
        collapsedIndices: [],
        toggledIndex: 0,
        visibleFrame: visible,
        minimumGap: 8
    )

    #expect(result == [CGRect(x: 40, y: 700, width: 320, height: 40)])
}

@Test
func collapseAndExpandVerticalChainMovesDownstreamTogether() throws {
    let visible = CGRect(x: 0, y: 0, width: 1200, height: 900)
    let top = CGRect(x: 40, y: 600, width: 320, height: 240)
    let middle = CGRect(x: 40, y: 352, width: 320, height: 240)
    let bottom = CGRect(x: 40, y: 104, width: 320, height: 240)
    let expandedSizes = [top.size, middle.size, bottom.size]

    let collapsed = try #require(
        try PortalCollapseLayout.toggledFrames(
            currentFrames: [top, middle, bottom],
            expandedSizes: expandedSizes,
            collapsedIndices: [],
            toggledIndex: 0,
            visibleFrame: visible,
            minimumGap: 8
        )
    )
    #expect(collapsed[0] == CGRect(x: 40, y: 800, width: 320, height: 40))
    #expect(collapsed[1] == CGRect(x: 40, y: 552, width: 320, height: 240))
    #expect(collapsed[2] == CGRect(x: 40, y: 304, width: 320, height: 240))

    let expanded = try #require(
        try PortalCollapseLayout.toggledFrames(
            currentFrames: collapsed,
            expandedSizes: expandedSizes,
            collapsedIndices: [0],
            toggledIndex: 0,
            visibleFrame: visible,
            minimumGap: 8
        )
    )
    #expect(expanded == [top, middle, bottom])
}

@Test
func collapseLeavesUnattachedSideOrDistantPortalUnchanged() throws {
    let visible = CGRect(x: 0, y: 0, width: 1200, height: 900)
    let top = CGRect(x: 40, y: 600, width: 320, height: 240)
    let side = CGRect(x: 400, y: 352, width: 320, height: 240)
    let distant = CGRect(x: 40, y: 200, width: 320, height: 240)

    let collapsed = try #require(
        try PortalCollapseLayout.toggledFrames(
            currentFrames: [top, side, distant],
            expandedSizes: [top.size, side.size, distant.size],
            collapsedIndices: [],
            toggledIndex: 0,
            visibleFrame: visible,
            minimumGap: 8
        )
    )
    #expect(collapsed[0] == CGRect(x: 40, y: 800, width: 320, height: 40))
    #expect(collapsed[1] == side)
    #expect(collapsed[2] == distant)
}

@Test
func collapseClampsDownstreamWhenBlockedBySidePanel() throws {
    let visible = CGRect(x: 0, y: 0, width: 1200, height: 900)
    let top = CGRect(x: 40, y: 600, width: 200, height: 240)
    let bottom = CGRect(x: 40, y: 352, width: 420, height: 240)
    let blocker = CGRect(x: 260, y: 650, width: 200, height: 190)

    let collapsed = try #require(
        try PortalCollapseLayout.toggledFrames(
            currentFrames: [top, bottom, blocker],
            expandedSizes: [top.size, bottom.size, blocker.size],
            collapsedIndices: [],
            toggledIndex: 0,
            visibleFrame: visible,
            minimumGap: 8
        )
    )
    #expect(collapsed[0] == CGRect(x: 40, y: 800, width: 200, height: 40))
    #expect(collapsed[1].maxY == blocker.minY - 8)
    #expect(collapsed[2] == blocker)
}

@Test
func expandReflowsWhenSpaceBelowIsOccupied() throws {
    let visible = CGRect(x: 0, y: 0, width: 1200, height: 900)
    let collapsedTop = CGRect(x: 40, y: 800, width: 320, height: 40)
    let inserted = CGRect(x: 40, y: 552, width: 320, height: 240)
    let expandedSizes = [CGSize(width: 320, height: 240), inserted.size]

    let expanded = try #require(
        try PortalCollapseLayout.toggledFrames(
            currentFrames: [collapsedTop, inserted],
            expandedSizes: expandedSizes,
            collapsedIndices: [0],
            toggledIndex: 0,
            visibleFrame: visible,
            minimumGap: 8
        )
    )
    #expect(expanded[0].height == 240)
    #expect(expanded[1].height == 240)
    #expect(try PortalFrameConstraints.isValidPlacement(
        frame: expanded[0],
        visibleFrame: visible,
        otherPortalFrames: [expanded[1]],
        minimumGap: 8
    ))
    #expect(try PortalFrameConstraints.isValidPlacement(
        frame: expanded[1],
        visibleFrame: visible,
        otherPortalFrames: [expanded[0]],
        minimumGap: 8
    ))
}

@Test
func expandReflowsUpwardWhenCollapsedBarIsAtBottomEdge() throws {
    let visible = CGRect(x: 0, y: 0, width: 1200, height: 900)
    let collapsedBar = CGRect(x: 40, y: 8, width: 320, height: 40)
    let expanded = try #require(
        try PortalCollapseLayout.toggledFrames(
            currentFrames: [collapsedBar],
            expandedSizes: [CGSize(width: 320, height: 240)],
            collapsedIndices: [0],
            toggledIndex: 0,
            visibleFrame: visible,
            minimumGap: 8
        )
    )
    #expect(expanded[0].height == 240)
    #expect(expanded[0].minY >= 8)
    #expect(expanded[0].maxY <= 892)
}

@Test
func expandReturnsNilWhenScreenHasNoRoom() throws {
    let visible = CGRect(x: 0, y: 0, width: 360, height: 320)
    let collapsedTop = CGRect(x: 8, y: 272, width: 320, height: 40)
    let filler = CGRect(x: 8, y: 8, width: 320, height: 256)

    let expanded = try PortalCollapseLayout.toggledFrames(
        currentFrames: [collapsedTop, filler],
        expandedSizes: [CGSize(width: 320, height: 240), filler.size],
        collapsedIndices: [0],
        toggledIndex: 0,
        visibleFrame: visible,
        minimumGap: 8
    )
    #expect(expanded == nil)
}

@Test
func collapseStopsDownstreamWhenAlreadyOverlappingSideBlocker() throws {
    let visible = CGRect(x: 0, y: 0, width: 1200, height: 900)
    let top = CGRect(x: 40, y: 600, width: 200, height: 240)
    let bottom = CGRect(x: 40, y: 352, width: 420, height: 240)
    // Intentionally overlaps bottom's top edge (592) by 2pt.
    let blocker = CGRect(x: 260, y: 590, width: 200, height: 190)

    let collapsed = try #require(
        try PortalCollapseLayout.toggledFrames(
            currentFrames: [top, bottom, blocker],
            expandedSizes: [top.size, bottom.size, blocker.size],
            collapsedIndices: [],
            toggledIndex: 0,
            visibleFrame: visible,
            minimumGap: 8
        )
    )
    #expect(collapsed[0] == CGRect(x: 40, y: 800, width: 200, height: 40))
    #expect(collapsed[1] == bottom)
    #expect(collapsed[2] == blocker)
}

@Test
func collapseReturnsNilWhenTargetHeaderViolatesEdgeGap() throws {
    let visible = CGRect(x: 0, y: 0, width: 1200, height: 900)
    let edgeFlush = CGRect(x: 0, y: 600, width: 320, height: 240)

    let collapsed = try PortalCollapseLayout.toggledFrames(
        currentFrames: [edgeFlush],
        expandedSizes: [edgeFlush.size],
        collapsedIndices: [],
        toggledIndex: 0,
        visibleFrame: visible,
        minimumGap: 8
    )
    #expect(collapsed == nil)
}

@Test
func expandRepacksCenteredPanelsSideBySideWhenStackedDoesNotFit() throws {
    let visible = CGRect(x: 0, y: 0, width: 800, height: 580)
    let collapsedTop = CGRect(x: 236, y: 532, width: 328, height: 40)
    let bottom = CGRect(x: 236, y: 208, width: 328, height: 316)

    let expanded = try #require(
        try PortalCollapseLayout.toggledFrames(
            currentFrames: [collapsedTop, bottom],
            expandedSizes: [CGSize(width: 328, height: 316), bottom.size],
            collapsedIndices: [0],
            toggledIndex: 0,
            visibleFrame: visible,
            minimumGap: 8
        )
    )
    #expect(expanded[0].height == 316)
    #expect(expanded[1].height == 316)
    #expect(try PortalFrameConstraints.isValidPlacement(
        frame: expanded[0],
        visibleFrame: visible,
        otherPortalFrames: [expanded[1]],
        minimumGap: 8
    ))
    #expect(try PortalFrameConstraints.isValidPlacement(
        frame: expanded[1],
        visibleFrame: visible,
        otherPortalFrames: [expanded[0]],
        minimumGap: 8
    ))
}

@Test
func expandClampsWidthWhenWideCollapsedPortalMovesToNarrowDisplay() throws {
    let narrowVisible = CGRect(x: 0, y: 0, width: 500, height: 600)
    let wideCollapsed = CGRect(x: 8, y: 552, width: 600, height: 40)

    let expanded = try #require(
        try PortalCollapseLayout.toggledFrames(
            currentFrames: [wideCollapsed],
            expandedSizes: [CGSize(width: 484, height: 240)],
            collapsedIndices: [0],
            toggledIndex: 0,
            visibleFrame: narrowVisible,
            minimumGap: 8
        )
    )
    #expect(expanded[0].width == 484)
    #expect(expanded[0].height == 240)
    #expect(try PortalFrameConstraints.isValidPlacement(
        frame: expanded[0],
        visibleFrame: narrowVisible,
        otherPortalFrames: [],
        minimumGap: 8
    ))
}

@Test
func collapseClampsWidthWhenWideExpandedPortalIsOnNarrowDisplay() throws {
    let narrowVisible = CGRect(x: 0, y: 0, width: 1000, height: 800)
    let wideExpanded = CGRect(x: 8, y: 400, width: 1028, height: 300)

    let collapsed = try #require(
        try PortalCollapseLayout.toggledFrames(
            currentFrames: [wideExpanded],
            expandedSizes: [CGSize(width: 984, height: 300)],
            collapsedIndices: [],
            toggledIndex: 0,
            visibleFrame: narrowVisible,
            minimumGap: 8
        )
    )
    #expect(collapsed[0] == CGRect(x: 8, y: 660, width: 984, height: 40))
}

@Test
func collapseReflowsCascadedOverlappingPanelsToSatisfyMinimumGap() throws {
    let visible = CGRect(x: 0, y: 0, width: 900, height: 600)
    // Simulates primary-display overflow cascade where top and bottom overlap
    // and only the upper 40pt header bar is exposed.
    let upper = CGRect(x: 40, y: 200, width: 320, height: 240)
    let lower = CGRect(x: 40, y: 160, width: 320, height: 240)

    let collapsed = try #require(
        try PortalCollapseLayout.toggledFrames(
            currentFrames: [upper, lower],
            expandedSizes: [upper.size, lower.size],
            collapsedIndices: [],
            toggledIndex: 0,
            visibleFrame: visible,
            minimumGap: 8
        )
    )
    #expect(collapsed[0].height == 40)
    #expect(try PortalFrameConstraints.isValidPlacement(
        frame: collapsed[0],
        visibleFrame: visible,
        otherPortalFrames: [collapsed[1]],
        minimumGap: 8
    ))
    #expect(try PortalFrameConstraints.isValidPlacement(
        frame: collapsed[1],
        visibleFrame: visible,
        otherPortalFrames: [collapsed[0]],
        minimumGap: 8
    ))
}

@Test
func expandSucceedsWhenUnrelatedOversizedPortalExceedsNarrowDisplayWidth() throws {
    let narrowVisible = CGRect(x: 0, y: 0, width: 1000, height: 700)
    // Oversized expanded portal retained at the top after display shrink.
    let oversizedTop = CGRect(x: 6, y: 394, width: 1028, height: 300)
    // Collapsed bar flush with the bottom edge; expanding down exceeds minY
    // so reflow must treat oversizedTop as a fixed obstacle instead of failing.
    let bottomBar = CGRect(x: 40, y: 6, width: 320, height: 40)

    let expanded = try #require(
        try PortalCollapseLayout.toggledFrames(
            currentFrames: [oversizedTop, bottomBar],
            expandedSizes: [oversizedTop.size, CGSize(width: 320, height: 240)],
            collapsedIndices: [1],
            toggledIndex: 1,
            visibleFrame: narrowVisible,
            minimumGap: 6
        )
    )
    #expect(expanded[0] == oversizedTop)
    #expect(expanded[1].height == 240)
    #expect(expanded[1].minY >= narrowVisible.minY + 6)
    #expect(expanded[1].maxY + 6 <= oversizedTop.minY)
}

@Test
func expandRepacksMovablePanelsSideBySideWhileKeepingOversizedObstacleFixed() throws {
    let visible = CGRect(x: 0, y: 0, width: 800, height: 800)
    let obstacle = CGRect(x: 8, y: 580, width: 828, height: 212)
    let collapsedTop = CGRect(x: 236, y: 532, width: 328, height: 40)
    let expandedBottom = CGRect(x: 236, y: 208, width: 328, height: 316)

    let expanded = try #require(
        try PortalCollapseLayout.toggledFrames(
            currentFrames: [obstacle, collapsedTop, expandedBottom],
            expandedSizes: [obstacle.size, CGSize(width: 328, height: 316), expandedBottom.size],
            collapsedIndices: [1],
            toggledIndex: 1,
            visibleFrame: visible,
            minimumGap: 8
        )
    )
    #expect(expanded[0] == obstacle)
    #expect(expanded[1].size == CGSize(width: 328, height: 316))
    #expect(expanded[2].size == CGSize(width: 328, height: 316))
    #expect(try PortalFrameConstraints.isValidPlacement(
        frame: expanded[1],
        visibleFrame: visible,
        otherPortalFrames: [expanded[0], expanded[2]],
        minimumGap: 8
    ))
    #expect(try PortalFrameConstraints.isValidPlacement(
        frame: expanded[2],
        visibleFrame: visible,
        otherPortalFrames: [expanded[0], expanded[1]],
        minimumGap: 8
    ))
}
