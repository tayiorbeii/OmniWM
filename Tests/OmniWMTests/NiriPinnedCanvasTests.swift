// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
@testable import OmniWM
import OmniWMIPC
import XCTest

@MainActor
final class NiriPinnedCanvasTests: XCTestCase {
    private struct Fixture {
        let engine: NiriLayoutEngine
        let workspaceId: WorkspaceDescriptor.ID
        let frame: CGRect
        let gap: CGFloat
        let tokens: [WindowToken]
        var state: ViewportState

        var context: NiriInteractionContext {
            .init(workspaceId: workspaceId, motion: .disabled, workingFrame: frame, gaps: gap, orientation: .horizontal)
        }

        func window(_ index: Int) -> NiriWindow {
            engine.findNode(for: tokens[index], in: workspaceId)!
        }

        func column(_ index: Int) -> NiriContainer {
            engine.column(of: window(index))!
        }

        func lanes() -> NiriPinnedCanvasLanes? {
            engine.pinnedCanvasLanes(for: context)
        }

        func layout() -> LayoutResult {
            engine.calculateLayoutWithVisibility(
                state: state,
                workspaceId: workspaceId,
                monitorFrame: frame,
                screenFrame: frame,
                gaps: (gap, gap),
                scale: 2,
                orientation: .horizontal
            )
        }

        mutating func pin(_ index: Int) -> Bool {
            state.selectedNodeId = window(index).id
            return engine.pinColumn(column(index), context: context, state: &state)
        }

        mutating func show(_ index: Int) {
            state.selectedNodeId = window(index).id
            engine.ensureSelectionVisible(node: window(index), context: context, state: &state)
        }

        mutating func focus(_ direction: Direction, from index: Int) -> NiriNode? {
            engine.moveSelectionHorizontal(
                direction: direction,
                currentSelection: window(index),
                context: context,
                state: &state
            )
        }
    }

    private func makeFixture(count: Int = 4, width: CGFloat = 0.5) -> Fixture {
        let engine = NiriLayoutEngine()
        let workspaceId = WorkspaceDescriptor.ID()
        let frame = CGRect(x: 0, y: 0, width: 1_500, height: 900)
        let monitor = Monitor(
            id: Monitor.ID(displayId: 97), displayId: 97, frame: frame, visibleFrame: frame,
            hasNotch: false, name: "Pinned canvas"
        )
        engine.syncWorkspaceAssignments(
            [(workspaceId: workspaceId, monitor: monitor)],
            orientations: [monitor.id: .horizontal]
        )
        let tokens = (0 ..< count).map { WindowToken(pid: 971, windowId: $0 + 1) }
        for token in tokens {
            _ = engine.addWindow(token: token, to: workspaceId, afterSelection: nil)
        }
        for column in engine.columns(in: workspaceId) {
            column.width = .proportion(width)
        }
        let gap: CGFloat = 12
        engine.resolvePrimaryContainerSpans(in: workspaceId, workingFrame: frame, gaps: gap, orientation: .horizontal)
        let active = engine.findNode(for: tokens[0], in: workspaceId)!
        var state = ViewportState(selectedNodeId: active.id)
        state.jumpOffset(to: -gap)
        return Fixture(engine: engine, workspaceId: workspaceId, frame: frame, gap: gap, tokens: tokens, state: state)
    }

    func testGeometrySplitsTheWorkingFrameAtTheRatio() throws {
        let frame = CGRect(x: 0, y: 0, width: 1_500, height: 900)
        let geometry = try XCTUnwrap(NiriPinnedCanvasGeometry(
            workingFrame: frame, gap: 12, primaryRatio: 0.5, orientation: .horizontal, scale: 2
        ))
        XCTAssertEqual(geometry.primaryFrame, CGRect(x: 12, y: 0, width: 732, height: 900))
        XCTAssertEqual(geometry.canvasWorkingFrame, CGRect(x: 744, y: 0, width: 756, height: 900))

        let wide = try XCTUnwrap(NiriPinnedCanvasGeometry(
            workingFrame: frame, gap: 12, primaryRatio: 0.6, orientation: .horizontal, scale: 2
        ))
        XCTAssertGreaterThan(wide.primaryFrame.width, geometry.primaryFrame.width)
        XCTAssertEqual(wide.primaryFrame.maxX, wide.canvasWorkingFrame.minX)
    }

    func testGeometryRejectsPortraitVerticalAndNarrowFrames() {
        let landscape = CGRect(x: 0, y: 0, width: 1_500, height: 900)
        XCTAssertNil(NiriPinnedCanvasGeometry(
            workingFrame: landscape, gap: 12, primaryRatio: 0.5, orientation: .vertical, scale: 2
        ))
        XCTAssertNil(NiriPinnedCanvasGeometry(
            workingFrame: CGRect(x: 0, y: 0, width: 900, height: 1_500),
            gap: 12, primaryRatio: 0.5, orientation: .horizontal, scale: 2
        ))
        XCTAssertNil(NiriPinnedCanvasGeometry(
            workingFrame: CGRect(x: 0, y: 0, width: 640, height: 400),
            gap: 12, primaryRatio: 0.5, orientation: .horizontal, scale: 2
        ))
    }

    func testPinningMovesTheColumnIntoThePrimaryLaneWithoutChangingIdentity() throws {
        var fixture = makeFixture()
        let column = fixture.column(2)
        column.width = .proportion(1.0 / 3.0)
        let columnId = column.id
        let windows = column.windowNodes
        let token = fixture.tokens[2]
        let width = column.width

        XCTAssertTrue(fixture.pin(2))

        let lanes = try XCTUnwrap(fixture.lanes())
        XCTAssertTrue(lanes.primary === column)
        XCTAssertEqual(lanes.primary.id, columnId)
        XCTAssertTrue(fixture.engine.columns(in: fixture.workspaceId).first === column)
        XCTAssertEqual(column.windowNodes.map(ObjectIdentifier.init), windows.map(ObjectIdentifier.init))
        XCTAssertEqual(fixture.engine.findNode(for: token, in: fixture.workspaceId)?.id, windows[0].id)
        XCTAssertEqual(column.width, width)
        XCTAssertEqual(fixture.state.selectedNodeId, windows[0].id)
        XCTAssertFalse(lanes.canvas.contains { $0.column === column })
        XCTAssertNotEqual(fixture.state.activeColumnIndex, 0)
        XCTAssertFalse(fixture.pin(2))
    }

    func testPrimaryFrameStaysFixedWhileTheCanvasScrolls() throws {
        var fixture = makeFixture(count: 5)
        XCTAssertTrue(fixture.pin(0))
        let lanes = try XCTUnwrap(fixture.lanes())
        let primaryToken = fixture.tokens[0]
        let canvasFrame = lanes.geometry.canvasWorkingFrame

        var primaryFrames: [CGRect] = []
        var firstCanvasFrames: [CGRect] = []
        for index in [1, 4, 2, 3, 1] {
            fixture.show(index)
            let result = fixture.layout()
            let primaryFrame = try XCTUnwrap(result.frames[primaryToken])
            primaryFrames.append(primaryFrame)
            firstCanvasFrames.append(try XCTUnwrap(result.frames[fixture.tokens[1]]))
            XCTAssertNil(result.hiddenHandles[primaryToken])
            XCTAssertEqual(primaryFrame.minX, lanes.geometry.primaryFrame.minX, accuracy: 0.5)
            XCTAssertLessThanOrEqual(primaryFrame.maxX, canvasFrame.minX + 0.5)

            let shown = try XCTUnwrap(result.frames[fixture.tokens[index]])
            XCTAssertNil(result.hiddenHandles[fixture.tokens[index]], "\(index)")
            XCTAssertGreaterThanOrEqual(shown.minX, canvasFrame.minX, "\(index)")
            XCTAssertLessThanOrEqual(shown.maxX, canvasFrame.maxX + 0.5, "\(index)")

            for token in fixture.tokens.dropFirst() where result.hiddenHandles[token] == nil {
                let frame = try XCTUnwrap(result.frames[token])
                XCTAssertGreaterThanOrEqual(frame.minX, canvasFrame.minX - 0.5, "\(token)")
            }
        }
        XCTAssertEqual(Set(primaryFrames).count, 1)
        XCTAssertGreaterThan(Set(firstCanvasFrames.map(\.minX)).count, 1)
    }

    func testFocusCrossesBetweenThePrimaryLaneAndTheCanvas() throws {
        var fixture = makeFixture(count: 5)
        XCTAssertTrue(fixture.pin(0))
        fixture.show(3)
        let primaryBefore = try XCTUnwrap(fixture.layout().frames[fixture.tokens[0]])

        XCTAssertTrue(fixture.focus(.left, from: 3) === fixture.window(2))
        fixture.show(1)
        XCTAssertTrue(fixture.focus(.left, from: 1) === fixture.window(0))
        let anchorBeforePrimaryFocus = fixture.state.activeColumnIndex
        let offsetBeforePrimaryFocus = fixture.state.viewOffset
        fixture.show(0)
        XCTAssertEqual(fixture.state.activeColumnIndex, anchorBeforePrimaryFocus)
        XCTAssertEqual(fixture.state.viewOffset, offsetBeforePrimaryFocus)
        XCTAssertNil(fixture.focus(.left, from: 0))

        XCTAssertTrue(fixture.focus(.right, from: 0) === fixture.window(1))
        XCTAssertEqual(try XCTUnwrap(fixture.layout().frames[fixture.tokens[0]]), primaryBefore)
    }

    func testFocusRightFromThePrimaryReturnsToTheCanvasAnchor() {
        var fixture = makeFixture(count: 5)
        XCTAssertTrue(fixture.pin(0))
        fixture.show(3)
        let anchor = fixture.state.activeColumnIndex
        let offset = fixture.state.viewOffset
        fixture.state.selectedNodeId = fixture.window(0).id
        fixture.show(0)
        XCTAssertEqual(fixture.state.activeColumnIndex, anchor)
        XCTAssertEqual(fixture.state.viewOffset, offset)

        XCTAssertTrue(fixture.focus(.right, from: 0) === fixture.window(3))
        XCTAssertEqual(fixture.state.viewOffset, offset)
    }

    func testAPrimaryAnchoredViewportKeepsTheCanvasInPlace() throws {
        var fixture = makeFixture(count: 4)
        XCTAssertTrue(fixture.pin(0))
        fixture.show(2)
        let canvasFrames = fixture.layout().frames
        let primarySpan = fixture.column(0).cachedWidth
        fixture.state.activeColumnIndex = 0
        fixture.state.rebaseOffset(by: primarySpan + fixture.gap + fixture.column(1).cachedWidth + fixture.gap)

        let frames = fixture.layout().frames
        for token in fixture.tokens {
            XCTAssertEqual(try XCTUnwrap(frames[token]), try XCTUnwrap(canvasFrames[token]), "\(token)")
        }
    }

    func testCanvasColumnsNeverOverlapThePrimaryLane() throws {
        var fixture = makeFixture(count: 4, width: 0.4)
        XCTAssertTrue(fixture.pin(0))
        fixture.show(3)
        let lanes = try XCTUnwrap(fixture.lanes())
        let result = fixture.layout()
        for token in fixture.tokens.dropFirst() {
            let frame = try XCTUnwrap(result.frames[token])
            guard result.hiddenHandles[token] == nil else { continue }
            XCTAssertGreaterThanOrEqual(frame.minX, lanes.geometry.canvasWorkingFrame.minX - 0.5, "\(token)")
        }
    }

    func testMovingColumnsKeepsThePrimaryInPlace() {
        var fixture = makeFixture()
        XCTAssertTrue(fixture.pin(1))
        let primary = fixture.column(1)
        XCTAssertFalse(fixture.engine.moveColumn(
            primary, direction: .right, context: fixture.context, state: &fixture.state
        ))
        XCTAssertTrue(fixture.engine.moveColumnToFirst(
            fixture.column(3), context: fixture.context, state: &fixture.state
        ))
        XCTAssertTrue(fixture.engine.columns(in: fixture.workspaceId).first === primary)
        XCTAssertTrue(fixture.engine.columns(in: fixture.workspaceId)[1] === fixture.column(3))
        XCTAssertNotNil(fixture.lanes())
    }

    func testUnpinningKeepsTheColumnAndRestoresTheNormalLayout() {
        var fixture = makeFixture()
        XCTAssertTrue(fixture.pin(2))
        let column = fixture.column(2)
        XCTAssertTrue(fixture.engine.unpinCanvas(context: fixture.context, state: &fixture.state))
        XCTAssertNil(fixture.lanes())
        XCTAssertNil(fixture.engine.pinnedCanvasIntent(in: fixture.workspaceId))
        XCTAssertTrue(fixture.engine.columns(in: fixture.workspaceId).first === column)
        XCTAssertEqual(column.windowNodes.first?.token, fixture.tokens[2])
        XCTAssertFalse(fixture.engine.unpinCanvas(context: fixture.context, state: &fixture.state))
    }

    func testUnpinningRevealsTheFocusedPinnedColumn() throws {
        var fixture = makeFixture(count: 5)
        XCTAssertTrue(fixture.pin(0))
        fixture.show(4)
        fixture.state.selectedNodeId = fixture.window(0).id
        XCTAssertTrue(fixture.engine.unpinCanvas(context: fixture.context, state: &fixture.state))
        let result = fixture.layout()
        XCTAssertNil(result.hiddenHandles[fixture.tokens[0]])
        let frame = try XCTUnwrap(result.frames[fixture.tokens[0]])
        XCTAssertGreaterThanOrEqual(frame.minX, fixture.frame.minX)
        XCTAssertLessThanOrEqual(frame.maxX, fixture.frame.maxX)
    }

    func testClosingThePrimaryFallsBackToTheNormalLayout() {
        var fixture = makeFixture()
        XCTAssertTrue(fixture.pin(1))
        fixture.engine.removeWindow(token: fixture.tokens[1], in: fixture.workspaceId)
        XCTAssertNil(fixture.lanes())
        XCTAssertNil(fixture.engine.pinnedCanvasIntent(in: fixture.workspaceId))
        XCTAssertFalse(fixture.engine.adjustPinnedCanvasRatio(by: 0.05, in: fixture.workspaceId))
        let result = fixture.layout()
        XCTAssertEqual(result.frames.count, 3)
    }

    func testEmptyingTheCanvasFallsBackAndANewColumnResumesTheCanvas() {
        var fixture = makeFixture(count: 2)
        XCTAssertTrue(fixture.pin(0))
        XCTAssertNotNil(fixture.lanes())
        fixture.engine.removeWindow(token: fixture.tokens[1], in: fixture.workspaceId)
        XCTAssertNil(fixture.lanes())
        XCTAssertNotNil(fixture.engine.pinnedCanvasIntent(in: fixture.workspaceId))

        let token = WindowToken(pid: 971, windowId: 99)
        _ = fixture.engine.addWindow(token: token, to: fixture.workspaceId, afterSelection: fixture.window(0).id)
        XCTAssertNotNil(fixture.lanes())
        XCTAssertTrue(fixture.engine.columns(in: fixture.workspaceId).first === fixture.column(0))
    }

    func testPortraitContextFallsBackToTheNormalLayout() {
        var fixture = makeFixture()
        XCTAssertTrue(fixture.pin(0))
        let portrait = NiriInteractionContext(
            workspaceId: fixture.workspaceId, motion: .disabled,
            workingFrame: CGRect(x: 0, y: 0, width: 900, height: 1_500), gaps: fixture.gap, orientation: .horizontal
        )
        XCTAssertNil(fixture.engine.pinnedCanvasLanes(for: portrait))
        XCTAssertNil(fixture.engine.pinnedCanvasLanes(for: fixture.context.oriented(.vertical)))
    }

    func testAdjustingTheRatioIsClamped() throws {
        var fixture = makeFixture()
        XCTAssertTrue(fixture.pin(0))
        let initial = try XCTUnwrap(fixture.lanes()).geometry.primaryFrame.width
        XCTAssertTrue(fixture.engine.adjustPinnedCanvasRatio(by: 0.05, in: fixture.workspaceId))
        XCTAssertGreaterThan(try XCTUnwrap(fixture.lanes()).geometry.primaryFrame.width, initial)
        for _ in 0 ..< 20 {
            _ = fixture.engine.adjustPinnedCanvasRatio(by: 0.05, in: fixture.workspaceId)
        }
        XCTAssertEqual(
            fixture.engine.pinnedCanvasIntent(in: fixture.workspaceId)?.primaryRatio,
            NiriPinnedCanvasIntent.primaryRatioRange.upperBound
        )
        XCTAssertFalse(fixture.engine.adjustPinnedCanvasRatio(by: 0.05, in: fixture.workspaceId))
    }

    func testIPCCommandsPinUnpinAndResizeTheFocusedColumn() throws {
        let screen = CGRect(x: 0, y: 0, width: 1_600, height: 900)
        let controller = WindowAdmissionTestSupport.controller(prefix: "NiriPinnedCanvasTests")
        let manager = controller.workspaceManager
        manager.applyMonitorConfigurationChange([
            Monitor(
                id: .init(displayId: 1), displayId: 1, frame: screen, visibleFrame: screen,
                hasNotch: false, name: "Pinned"
            )
        ])
        let workspaceId = try XCTUnwrap(WindowAdmissionTestSupport.workspace(
            named: "71", layoutType: .niri, controller: controller
        ))
        _ = manager.focusWorkspace(named: "71")
        let tokens = (1 ... 3).map { WindowToken(pid: 890_721, windowId: 721_000 + $0) }
        for token in tokens {
            _ = WindowAdmissionTestSupport.track(token, in: workspaceId, controller: controller)
        }
        let engine = NiriLayoutEngine()
        controller.niriEngine = engine
        let windows = manager.withEngineMutationScope {
            tokens.map { engine.addWindow(token: $0, to: workspaceId, afterSelection: nil) }
        }
        manager.withNiriViewportState(for: workspaceId) { $0.selectedNodeId = windows[1].id }
        let router = IPCCommandRouter(controller: controller, sessionToken: "pinned-canvas")

        XCTAssertEqual(router.handle(IPCCommandRequest(.column(.pin))), .executed)
        let pinned = try XCTUnwrap(engine.column(of: windows[1]))
        XCTAssertEqual(engine.pinnedCanvasIntent(in: workspaceId)?.primaryColumnId, pinned.id)
        XCTAssertTrue(engine.columns(in: workspaceId).first === pinned)
        XCTAssertEqual(manager.niriViewportState(for: workspaceId).selectedNodeId, windows[1].id)

        XCTAssertEqual(router.handle(IPCCommandRequest(.column(.widenPinnedLane))), .executed)
        XCTAssertEqual(engine.pinnedCanvasIntent(in: workspaceId)?.primaryRatio, 0.55)
        XCTAssertEqual(router.handle(IPCCommandRequest(.column(.narrowPinnedLane))), .executed)
        XCTAssertEqual(engine.pinnedCanvasIntent(in: workspaceId)?.primaryRatio, 0.5)

        XCTAssertEqual(router.handle(IPCCommandRequest(.column(.togglePinnedCanvas))), .executed)
        XCTAssertNil(engine.pinnedCanvasIntent(in: workspaceId))
        XCTAssertTrue(engine.column(of: windows[1]) === pinned)

        XCTAssertEqual(router.handle(IPCCommandRequest(.column(.togglePinnedCanvas))), .executed)
        XCTAssertEqual(engine.pinnedCanvasIntent(in: workspaceId)?.primaryColumnId, pinned.id)
        XCTAssertEqual(router.handle(IPCCommandRequest(.column(.unpin))), .executed)
        XCTAssertNil(engine.pinnedCanvasIntent(in: workspaceId))
    }

    func testPinnedCanvasCommandsAreNiriActionsInTheCatalog() {
        let ids = ["togglePinnedCanvas", "pinColumn", "unpinColumn", "widenPinnedLane", "narrowPinnedLane"]
        for id in ids {
            let spec = ActionCatalog.spec(for: id)
            XCTAssertNotNil(spec, id)
            XCTAssertEqual(spec?.layoutCompatibility, .niri, id)
            XCTAssertNotNil(spec?.ipcCommandName, id)
        }
    }
}
