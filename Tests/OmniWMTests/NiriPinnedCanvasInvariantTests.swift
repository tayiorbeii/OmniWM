// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
@testable import OmniWM
import XCTest

extension NiriPinnedCanvasTests {
    private func assertInsideCanvas(
        _ token: WindowToken,
        _ fixture: Fixture,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        let lanes = try XCTUnwrap(fixture.lanes(), file: file, line: line)
        let result = fixture.layout()
        XCTAssertNil(result.hiddenHandles[token], file: file, line: line)
        let frame = try XCTUnwrap(result.frames[token], file: file, line: line)
        XCTAssertGreaterThanOrEqual(frame.minX, lanes.geometry.canvasWorkingFrame.minX - 0.5, file: file, line: line)
        XCTAssertLessThanOrEqual(frame.maxX, lanes.geometry.canvasWorkingFrame.maxX + 0.5, file: file, line: line)
    }

    func testExpellingLeftFromThePinnedColumnKeepsThePin() throws {
        var fixture = makeFixture()
        let pinned = fixture.column(0)
        XCTAssertTrue(fixture.engine.consumeWindow(
            fixture.window(1), into: pinned, enteringFrom: .right, context: fixture.context, state: &fixture.state
        ))
        XCTAssertTrue(fixture.pin(0))

        XCTAssertTrue(fixture.engine.expelWindow(
            fixture.window(1), to: .left, context: fixture.context, state: &fixture.state
        ))

        XCTAssertTrue(fixture.engine.columns(in: fixture.workspaceId).first === pinned)
        XCTAssertTrue(try XCTUnwrap(fixture.lanes()).primary === pinned)
    }

    func testSettlingTheViewportKeepsTheLastCanvasColumnInsideTheCanvas() throws {
        var fixture = makeFixture(count: 4)
        XCTAssertTrue(fixture.pin(0))
        fixture.show(3)

        _ = fixture.engine.correctViewportAfterColumnRemoval(context: fixture.context, state: &fixture.state)

        try assertInsideCanvas(fixture.tokens[3], fixture)
    }

    func testReenteringTheSplitAfterTheCanvasWasHiddenShowsTheFirstCanvasColumn() throws {
        var fixture = makeFixture(count: 3)
        XCTAssertTrue(fixture.pin(0))
        fixture.engine.setProjectionExclusions(Set(fixture.tokens.dropFirst()), in: fixture.workspaceId)
        XCTAssertNil(fixture.lanes())
        fixture.state.selectedNodeId = fixture.window(0).id
        fixture.state.activeColumnIndex = 0
        fixture.state.jumpOffset(to: 0)

        fixture.engine.setProjectionExclusions([fixture.tokens[2]], in: fixture.workspaceId)

        try assertInsideCanvas(fixture.tokens[1], fixture)
    }

    func testDraggingACanvasColumnsLeftEdgeStopsAtThePinnedLane() throws {
        var fixture = makeFixture(count: 3, width: 0.4)
        XCTAssertTrue(fixture.pin(0))
        fixture.show(1)
        let start = try XCTUnwrap(fixture.layout().frames[fixture.tokens[1]])
        let anchor = CGPoint(x: start.minX, y: start.midY)
        XCTAssertTrue(fixture.engine.interactiveResizeBegin(
            windowId: fixture.window(1).id, edges: .left, startLocation: anchor,
            in: fixture.workspaceId, orientation: .horizontal, viewOffset: fixture.state.viewOffset
        ))
        var state = fixture.state
        _ = fixture.engine.interactiveResizeUpdate(
            currentLocation: CGPoint(x: anchor.x - 300, y: anchor.y),
            monitorFrame: fixture.frame,
            gaps: LayoutGaps(horizontal: fixture.gap, vertical: fixture.gap),
            viewportState: { update in update(&state) }
        )
        fixture.state = state

        try assertInsideCanvas(fixture.tokens[1], fixture)
    }

    func testClosingThePinnedColumnForgetsItsLaneWidth() {
        var fixture = makeFixture()
        XCTAssertTrue(fixture.pin(0))
        XCTAssertTrue(fixture.engine.adjustPinnedCanvasRatio(by: 0.1, in: fixture.workspaceId))

        fixture.engine.removeWindow(token: fixture.tokens[0], in: fixture.workspaceId)

        XCTAssertNil(fixture.engine.states[fixture.workspaceId]?.pinnedCanvas)
        XCTAssertTrue(fixture.pin(1))
        XCTAssertEqual(
            fixture.engine.pinnedCanvasIntent(in: fixture.workspaceId)?.primaryRatio,
            NiriPinnedCanvasIntent.defaultPrimaryRatio
        )
    }

    func testMovingThePinnedColumnToAnotherWorkspaceAndBackDoesNotRestoreThePin() throws {
        var fixture = makeFixture(count: 2)
        let other = WorkspaceDescriptor.ID()
        let monitor = Monitor(
            id: Monitor.ID(displayId: 97), displayId: 97, frame: fixture.frame, visibleFrame: fixture.frame,
            hasNotch: false, name: "Pinned canvas"
        )
        fixture.engine.syncWorkspaceAssignments(
            [(workspaceId: fixture.workspaceId, monitor: monitor), (workspaceId: other, monitor: monitor)],
            orientations: [monitor.id: .horizontal]
        )
        XCTAssertTrue(fixture.pin(0))
        let pinned = fixture.column(0)
        var otherState = ViewportState()

        XCTAssertNotNil(fixture.engine.moveColumnToWorkspace(
            pinned, from: fixture.workspaceId,
            to: NiriWorkspaceDestination(workspaceId: other, orientation: .horizontal),
            sourceState: &fixture.state, targetState: &otherState
        ))
        fixture.engine.removeWindow(token: fixture.tokens[1], in: fixture.workspaceId)
        XCTAssertNotNil(fixture.engine.moveColumnToWorkspace(
            pinned, from: other,
            to: NiriWorkspaceDestination(workspaceId: fixture.workspaceId, orientation: .horizontal),
            sourceState: &otherState, targetState: &fixture.state
        ))

        XCTAssertTrue(fixture.engine.columns(in: fixture.workspaceId).first === pinned)
        XCTAssertNil(fixture.engine.pinnedCanvasIntent(in: fixture.workspaceId))
    }
}
