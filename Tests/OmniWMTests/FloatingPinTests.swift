// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import ApplicationServices
import CoreGraphics
import Foundation
@testable import OmniWM
import OmniWMAutomation
import OmniWMIPC
import XCTest

@MainActor
final class FloatingPinTests: XCTestCase {
    private final class Recorder {
        var raisedPids: [pid_t] = []
        var activatedPids: [pid_t] = []
        var focusedTokens: [WindowToken] = []
        var pinnedFloatIsAbove: Bool?
        var overlapQueries: [(UInt32, Set<UInt32>)] = []
    }

    @MainActor
    private struct Fixture {
        let controller: WMController
        let monitor: Monitor
        let workspace1: WorkspaceDescriptor.ID
        let workspace2: WorkspaceDescriptor.ID
        let workspace3: WorkspaceDescriptor.ID
        let recorder: Recorder

        var manager: WorkspaceManager {
            controller.workspaceManager
        }

        var engine: NiriLayoutEngine {
            controller.niriEngine!
        }
    }

    private let floatPid: pid_t = 894_001
    private let tilePid: pid_t = 894_002
    private var nextWindowId = 894_100

    func testToggleOnAndOffForAFloatingFocus() throws {
        let fixture = try makeFixture()
        let floating = addWindow(pid: floatPid, to: fixture.workspace1, mode: .floating, fixture)
        XCTAssertTrue(fixture.manager.setManagedFocus(floating, in: fixture.workspace1))

        XCTAssertEqual(fixture.controller.toggleFocusedWindowPinned(), .executed)
        XCTAssertTrue(fixture.controller.pinnedFloats.contains(floating))
        XCTAssertNil(fixture.engine.pinnedCanvasIntent(in: fixture.workspace1))

        XCTAssertEqual(fixture.controller.toggleFocusedWindowPinned(), .executed)
        XCTAssertFalse(fixture.controller.pinnedFloats.contains(floating))
    }

    func testPinnedFloatFollowsSwitchAndIsNotHidden() throws {
        let fixture = try makeFixture()
        let pinned = addWindow(pid: floatPid, to: fixture.workspace1, mode: .floating, fixture)
        let resident = addWindow(pid: tilePid, to: fixture.workspace2, fixture)
        let frame = CGRect(x: 200, y: 150, width: 400, height: 300)
        fixture.manager.updateFloatingGeometry(frame: frame, for: pinned, referenceMonitor: fixture.monitor)
        fixture.controller.toggleFloatingPin(pinned)
        fixture.controller.layoutRefreshController.resetState()

        try LayoutRefreshTestSupport.withBlocked(
            fixture.controller, in: fixture.workspace1, reason: .workspaceTransition
        ) {
            XCTAssertTrue(fixture.controller.workspaceNavigationHandler.switchWorkspace(rawWorkspaceID: "2"))
            let refresh = fixture.controller.layoutRefreshController
            let pending = try XCTUnwrap(refresh.layoutState.pendingRefresh)
            var plan = refresh.buildRelayoutEffectPlan(
                useScrollAnimationPath: false,
                recoverFocus: false,
                affectedWorkspaceIds: pending.affectedWorkspaceIds
            )
            plan.postLayoutActions = pending.postLayoutActions
            refresh.applyEffectPlan(plan, controller: fixture.controller)
        }

        XCTAssertEqual(fixture.manager.workspace(for: pinned), fixture.workspace2)
        XCTAssertNil(fixture.manager.hiddenState(for: pinned))
        XCTAssertEqual(fixture.manager.floatingState(for: pinned)?.lastFrame, frame)
        XCTAssertTrue(fixture.controller.pinnedFloats.contains(pinned))
        XCTAssertFalse(fixture.recorder.focusedTokens.contains(pinned))
        XCTAssertNotNil(fixture.manager.entry(for: resident))
    }

    func testFollowSettingOffKeepsThePinnedFloatHome() throws {
        let fixture = try makeFixture()
        let pinned = addWindow(pid: floatPid, to: fixture.workspace1, mode: .floating, fixture)
        fixture.controller.toggleFloatingPin(pinned)
        fixture.controller.settings.workspaces.floatingPinnedFollowsWorkspaces = false
        XCTAssertTrue(fixture.manager.setActiveWorkspace(fixture.workspace2, on: fixture.monitor.id))
        let seq = fixture.manager.worldSeq

        fixture.controller.rehomeStickyPins(activeWorkspaceIds: [fixture.workspace2])

        XCTAssertEqual(fixture.manager.workspace(for: pinned), fixture.workspace1)
        XCTAssertEqual(fixture.manager.worldSeq, seq)
    }

    func testUnpinnedFloatDoesNotFollow() throws {
        let fixture = try makeFixture()
        let floating = addWindow(pid: floatPid, to: fixture.workspace1, mode: .floating, fixture)
        XCTAssertTrue(fixture.manager.setActiveWorkspace(fixture.workspace2, on: fixture.monitor.id))

        fixture.controller.rehomeStickyPins(activeWorkspaceIds: [fixture.workspace2])

        XCTAssertEqual(fixture.manager.workspace(for: floating), fixture.workspace1)
    }

    func testPinnedFloatSentToAnInactiveWorkspaceStaysThere() throws {
        let fixture = try makeFixture()
        _ = addWindow(pid: tilePid, to: fixture.workspace1, fixture)
        let pinned = addWindow(pid: floatPid, to: fixture.workspace1, mode: .floating, fixture)
        fixture.controller.toggleFloatingPin(pinned)
        relayout(fixture.workspace1, fixture)
        XCTAssertTrue(fixture.manager.setManagedFocus(pinned, in: fixture.workspace1, onMonitor: fixture.monitor.id))

        XCTAssertEqual(
            fixture.controller.workspaceNavigationHandler.moveFocusedWindow(toRawWorkspaceID: "2"),
            .executed
        )
        relayout(fixture.workspace1, fixture)

        XCTAssertEqual(fixture.manager.workspace(for: pinned), fixture.workspace2)
        XCTAssertTrue(fixture.controller.pinnedFloats.contains(pinned))

        XCTAssertTrue(fixture.manager.setActiveWorkspace(fixture.workspace3, on: fixture.monitor.id))
        relayout(fixture.workspace3, fixture)

        XCTAssertEqual(fixture.manager.workspace(for: pinned), fixture.workspace2)
    }

    func testIdentityRebindKeepsTheFloatPin() throws {
        let fixture = try makeFixture()
        let pinned = addWindow(pid: floatPid, to: fixture.workspace1, mode: .floating, fixture)
        fixture.controller.toggleFloatingPin(pinned)
        let replacement = WindowToken(pid: floatPid, windowId: pinned.windowId + 1_000)

        let rebound = fixture.controller.axEventHandler.commitManagedWindowIdentityRebind(
            from: pinned,
            to: replacement,
            axRef: AXWindowRef(element: AXUIElementCreateApplication(floatPid), windowId: replacement.windowId),
            managedReplacementMetadata: nil
        )

        XCTAssertEqual(rebound?.token, replacement)
        XCTAssertTrue(fixture.controller.pinnedFloats.contains(replacement))
        XCTAssertFalse(fixture.controller.pinnedFloats.contains(pinned))
    }

    func testRekeyMovesAPendingTiledHandoff() {
        let pins = PinnedFloatingWindows()
        let old = WindowToken(pid: floatPid, windowId: 1)
        let new = WindowToken(pid: floatPid, windowId: 2)
        pins.queueTiledHandoff(old)

        pins.rekey(from: old, to: new)

        XCTAssertEqual(pins.pendingTiledHandoffs, [new])
        XCTAssertTrue(pins.isEmpty)
    }

    func testUnfloatHandsOffToTheTiledTraveler() throws {
        let fixture = try makeFixture()
        let tile = addWindow(pid: tilePid, to: fixture.workspace1, fixture)
        let pinned = addWindow(pid: floatPid, to: fixture.workspace1, mode: .floating, fixture)
        fixture.controller.toggleFloatingPin(pinned)

        XCTAssertTrue(fixture.controller.transitionWindowMode(
            for: pinned, to: .tiling, observedFrame: CGRect(x: 200, y: 150, width: 400, height: 300)
        ))
        XCTAssertFalse(fixture.controller.pinnedFloats.contains(pinned))
        XCTAssertTrue(fixture.controller.pinnedFloats.pendingTiledHandoffs.contains(pinned))

        relayout(fixture.workspace1, fixture)

        XCTAssertTrue(fixture.controller.pinnedFloats.pendingTiledHandoffs.isEmpty)
        XCTAssertEqual(fixture.engine.pinnedTraveler(in: fixture.workspace1)?.token, pinned)
        XCTAssertNotNil(fixture.engine.findNode(for: tile, in: fixture.workspace1))
    }

    func testUnfloatOnDwindleDoesNotHandOff() throws {
        let fixture = try makeFixture()
        fixture.controller.settings.workspaces.configurations[0].layoutType = .dwindle
        fixture.manager.applySettings()
        let pinned = addWindow(pid: floatPid, to: fixture.workspace1, mode: .floating, fixture)
        fixture.controller.toggleFloatingPin(pinned)
        XCTAssertNotEqual(fixture.manager.activeLayoutKind(for: fixture.workspace1), .niri)

        XCTAssertTrue(fixture.controller.transitionWindowMode(
            for: pinned, to: .tiling, observedFrame: CGRect(x: 200, y: 150, width: 400, height: 300)
        ))

        XCTAssertFalse(fixture.controller.pinnedFloats.contains(pinned))
        XCTAssertTrue(fixture.controller.pinnedFloats.pendingTiledHandoffs.isEmpty)
    }

    func testClosingThePinnedFloatRemovesThePin() throws {
        let fixture = try makeFixture()
        let pinned = addWindow(pid: floatPid, to: fixture.workspace1, mode: .floating, fixture)
        fixture.controller.toggleFloatingPin(pinned)

        fixture.controller.axEventHandler.handleRemoved(token: pinned)

        XCTAssertNil(fixture.manager.entry(for: pinned))
        XCTAssertFalse(fixture.controller.pinnedFloats.contains(pinned))
        XCTAssertTrue(fixture.controller.pinnedFloats.isEmpty)
    }

    func testRaiseFollowsAnotherAppActivationWithoutFocusingThePin() throws {
        let fixture = try makeFixture()
        let pinned = addWindow(pid: floatPid, to: fixture.workspace1, mode: .floating, fixture)
        let tile = addWindow(pid: tilePid, to: fixture.workspace1, fixture)
        fixture.controller.toggleFloatingPin(pinned)
        XCTAssertTrue(fixture.manager.setManagedFocus(tile, in: fixture.workspace1))
        fixture.controller.hasStartedServices = true
        defer { fixture.controller.hasStartedServices = false }

        _ = fixture.controller.axEventHandler.handleAppActivation(pid: tilePid)
        XCTAssertTrue(fixture.controller.pinnedFloats.hasScheduledRaise)
        fixture.controller.flushPinnedFloatRaise()

        XCTAssertEqual(fixture.recorder.raisedPids, [floatPid])
        XCTAssertFalse(fixture.recorder.activatedPids.contains(floatPid))
        XCTAssertFalse(fixture.recorder.focusedTokens.contains(pinned))
        XCTAssertNotEqual(fixture.manager.nativeManagedFocusToken, pinned)
    }

    func testNoRaiseWhileTheLockScreenIsActive() throws {
        let fixture = try makeFixture()
        let pinned = addWindow(pid: floatPid, to: fixture.workspace1, mode: .floating, fixture)
        fixture.controller.toggleFloatingPin(pinned)
        fixture.controller.isLockScreenActive = true
        defer { fixture.controller.isLockScreenActive = false }

        fixture.controller.schedulePinnedFloatRaise(excludingPid: tilePid)
        fixture.controller.flushPinnedFloatRaise()

        XCTAssertTrue(fixture.recorder.raisedPids.isEmpty)
    }

    func testOwnAppActivationDoesNotRaiseThePin() throws {
        let fixture = try makeFixture()
        let pinned = addWindow(pid: floatPid, to: fixture.workspace1, mode: .floating, fixture)
        fixture.controller.toggleFloatingPin(pinned)

        fixture.controller.schedulePinnedFloatRaise(excludingPid: floatPid)
        fixture.controller.flushPinnedFloatRaise()

        XCTAssertTrue(fixture.recorder.raisedPids.isEmpty)
    }

    func testRapidActivationsCoalesceIntoOneRaise() throws {
        let fixture = try makeFixture()
        let pinned = addWindow(pid: floatPid, to: fixture.workspace1, mode: .floating, fixture)
        fixture.controller.toggleFloatingPin(pinned)

        fixture.controller.schedulePinnedFloatRaise(excludingPid: floatPid)
        fixture.controller.schedulePinnedFloatRaise(excludingPid: tilePid)
        fixture.controller.schedulePinnedFloatRaise(excludingPid: tilePid)
        fixture.controller.flushPinnedFloatRaise()
        fixture.controller.flushPinnedFloatRaise()

        XCTAssertEqual(fixture.recorder.raisedPids, [floatPid])
    }

    func testScheduledRaiseRunsOnTheNextRunLoopTurn() async throws {
        let fixture = try makeFixture()
        let pinned = addWindow(pid: floatPid, to: fixture.workspace1, mode: .floating, fixture)
        fixture.controller.toggleFloatingPin(pinned)

        fixture.controller.schedulePinnedFloatRaise(excludingPid: tilePid)
        XCTAssertTrue(fixture.recorder.raisedPids.isEmpty)
        let drained = expectation(description: "main queue drained")
        DispatchQueue.main.async { drained.fulfill() }
        await fulfillment(of: [drained], timeout: failureBound)

        XCTAssertEqual(fixture.recorder.raisedPids, [floatPid])
    }

    func testKeepRaisedOffSkipsTheRaise() throws {
        let fixture = try makeFixture()
        let pinned = addWindow(pid: floatPid, to: fixture.workspace1, mode: .floating, fixture)
        fixture.controller.toggleFloatingPin(pinned)
        fixture.controller.settings.workspaces.floatingPinnedKeepRaised = false

        fixture.controller.schedulePinnedFloatRaise(excludingPid: tilePid)
        fixture.controller.flushPinnedFloatRaise()

        XCTAssertTrue(fixture.recorder.raisedPids.isEmpty)
        XCTAssertFalse(fixture.controller.pinnedFloats.hasScheduledRaise)
    }

    func testPinnedFloatOnAnInactiveWorkspaceIsNotRaised() throws {
        let fixture = try makeFixture()
        let pinned = addWindow(pid: floatPid, to: fixture.workspace2, mode: .floating, fixture)
        fixture.controller.toggleFloatingPin(pinned)

        fixture.controller.schedulePinnedFloatRaise(excludingPid: tilePid)
        fixture.controller.flushPinnedFloatRaise()

        XCTAssertTrue(fixture.recorder.raisedPids.isEmpty)
    }

    func testFocusingATileUnderAPinnedFloatChecksTheLiveStackingOrder() throws {
        let fixture = try makeFixture()
        let tile = addWindow(pid: tilePid, to: fixture.workspace1, fixture)
        let pinned = addWindow(pid: floatPid, to: fixture.workspace1, mode: .floating, fixture)
        fixture.controller.toggleFloatingPin(pinned)
        let tileEntry = try XCTUnwrap(fixture.manager.entry(for: tile))

        fixture.recorder.pinnedFloatIsAbove = true
        XCTAssertFalse(fixture.controller.shouldRaiseManagedFocus(.primaryNavigation, entry: tileEntry))
        XCTAssertEqual(fixture.recorder.overlapQueries.last?.0, UInt32(tile.windowId))
        XCTAssertEqual(fixture.recorder.overlapQueries.last?.1.contains(UInt32(pinned.windowId)), true)

        fixture.recorder.pinnedFloatIsAbove = false
        XCTAssertTrue(fixture.controller.shouldRaiseManagedFocus(.primaryNavigation, entry: tileEntry))
    }

    func testActionDispatchPinsAFloatingFocusAsAFloat() throws {
        let fixture = try makeFixture()
        _ = addWindow(pid: tilePid, to: fixture.workspace1, fixture)
        let floating = addWindow(pid: floatPid, to: fixture.workspace1, mode: .floating, fixture)
        XCTAssertTrue(fixture.manager.setManagedFocus(floating, in: fixture.workspace1))

        XCTAssertEqual(fixture.controller.toggleFocusedWindowPinned(), .executed)

        XCTAssertTrue(fixture.controller.pinnedFloats.contains(floating))
        XCTAssertNil(fixture.engine.pinnedCanvasIntent(in: fixture.workspace1))
    }

    func testActionDispatchPinsATiledFocusAsTheColumnTraveler() throws {
        let fixture = try makeFixture()
        _ = addWindow(pid: tilePid, to: fixture.workspace1, fixture)
        let tile = addWindow(pid: tilePid, to: fixture.workspace1, fixture)
        try select(tile, in: fixture.workspace1, fixture)

        XCTAssertEqual(fixture.controller.toggleFocusedWindowPinned(), .executed)
        XCTAssertEqual(fixture.engine.pinnedTraveler(in: fixture.workspace1)?.token, tile)
        XCTAssertTrue(fixture.controller.pinnedFloats.isEmpty)

        XCTAssertEqual(fixture.controller.toggleFocusedWindowPinned(), .executed)
        XCTAssertNil(fixture.engine.pinnedCanvasIntent(in: fixture.workspace1))
    }

    func testIPCCommandAndHotkeyActionRouteToTheToggle() throws {
        let fixture = try makeFixture()
        let floating = addWindow(pid: floatPid, to: fixture.workspace1, mode: .floating, fixture)
        XCTAssertTrue(fixture.manager.setManagedFocus(floating, in: fixture.workspace1))
        let router = IPCCommandRouter(controller: fixture.controller, sessionToken: "floating-pin")

        XCTAssertEqual(router.handle(IPCCommandRequest(.windowState(.togglePinned))), .executed)
        XCTAssertTrue(fixture.controller.pinnedFloats.contains(floating))
        XCTAssertEqual(router.handle(IPCCommandRequest(.windowState(.togglePinned))), .executed)
        XCTAssertFalse(fixture.controller.pinnedFloats.contains(floating))
        XCTAssertEqual(HotkeyBindingRegistry.command(for: "toggleFocusedWindowPinned"), .windowState(.togglePinned))
    }

    func testActionWithoutAFocusedWindowIsNotFound() throws {
        let fixture = try makeFixture()
        XCTAssertEqual(fixture.controller.toggleFocusedWindowPinned(), .notFound)
    }

    func testRemovingWorkspaceClearsPinnedAndSuspendedCanvasFlags() throws {
        let fixture = try makeFixture()
        let first = addWindow(pid: tilePid, to: fixture.workspace1, fixture)
        _ = addWindow(pid: tilePid, to: fixture.workspace1, fixture)
        let second = addWindow(pid: tilePid, to: fixture.workspace2, fixture)
        _ = addWindow(pid: tilePid, to: fixture.workspace3, fixture)

        let firstNode = try XCTUnwrap(fixture.engine.findNode(for: first, in: fixture.workspace1))
        let firstColumn = try XCTUnwrap(fixture.engine.column(of: firstNode))
        let secondNode = try XCTUnwrap(fixture.engine.findNode(for: second, in: fixture.workspace2))
        let secondColumn = try XCTUnwrap(fixture.engine.column(of: secondNode))

        fixture.manager.withEngineMutationScope {
            let state1 = fixture.engine.ensureState(for: fixture.workspace1)
            state1.pinnedCanvas = NiriPinnedCanvasIntent(primaryColumnId: firstColumn.id)
            fixture.engine.hasPinnedCanvases = true

            let state2 = fixture.engine.ensureState(for: fixture.workspace2)
            state2.suspendedPinnedCanvas = NiriPinnedCanvasIntent(primaryColumnId: secondColumn.id)
            fixture.engine.hasSuspendedPinnedCanvases = true

            fixture.engine.removeWorkspaceState(fixture.workspace1)
            XCTAssertFalse(fixture.engine.hasPinnedCanvases)
            XCTAssertTrue(fixture.engine.hasSuspendedPinnedCanvases)

            fixture.engine.removeWorkspaceState(fixture.workspace2)
            XCTAssertFalse(fixture.engine.hasPinnedCanvases)
            XCTAssertFalse(fixture.engine.hasSuspendedPinnedCanvases)
            XCTAssertNotNil(fixture.engine.states[fixture.workspace3])
        }
    }

    private func makeFixture() throws -> Fixture {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("FloatingPinTests-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let settings = SettingsStore(
            persistence: SettingsFilePersistence(
                directory: root.appendingPathComponent("config", isDirectory: true),
                startWatching: false,
                deferSaves: false
            ),
            runtimeState: RuntimeStateStore(
                directory: root.appendingPathComponent("state", isDirectory: true),
                deferSaves: false
            ),
            autosaveEnabled: false
        )
        settings.animationsEnabled = false
        settings.focus.followsWindowToMonitor = false
        settings.workspaces.defaultLayoutType = .niri
        let frame = CGRect(x: 0, y: 0, width: 1_600, height: 900)
        let monitor = Monitor(
            id: .init(displayId: 894_000),
            displayId: 894_000,
            frame: frame,
            visibleFrame: frame,
            hasNotch: false,
            name: "Floating pin"
        )
        settings.workspaces.configurations = ["1", "2", "3"].map { name in
            WorkspaceConfiguration(
                name: name,
                monitorAssignment: .specificDisplay(OutputId(from: monitor)),
                layoutType: .niri
            )
        }
        let recorder = Recorder()
        let controller = WMController(
            settings: settings,
            windowFocusOperations: WindowFocusOperations(
                activateApp: { recorder.activatedPids.append($0) },
                focusSpecificWindow: { pid, windowId, _ in
                    recorder.focusedTokens.append(WindowToken(pid: pid, windowId: Int(windowId)))
                },
                raiseWindow: { element in
                    var pid: pid_t = 0
                    AXUIElementGetPid(element, &pid)
                    recorder.raisedPids.append(pid)
                },
                hasOverlappingWindowsAbove: { windowId, candidates, _ in
                    recorder.overlapQueries.append((windowId, candidates))
                    return recorder.pinnedFloatIsAbove
                }
            )
        )
        controller.layoutRefreshController.fastFrameProvider = { _, _ in
            CGRect(x: 100, y: 100, width: 600, height: 500)
        }
        controller.workspaceManager.applyMonitorConfigurationChange([monitor])
        controller.workspaceManager.applySettings()
        let engine = NiriLayoutEngine()
        engine.animationClock = controller.animationClock
        controller.niriEngine = engine
        controller.niriLayoutHandler.syncMonitorsToNiriEngine()

        let workspace1 = try XCTUnwrap(controller.workspaceManager.workspaceId(for: "1", createIfMissing: false))
        let workspace2 = try XCTUnwrap(controller.workspaceManager.workspaceId(for: "2", createIfMissing: false))
        let workspace3 = try XCTUnwrap(controller.workspaceManager.workspaceId(for: "3", createIfMissing: false))
        XCTAssertTrue(controller.workspaceManager.setActiveWorkspace(workspace1, on: monitor.id))
        controller.layoutRefreshController.resetState()
        addTeardownBlock { @MainActor in controller.layoutRefreshController.resetState() }
        return Fixture(
            controller: controller,
            monitor: monitor,
            workspace1: workspace1,
            workspace2: workspace2,
            workspace3: workspace3,
            recorder: recorder
        )
    }

    private func addWindow(
        pid: pid_t,
        to workspaceId: WorkspaceDescriptor.ID,
        mode: TrackedWindowMode = .tiling,
        _ fixture: Fixture
    ) -> WindowToken {
        nextWindowId += 1
        let windowId = nextWindowId
        let token = fixture.manager.addWindow(
            AXWindowRef(element: AXUIElementCreateApplication(pid), windowId: windowId),
            pid: pid,
            windowId: windowId,
            to: workspaceId,
            mode: mode
        )
        if mode == .tiling {
            fixture.manager.withEngineMutationScope(in: workspaceId) {
                _ = fixture.engine.addWindow(token: token, to: workspaceId, afterSelection: nil)
            }
        }
        return token
    }

    private func select(_ token: WindowToken, in workspaceId: WorkspaceDescriptor.ID, _ fixture: Fixture) throws {
        let node = try XCTUnwrap(fixture.engine.findNode(for: token, in: workspaceId))
        fixture.manager.withEngineMutationScope(in: workspaceId) {
            fixture.engine.activateWindow(node.id, in: workspaceId)
        }
        _ = fixture.manager.commitWorkspaceSelection(
            nodeId: node.id, focusedToken: token, in: workspaceId, onMonitor: fixture.monitor.id
        )
        _ = fixture.manager.setManagedFocus(token, in: workspaceId, onMonitor: fixture.monitor.id)
    }

    private func relayout(_ workspaceId: WorkspaceDescriptor.ID, _ fixture: Fixture) {
        let refresh = fixture.controller.layoutRefreshController
        let plan = refresh.buildRelayoutEffectPlan(
            useScrollAnimationPath: false,
            recoverFocus: false,
            affectedWorkspaceIds: [workspaceId]
        )
        refresh.applyEffectPlan(plan, controller: fixture.controller)
    }
}
