// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
@testable import OmniWM
import XCTest

extension NiriPinnedCanvasTests {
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
