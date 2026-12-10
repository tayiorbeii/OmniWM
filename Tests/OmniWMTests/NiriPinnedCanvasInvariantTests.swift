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

        XCTAssertNil(fixture.lanes())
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
        XCTAssertNil(fixture.lanes())
        fixture.engine.removeWindow(token: fixture.tokens[1], in: fixture.workspaceId)
        XCTAssertNotNil(fixture.engine.moveColumnToWorkspace(
            pinned, from: other,
            to: NiriWorkspaceDestination(workspaceId: fixture.workspaceId, orientation: .horizontal),
            sourceState: &otherState, targetState: &fixture.state
        ))

        XCTAssertTrue(fixture.engine.columns(in: fixture.workspaceId).first === pinned)
        XCTAssertNil(fixture.engine.pinnedCanvasIntent(in: fixture.workspaceId))
    }

    func testReleasingAGestureOnAPinnedAnchorKeepsTheCanvasInPlace() throws {
        var fixture = makeFixture(count: 4)
        XCTAssertTrue(fixture.pin(0))
        fixture.show(2)
        let settled = fixture.layout().frames
        fixture.state.activeColumnIndex = 0
        fixture.state.rebaseOffset(
            by: fixture.column(0).cachedWidth + fixture.gap + fixture.column(1).cachedWidth
                + fixture.gap
        )
        let offset = Double(fixture.state.viewOffset)

        _ = fixture.engine.endProjectedGesture(
            state: &fixture.state, context: fixture.context,
            currentOffset: offset, projectedOffset: offset
        )

        let frames = fixture.layout().frames
        for token in fixture.tokens.dropFirst() {
            XCTAssertEqual(
                try XCTUnwrap(frames[token]).minX,
                try XCTUnwrap(settled[token]).minX,
                accuracy: 1,
                "\(token)"
            )
        }
    }

    private func makePinnedController(
        named name: String
    ) throws -> (controller: WMController, workspaceId: WorkspaceDescriptor.ID, windows: [NiriWindow]) {
        let screen = CGRect(x: 0, y: 0, width: 1_600, height: 900)
        let controller = WindowAdmissionTestSupport.controller(prefix: "NiriPinnedCanvasAnchorTests")
        let manager = controller.workspaceManager
        manager.applyMonitorConfigurationChange([
            Monitor(
                id: .init(displayId: 1), displayId: 1, frame: screen, visibleFrame: screen,
                hasNotch: false, name: "Pinned"
            )
        ])
        let workspaceId = try XCTUnwrap(WindowAdmissionTestSupport.workspace(
            named: name, layoutType: .niri, controller: controller
        ))
        _ = manager.focusWorkspace(named: name)
        let tokens = (1 ... 4).map { WindowToken(pid: 890_722, windowId: 722_000 + $0) }
        for token in tokens {
            _ = WindowAdmissionTestSupport.track(token, in: workspaceId, controller: controller)
        }
        let engine = NiriLayoutEngine()
        controller.niriEngine = engine
        let windows = manager.withEngineMutationScope {
            tokens.map { engine.addWindow(token: $0, to: workspaceId, afterSelection: nil) }
        }
        manager.withNiriViewportState(for: workspaceId) { $0.selectedNodeId = windows[0].id }
        controller.niriLayoutHandler.pinFocusedColumn()
        return (controller, workspaceId, windows)
    }

    func testClickFocusingThePinnedColumnKeepsTheCanvasAnchor() throws {
        let (controller, workspaceId, windows) = try makePinnedController(named: "72")
        var state = controller.workspaceManager.niriViewportState(for: workspaceId)
        state.activeColumnIndex = 3
        state.selectedNodeId = windows[3].id

        controller.niriLayoutHandler.activateNode(
            windows[0], in: workspaceId, state: &state,
            options: .init(
                ensureVisible: false, layoutRefresh: false, axFocus: false, clickFocusWithoutScrolling: true
            )
        )

        XCTAssertEqual(state.selectedNodeId, windows[0].id)
        XCTAssertEqual(state.activeColumnIndex, 3)
    }

    func testClickFocusingTheFirstCanvasColumnAfterAFallbackKeepsTheDrawnCanvas() throws {
        let (controller, workspaceId, windows) = try makePinnedController(named: "73")
        XCTAssertNotNil(controller.niriEngine?.pinnedCanvasIntent(in: workspaceId))
        var state = controller.workspaceManager.niriViewportState(for: workspaceId)
        state.selectedNodeId = windows[0].id
        state.activeColumnIndex = 0
        state.jumpOffset(to: 0)

        controller.niriLayoutHandler.activateNode(
            windows[1], in: workspaceId, state: &state,
            options: .init(
                ensureVisible: false, layoutRefresh: false, axFocus: false, clickFocusWithoutScrolling: true
            )
        )

        XCTAssertEqual(state.activeColumnIndex, 1)
        XCTAssertLessThanOrEqual(state.viewOffset, 0)
        XCTAssertGreaterThan(state.viewOffset, -controller.innerGap(
            for: try XCTUnwrap(controller.workspaceManager.monitor(for: workspaceId))
        ) - 1)
    }

    func testReorderingThePinnedColumnAwayFromFirstEndsThePin() {
        var fixture = makeFixture()
        XCTAssertTrue(fixture.pin(0))
        let pinned = fixture.column(0)
        guard let root = fixture.engine.root(for: fixture.workspaceId) else { return XCTFail("missing root") }

        root.insertChild(pinned, at: 2)

        XCTAssertNil(fixture.lanes())
        XCTAssertNil(fixture.engine.states[fixture.workspaceId]?.pinnedCanvas)
        root.insertChild(pinned, at: 0)
        XCTAssertNil(fixture.engine.pinnedCanvasIntent(in: fixture.workspaceId))
    }

    func testUndoingAReorderUnderThePinnedColumnEndsThePin() {
        var fixture = makeFixture()
        let workspaceId = fixture.workspaceId
        let before = fixture.engine.layoutSnapshot(in: workspaceId, focused: nil)
        fixture.engine.root(for: workspaceId)?.insertChild(fixture.column(1), at: 0)
        if let before { fixture.engine.recordLayoutChange(in: workspaceId, since: before) }
        XCTAssertTrue(fixture.pin(1))

        XCTAssertNotNil(fixture.engine.stepLayoutHistory(.undo, in: workspaceId, focused: nil))

        XCTAssertFalse(fixture.engine.columns(in: workspaceId).first === fixture.column(1))
        XCTAssertNil(fixture.lanes())
        XCTAssertNil(fixture.engine.states[workspaceId]?.pinnedCanvas)
    }

    func testDroppingThePinnedColumnWithoutRemovingItEndsThePin() {
        var fixture = makeFixture()
        XCTAssertTrue(fixture.pin(0))
        XCTAssertTrue(fixture.engine.adjustPinnedCanvasRatio(by: 0.1, in: fixture.workspaceId))

        fixture.column(0).detach()

        XCTAssertNil(fixture.engine.pinnedCanvasIntent(in: fixture.workspaceId))
        XCTAssertNil(fixture.engine.states[fixture.workspaceId]?.pinnedCanvas)
    }

    func testClosingAColumnWhileThePinnedWindowHasFocusSettlesAgainstTheNearestCanvasColumn() throws {
        var fixture = makeFixture(count: 5)
        XCTAssertTrue(fixture.pin(0))
        fixture.show(3)
        fixture.engine.setProjectionExclusions([fixture.tokens[3]], in: fixture.workspaceId)
        fixture.state.selectedNodeId = fixture.window(0).id
        fixture.engine.removeWindow(token: fixture.tokens[4], in: fixture.workspaceId)
        fixture.state.jumpOffset(to: 400)

        XCTAssertTrue(fixture.engine.correctViewportAfterColumnRemoval(
            context: fixture.context, state: &fixture.state
        ))

        try assertInsideCanvas(fixture.tokens[2], fixture)
    }

    func testDraggingTheLeftEdgeOfAColumnBesideTheAnchorStopsAtThePinnedLane() throws {
        var fixture = makeFixture(count: 3, width: 0.2)
        XCTAssertTrue(fixture.pin(0))
        fixture.show(1)
        fixture.state.activeColumnIndex = 2
        fixture.state.rebaseOffset(by: -(fixture.column(1).cachedWidth + fixture.gap))
        let start = try XCTUnwrap(fixture.layout().frames[fixture.tokens[1]])
        let anchor = CGPoint(x: start.minX, y: start.midY)
        XCTAssertTrue(fixture.engine.interactiveResizeBegin(
            windowId: fixture.window(1).id, edges: .left, startLocation: anchor,
            in: fixture.workspaceId, orientation: .horizontal, viewOffset: fixture.state.viewOffset
        ))
        var state = fixture.state
        _ = fixture.engine.interactiveResizeUpdate(
            currentLocation: CGPoint(x: anchor.x - 400, y: anchor.y),
            monitorFrame: fixture.frame,
            gaps: LayoutGaps(horizontal: fixture.gap, vertical: fixture.gap),
            viewportState: { update in update(&state) }
        )
        fixture.state = state

        try assertInsideCanvas(fixture.tokens[1], fixture)
    }

    func testLeftEdgeResizeWithoutAPinLeavesTheViewportUntouched() throws {
        let fixture = makeFixture(count: 3)
        let frame = try XCTUnwrap(fixture.layout().frames[fixture.tokens[1]])
        let anchor = CGPoint(x: frame.minX, y: frame.midY)
        XCTAssertTrue(fixture.engine.interactiveResizeBegin(
            windowId: fixture.window(1).id, edges: .left, startLocation: anchor,
            in: fixture.workspaceId, orientation: .horizontal, viewOffset: fixture.state.viewOffset
        ))
        var viewportAccesses = 0

        _ = fixture.engine.interactiveResizeUpdate(
            currentLocation: anchor,
            monitorFrame: fixture.frame,
            gaps: LayoutGaps(horizontal: fixture.gap, vertical: fixture.gap),
            viewportState: { _ in viewportAccesses += 1 }
        )

        XCTAssertEqual(viewportAccesses, 0)
    }

    func testCarryingThePinnedColumnToAnotherWorkspaceKeepsThePinUntilTheDragEnds() throws {
        var fixture = makeFixture(count: 3)
        XCTAssertTrue(fixture.pin(0))
        XCTAssertTrue(fixture.engine.adjustPinnedCanvasRatio(by: 0.1, in: fixture.workspaceId))
        let pinned = fixture.column(0)
        XCTAssertTrue(fixture.engine.liveColumnMoveBegin(
            windowId: fixture.window(0).id, windowToken: fixture.tokens[0],
            context: fixture.context, state: &fixture.state
        ))
        let other = WorkspaceDescriptor.ID()
        fixture.engine.liveColumnMove?.workspaceId = other
        fixture.engine.ensureState(for: other).root.appendChild(pinned)

        XCTAssertNil(fixture.engine.pinnedCanvasIntent(in: fixture.workspaceId))
        XCTAssertNotNil(fixture.engine.states[fixture.workspaceId]?.pinnedCanvas)

        try XCTUnwrap(fixture.engine.root(for: fixture.workspaceId)).insertChild(pinned, at: 0)
        fixture.engine.liveColumnMove = nil
        XCTAssertEqual(fixture.engine.pinnedCanvasIntent(in: fixture.workspaceId)?.primaryRatio, 0.6)
    }

    func testPinnedCanvasCommandsStayOutOfLayoutHistory() {
        for action in [ColumnAction.togglePinnedCanvas, .pin, .unpin, .widenPinnedLane, .narrowPinnedLane] {
            XCTAssertNil(CommandHandler.layoutChangeCoverage(of: .column(action)), "\(action)")
        }
    }
}
