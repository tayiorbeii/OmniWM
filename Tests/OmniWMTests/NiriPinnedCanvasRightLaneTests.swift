// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
@testable import OmniWM
import XCTest

extension NiriPinnedCanvasTests {
    private func makeRightLaneFixture(count: Int = 4, width: CGFloat = 0.5) -> Fixture {
        let fixture = makeFixture(count: count, width: width)
        fixture.engine.pinnedWindowPolicy.laneSide = .right
        return fixture
    }

    private func assertInsideRightCanvas(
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

    func testRightLaneGeometryMirrorsTheLeftLane() throws {
        let frame = CGRect(x: 0, y: 0, width: 1_500, height: 900)
        let left = try XCTUnwrap(NiriPinnedCanvasGeometry(
            workingFrame: frame, gap: 12, primaryRatio: 0.5, orientation: .horizontal, scale: 2
        ))
        let right = try XCTUnwrap(NiriPinnedCanvasGeometry(
            workingFrame: frame, gap: 12, primaryRatio: 0.5, orientation: .horizontal, scale: 2, laneSide: .right
        ))
        XCTAssertEqual(right.primaryFrame, CGRect(x: 756, y: 0, width: 732, height: 900))
        XCTAssertEqual(right.canvasWorkingFrame, CGRect(x: 0, y: 0, width: 756, height: 900))
        XCTAssertEqual(right.primaryFrame.width, left.primaryFrame.width)
        XCTAssertEqual(right.canvasWorkingFrame.width, left.canvasWorkingFrame.width)
        XCTAssertEqual(right.laneEdge, .maximum)
        XCTAssertEqual(left.laneEdge, .minimum)

        let offset = CGRect(x: 200, y: 0, width: 1_500, height: 900)
        let shifted = try XCTUnwrap(NiriPinnedCanvasGeometry(
            workingFrame: offset, gap: 12, primaryRatio: 0.6, orientation: .horizontal, scale: 2, laneSide: .right
        ))
        XCTAssertEqual(shifted.primaryFrame.maxX, offset.maxX - 12)
        XCTAssertEqual(shifted.canvasWorkingFrame.minX, offset.minX)
        XCTAssertEqual(shifted.canvasWorkingFrame.maxX, shifted.primaryFrame.minX)
        XCTAssertNil(NiriPinnedCanvasGeometry(
            workingFrame: CGRect(x: 0, y: 0, width: 640, height: 400),
            gap: 12, primaryRatio: 0.5, orientation: .horizontal, scale: 2, laneSide: .right
        ))
    }

    func testRightLanePrimaryStaysFlushRightWhileTheCanvasScrolls() throws {
        var fixture = makeRightLaneFixture(count: 5)
        XCTAssertTrue(fixture.pin(0))
        let lanes = try XCTUnwrap(fixture.lanes())
        let canvasFrame = lanes.geometry.canvasWorkingFrame
        XCTAssertEqual(lanes.geometry.primaryFrame.maxX, fixture.frame.maxX - fixture.gap)
        XCTAssertEqual(canvasFrame.minX, fixture.frame.minX)

        var primaryFrames: [CGRect] = []
        var firstCanvasFrames: [CGRect] = []
        for index in [1, 4, 2, 3, 1] {
            fixture.show(index)
            let result = fixture.layout()
            let primaryFrame = try XCTUnwrap(result.frames[fixture.tokens[0]])
            primaryFrames.append(primaryFrame)
            firstCanvasFrames.append(try XCTUnwrap(result.frames[fixture.tokens[1]]))
            XCTAssertNil(result.hiddenHandles[fixture.tokens[0]])
            XCTAssertEqual(primaryFrame.maxX, lanes.geometry.primaryFrame.maxX, accuracy: 0.5)
            XCTAssertGreaterThanOrEqual(primaryFrame.minX, canvasFrame.maxX - 0.5)

            let shown = try XCTUnwrap(result.frames[fixture.tokens[index]])
            XCTAssertNil(result.hiddenHandles[fixture.tokens[index]], "\(index)")
            XCTAssertGreaterThanOrEqual(shown.minX, canvasFrame.minX - 0.5, "\(index)")
            XCTAssertLessThanOrEqual(shown.maxX, canvasFrame.maxX + 0.5, "\(index)")

            for token in fixture.tokens.dropFirst() where result.hiddenHandles[token] == nil {
                let frame = try XCTUnwrap(result.frames[token])
                XCTAssertLessThanOrEqual(frame.maxX, canvasFrame.maxX + 0.5, "\(token) showing \(index)")
            }
        }
        XCTAssertEqual(Set(primaryFrames).count, 1)
        XCTAssertGreaterThan(Set(firstCanvasFrames.map(\.minX)).count, 1)
    }

    func testRightLaneParksCanvasColumnsThatWouldCoverItOffTheRightEdge() throws {
        var fixture = makeRightLaneFixture(count: 4, width: 0.4)
        XCTAssertTrue(fixture.pin(0))
        fixture.show(1)
        let lanes = try XCTUnwrap(fixture.lanes())
        let result = fixture.layout()

        XCTAssertNil(result.hiddenHandles[fixture.tokens[1]])
        XCTAssertEqual(result.hiddenHandles[fixture.tokens[2]], AxisHideEdge.maximum.encodedHideSide)
        for token in fixture.tokens.dropFirst() {
            let frame = try XCTUnwrap(result.frames[token])
            if result.hiddenHandles[token] == nil {
                XCTAssertLessThanOrEqual(frame.maxX, lanes.geometry.canvasWorkingFrame.maxX + 0.5, "\(token)")
            } else {
                XCTAssertFalse(frame.intersects(lanes.geometry.primaryFrame.insetBy(dx: 1, dy: 1)), "\(token)")
            }
        }
    }

    func testRightLaneFocusCrossesBetweenTheCanvasEndAndThePrimary() throws {
        var fixture = makeRightLaneFixture(count: 5)
        XCTAssertTrue(fixture.pin(0))
        fixture.show(1)
        let primaryBefore = try XCTUnwrap(fixture.layout().frames[fixture.tokens[0]])

        XCTAssertNil(fixture.focus(.left, from: 1))
        XCTAssertTrue(fixture.focus(.right, from: 1) === fixture.window(2))
        fixture.show(4)
        XCTAssertTrue(fixture.focus(.right, from: 4) === fixture.window(0))
        let anchorBeforePrimaryFocus = fixture.state.activeColumnIndex
        let offsetBeforePrimaryFocus = fixture.state.viewOffset
        fixture.show(0)
        XCTAssertEqual(fixture.state.activeColumnIndex, anchorBeforePrimaryFocus)
        XCTAssertEqual(fixture.state.viewOffset, offsetBeforePrimaryFocus)
        XCTAssertNil(fixture.focus(.right, from: 0))

        XCTAssertTrue(fixture.focus(.left, from: 0) === fixture.window(4))
        XCTAssertEqual(try XCTUnwrap(fixture.layout().frames[fixture.tokens[0]]), primaryBefore)
    }

    func testRightLaneFocusLeftFromThePrimaryReturnsToTheCanvasAnchor() {
        var fixture = makeRightLaneFixture(count: 5)
        XCTAssertTrue(fixture.pin(0))
        fixture.show(2)
        let anchor = fixture.state.activeColumnIndex
        let offset = fixture.state.viewOffset
        fixture.show(0)
        XCTAssertEqual(fixture.state.activeColumnIndex, anchor)
        XCTAssertEqual(fixture.state.viewOffset, offset)

        XCTAssertTrue(fixture.focus(.left, from: 0) === fixture.window(2))
        XCTAssertEqual(fixture.state.viewOffset, offset)
    }

    func testRightLaneWidensAndNarrowsTowardTheCanvas() throws {
        var fixture = makeRightLaneFixture()
        XCTAssertTrue(fixture.pin(0))
        let initial = try XCTUnwrap(fixture.lanes()).geometry

        XCTAssertTrue(fixture.engine.adjustPinnedCanvasRatio(by: 0.05, in: fixture.workspaceId))
        let wide = try XCTUnwrap(fixture.lanes()).geometry
        XCTAssertGreaterThan(wide.primaryFrame.width, initial.primaryFrame.width)
        XCTAssertEqual(wide.primaryFrame.maxX, initial.primaryFrame.maxX)
        XCTAssertLessThan(wide.canvasWorkingFrame.maxX, initial.canvasWorkingFrame.maxX)
        XCTAssertEqual(wide.canvasWorkingFrame.maxX, wide.primaryFrame.minX)

        XCTAssertTrue(fixture.engine.adjustPinnedCanvasRatio(by: -0.1, in: fixture.workspaceId))
        let narrow = try XCTUnwrap(fixture.lanes()).geometry
        XCTAssertLessThan(narrow.primaryFrame.width, initial.primaryFrame.width)
        XCTAssertEqual(narrow.primaryFrame.maxX, initial.primaryFrame.maxX)
        let primary = try XCTUnwrap(fixture.layout().frames[fixture.tokens[0]])
        XCTAssertEqual(primary.minX, narrow.primaryFrame.minX, accuracy: 0.5)
        XCTAssertEqual(primary.width, narrow.primaryFrame.width, accuracy: 0.5)
    }

    func testRightLaneAPrimaryAnchoredViewportKeepsTheCanvasInPlace() throws {
        var fixture = makeRightLaneFixture(count: 4)
        XCTAssertTrue(fixture.pin(0))
        fixture.show(2)
        let canvasFrames = fixture.layout().frames
        fixture.state.activeColumnIndex = 0
        fixture.state.rebaseOffset(
            by: fixture.column(0).cachedWidth + fixture.gap + fixture.column(1).cachedWidth + fixture.gap
        )

        let frames = fixture.layout().frames
        for token in fixture.tokens {
            XCTAssertEqual(try XCTUnwrap(frames[token]), try XCTUnwrap(canvasFrames[token]), "\(token)")
        }
    }

    func testRightLaneSettlingTheViewportKeepsTheLastCanvasColumnInsideTheCanvas() throws {
        var fixture = makeRightLaneFixture(count: 4)
        XCTAssertTrue(fixture.pin(0))
        fixture.show(3)

        _ = fixture.engine.correctViewportAfterColumnRemoval(context: fixture.context, state: &fixture.state)

        try assertInsideRightCanvas(fixture.tokens[3], fixture)
    }

    func testRightLaneDraggingACanvasColumnsRightEdgeStopsAtThePinnedLane() throws {
        for anchoredAfter in [false, true] {
            var fixture = makeRightLaneFixture(count: 3, width: 0.2)
            XCTAssertTrue(fixture.pin(0))
            fixture.show(1)
            if anchoredAfter {
                fixture.state.activeColumnIndex = 2
                fixture.state.rebaseOffset(by: -(fixture.column(1).cachedWidth + fixture.gap))
            }
            let start = try XCTUnwrap(fixture.layout().frames[fixture.tokens[1]])
            let anchor = CGPoint(x: start.maxX, y: start.midY)
            XCTAssertTrue(fixture.engine.interactiveResizeBegin(
                windowId: fixture.window(1).id, edges: .right, startLocation: anchor,
                in: fixture.workspaceId, orientation: .horizontal, viewOffset: fixture.state.viewOffset
            ))
            var state = fixture.state
            _ = fixture.engine.interactiveResizeUpdate(
                currentLocation: CGPoint(x: anchor.x + (anchoredAfter ? 100 : 900), y: anchor.y),
                monitorFrame: fixture.frame,
                gaps: LayoutGaps(horizontal: fixture.gap, vertical: fixture.gap),
                viewportState: { update in update(&state) }
            )
            fixture.state = state

            XCTAssertGreaterThan(fixture.column(1).cachedWidth, start.width, "\(anchoredAfter)")
            if anchoredAfter {
                let lanes = try XCTUnwrap(fixture.lanes())
                let frame = try XCTUnwrap(fixture.layout().frames[fixture.tokens[1]])
                XCTAssertEqual(frame.maxX, start.maxX, accuracy: 1)
                XCTAssertLessThanOrEqual(frame.maxX, lanes.geometry.canvasWorkingFrame.maxX + 0.5)
            } else {
                try assertInsideRightCanvas(fixture.tokens[1], fixture)
            }
        }
    }

    func testRightLaneExpellingFromThePinnedColumnLandsBesideTheLane() throws {
        var fixture = makeRightLaneFixture()
        let pinned = fixture.column(0)
        XCTAssertTrue(fixture.engine.consumeWindow(
            fixture.window(1), into: pinned, enteringFrom: .right, context: fixture.context, state: &fixture.state
        ))
        XCTAssertTrue(fixture.pin(0))

        XCTAssertTrue(fixture.engine.expelWindow(
            fixture.window(1), to: .left, context: fixture.context, state: &fixture.state
        ))

        let columns = fixture.engine.columns(in: fixture.workspaceId)
        XCTAssertTrue(columns.first === pinned)
        XCTAssertTrue(columns.last === fixture.column(1))
        XCTAssertTrue(try XCTUnwrap(fixture.lanes()).primary === pinned)
    }

    func testSwitchingTheLaneSideMovesThePinnedLaneOnTheNextLayout() throws {
        var fixture = makeFixture(count: 3)
        XCTAssertTrue(fixture.pin(0))
        let leftFrame = try XCTUnwrap(fixture.layout().frames[fixture.tokens[0]])
        XCTAssertEqual(leftFrame.minX, fixture.frame.minX + fixture.gap, accuracy: 0.5)

        fixture.engine.pinnedWindowPolicy.laneSide = .right

        let rightFrame = try XCTUnwrap(fixture.layout().frames[fixture.tokens[0]])
        XCTAssertEqual(rightFrame.maxX, fixture.frame.maxX - fixture.gap, accuracy: 0.5)
        XCTAssertEqual(rightFrame.width, leftFrame.width, accuracy: 0.5)
        try assertInsideRightCanvas(fixture.tokens[1], fixture)
    }

    func testRightLaneUnpinningRestoresTheNormalLayout() throws {
        var fixture = makeRightLaneFixture(count: 4)
        let unpinnedFrames = fixture.layout().frames
        XCTAssertTrue(fixture.pin(0))
        fixture.show(3)
        fixture.state.selectedNodeId = fixture.window(0).id

        XCTAssertTrue(fixture.engine.unpinCanvas(context: fixture.context, state: &fixture.state))

        XCTAssertNil(fixture.lanes())
        XCTAssertNil(fixture.engine.pinnedCanvasIntent(in: fixture.workspaceId))
        XCTAssertTrue(fixture.engine.columns(in: fixture.workspaceId).first === fixture.column(0))
        let result = fixture.layout()
        XCTAssertNil(result.hiddenHandles[fixture.tokens[0]])
        let frame = try XCTUnwrap(result.frames[fixture.tokens[0]])
        XCTAssertEqual(frame.width, try XCTUnwrap(unpinnedFrames[fixture.tokens[0]]).width, accuracy: 0.5)
        XCTAssertGreaterThanOrEqual(frame.minX, fixture.frame.minX)
        XCTAssertLessThanOrEqual(frame.maxX, fixture.frame.maxX)
    }
}
