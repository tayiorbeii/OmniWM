// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import ApplicationServices
import CoreGraphics
import Foundation
@testable import OmniWM
import XCTest

@MainActor
final class NiriPinnedTravelerTests: XCTestCase {
    private final class FocusRecorder {
        var focusedTokens: [WindowToken] = []
    }

    @MainActor
    private struct Fixture {
        let controller: WMController
        let monitors: [Monitor]
        let workspaceIds: [String: WorkspaceDescriptor.ID]
        let focusRecorder: FocusRecorder

        var manager: WorkspaceManager {
            controller.workspaceManager
        }

        var engine: NiriLayoutEngine {
            controller.niriEngine!
        }

        subscript(_ name: String) -> WorkspaceDescriptor.ID {
            workspaceIds[name]!
        }
    }

    private let pid: pid_t = 893_001
    private var nextWindowId = 893_100

    func testOnlyTheWorkspaceJustLeftSendsItsTraveler() throws {
        let fixture = try makeFixture()
        fixture.engine.pinnedWindowPolicy.followConflict = .stayHome
        let stayer = addWindow(to: fixture["1"], fixture)
        _ = addWindow(to: fixture["1"], fixture)
        let resident = addWindow(to: fixture["2"], fixture)
        _ = addWindow(to: fixture["2"], fixture)
        try pinLocally(resident, in: fixture["2"], fixture)
        switchTo(fixture["1"], fixture)
        try pin(stayer, in: fixture["1"], fixture)

        switchTo(fixture["2"], fixture)
        XCTAssertEqual(fixture.manager.workspace(for: stayer), fixture["1"])
        switchTo(fixture["3"], fixture)

        XCTAssertEqual(fixture.manager.workspace(for: stayer), fixture["1"])
        XCTAssertEqual(pinnedTokens(in: fixture["1"], fixture), [stayer])
        XCTAssertNil(fixture.engine.pinnedCanvasIntent(in: fixture["3"]))
    }

    func testTheTravelerOfTheWorkspaceJustLeftWinsOverAnOlderOne() throws {
        let fixture = try makeFixture()
        fixture.engine.pinnedWindowPolicy.followConflict = .stayHome
        let older = addWindow(to: fixture["1"], fixture)
        _ = addWindow(to: fixture["1"], fixture)
        let recent = addWindow(to: fixture["2"], fixture)
        _ = addWindow(to: fixture["2"], fixture)
        try pin(older, in: fixture["1"], fixture)
        try pin(recent, in: fixture["2"], fixture)
        rehome(fixture)
        XCTAssertEqual(fixture.manager.workspace(for: older), fixture["1"])

        switchTo(fixture["3"], fixture)

        XCTAssertEqual(fixture.manager.workspace(for: recent), fixture["3"])
        XCTAssertEqual(pinnedTokens(in: fixture["3"], fixture), [recent])
        XCTAssertEqual(fixture.manager.workspace(for: older), fixture["1"])
        XCTAssertEqual(pinnedTokens(in: fixture["1"], fixture), [older])
    }

    func testWindowScopeTravelerFollowsSwitchAndIsNeverHidden() throws {
        let fixture = try makeFixture()
        let traveler = addWindow(to: fixture["1"], fixture)
        let home = addWindow(to: fixture["1"], fixture)
        let resident = addWindow(to: fixture["2"], fixture)
        try pin(traveler, in: fixture["1"], fixture)
        try select(resident, in: fixture["2"], fixture, activate: false)
        fixture.controller.layoutRefreshController.resetState()

        try LayoutRefreshTestSupport.withBlocked(fixture.controller, in: fixture["1"], reason: .workspaceTransition) {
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

        XCTAssertEqual(fixture.manager.workspace(for: traveler), fixture["2"])
        XCTAssertNil(fixture.manager.hiddenState(for: traveler))
        XCTAssertEqual(fixture.manager.hiddenState(for: home)?.workspaceInactive, true)
        XCTAssertEqual(pinnedTokens(in: fixture["2"], fixture), [traveler])
        XCTAssertEqual(fixture.engine.pinnedTraveler(in: fixture["2"])?.token, traveler)
        XCTAssertNil(fixture.engine.pinnedCanvasIntent(in: fixture["1"]))
        XCTAssertFalse(fixture.focusRecorder.focusedTokens.contains(traveler))
        XCTAssertEqual(fixture.manager.lastFocusedToken(in: fixture["2"]), resident)
    }

    func testTravelerFollowsBackAndForth() throws {
        let fixture = try makeFixture()
        let traveler = addWindow(to: fixture["1"], fixture)
        _ = addWindow(to: fixture["1"], fixture)
        _ = addWindow(to: fixture["2"], fixture)
        try pin(traveler, in: fixture["1"], fixture)

        switchTo(fixture["2"], fixture)
        XCTAssertEqual(fixture.manager.workspace(for: traveler), fixture["2"])
        switchTo(fixture["1"], fixture)
        XCTAssertEqual(fixture.manager.workspace(for: traveler), fixture["1"])
        XCTAssertEqual(pinnedTokens(in: fixture["1"], fixture), [traveler])
        XCTAssertNil(fixture.engine.pinnedCanvasIntent(in: fixture["2"]))
    }

    func testFollowSettingOffKeepsTravelerHome() throws {
        let fixture = try makeFixture()
        let traveler = addWindow(to: fixture["1"], fixture)
        _ = addWindow(to: fixture["2"], fixture)
        try pin(traveler, in: fixture["1"], fixture)
        fixture.engine.pinnedWindowPolicy.followsWorkspaces = false
        XCTAssertTrue(fixture.manager.setActiveWorkspace(fixture["2"], on: fixture.monitors[0].id))
        let seq = fixture.manager.worldSeq

        fixture.controller.rehomeStickyPins(activeWorkspaceIds: [fixture["2"]])

        XCTAssertEqual(fixture.manager.workspace(for: traveler), fixture["1"])
        XCTAssertEqual(fixture.manager.worldSeq, seq)
        XCTAssertEqual(pinnedTokens(in: fixture["1"], fixture), [traveler])
    }

    func testWindowScopeLeavesStackedWindowsAsALocalPin() throws {
        let fixture = try makeFixture()
        let traveler = addWindow(to: fixture["1"], fixture)
        let stacked = addWindow(to: fixture["1"], fixture)
        try stack(stacked, in: fixture)
        try pin(traveler, in: fixture["1"], fixture)

        switchTo(fixture["2"], fixture)

        XCTAssertEqual(fixture.manager.workspace(for: traveler), fixture["2"])
        XCTAssertEqual(fixture.manager.workspace(for: stacked), fixture["1"])
        XCTAssertEqual(pinnedTokens(in: fixture["1"], fixture), [stacked])
        XCTAssertEqual(fixture.engine.pinnedCanvasIntent(in: fixture["1"])?.travelerTokens, [])
        XCTAssertEqual(pinnedTokens(in: fixture["2"], fixture), [traveler])
    }

    func testColumnScopeMovesTheWholePinnedColumn() throws {
        let fixture = try makeFixture()
        fixture.engine.pinnedWindowPolicy.followScope = .column
        let traveler = addWindow(to: fixture["1"], fixture)
        let stacked = addWindow(to: fixture["1"], fixture)
        try stack(stacked, in: fixture)
        _ = addWindow(to: fixture["1"], fixture)
        _ = addWindow(to: fixture["2"], fixture)
        try pin(traveler, in: fixture["1"], fixture)
        let ratio = try XCTUnwrap(fixture.engine.pinnedCanvasIntent(in: fixture["1"])?.primaryRatio)
        let column = pinnedTokens(in: fixture["1"], fixture)
        XCTAssertEqual(Set(column), [traveler, stacked])

        switchTo(fixture["2"], fixture)

        XCTAssertEqual(pinnedTokens(in: fixture["2"], fixture), column)
        XCTAssertEqual(fixture.manager.workspace(for: stacked), fixture["2"])
        XCTAssertNil(fixture.engine.pinnedCanvasIntent(in: fixture["1"]))
        XCTAssertEqual(fixture.engine.pinnedCanvasIntent(in: fixture["2"])?.primaryRatio, ratio)
    }

    func testStackAppendsTravelerBelowTheDestinationPin() throws {
        let fixture = try makeFixture()
        let traveler = addWindow(to: fixture["1"], fixture)
        let resident = addWindow(to: fixture["2"], fixture)
        _ = addWindow(to: fixture["2"], fixture)
        try pinLocally(resident, in: fixture["2"], fixture)
        try adjustRatio(in: fixture["2"], by: 0.1, fixture)
        switchTo(fixture["1"], fixture)
        try pin(traveler, in: fixture["1"], fixture)

        switchTo(fixture["2"], fixture)

        XCTAssertEqual(pinnedTokens(in: fixture["2"], fixture), [resident, traveler])
        XCTAssertEqual(fixture.engine.pinnedCanvasIntent(in: fixture["2"])?.travelerTokens, [traveler])
        XCTAssertEqual(
            fixture.engine.pinnedCanvasIntent(in: fixture["2"])?.primaryRatio,
            NiriPinnedCanvasIntent.defaultPrimaryRatio,
            "the lane keeps the traveler's ratio"
        )

        switchTo(fixture["1"], fixture)

        XCTAssertEqual(fixture.manager.workspace(for: traveler), fixture["1"])
        XCTAssertEqual(pinnedTokens(in: fixture["2"], fixture), [resident], "only the traveler leaves")
    }

    func testReplaceSuspendsTheDestinationPinAndRestoresItOnLeave() throws {
        let fixture = try makeFixture()
        fixture.engine.pinnedWindowPolicy.followConflict = .replace
        let traveler = addWindow(to: fixture["1"], fixture)
        let resident = addWindow(to: fixture["2"], fixture)
        _ = addWindow(to: fixture["2"], fixture)
        try pinLocally(resident, in: fixture["2"], fixture)
        try adjustRatio(in: fixture["2"], by: 0.1, fixture)
        let residentRatio = try XCTUnwrap(fixture.engine.pinnedCanvasIntent(in: fixture["2"])?.primaryRatio)
        switchTo(fixture["1"], fixture)
        try pin(traveler, in: fixture["1"], fixture)

        switchTo(fixture["2"], fixture)

        XCTAssertEqual(pinnedTokens(in: fixture["2"], fixture), [traveler])
        XCTAssertEqual(fixture.manager.workspace(for: resident), fixture["2"])
        XCTAssertNotNil(
            fixture.engine.root(for: fixture["2"])?.columns
                .first { $0.windowNodes.map(\.token) == [resident] }
        )

        switchTo(fixture["1"], fixture)

        XCTAssertEqual(fixture.manager.workspace(for: traveler), fixture["1"])
        XCTAssertEqual(pinnedTokens(in: fixture["2"], fixture), [resident])
        XCTAssertEqual(fixture.engine.pinnedCanvasIntent(in: fixture["2"])?.primaryRatio, residentRatio)
        XCTAssertEqual(fixture.engine.pinnedCanvasIntent(in: fixture["2"])?.travelerTokens, [])
    }

    func testColumnScopeLeavesTheDestinationsOwnWindowsBehind() throws {
        let fixture = try makeFixture()
        let traveler = addWindow(to: fixture["1"], fixture)
        _ = addWindow(to: fixture["1"], fixture)
        let resident = addWindow(to: fixture["2"], fixture)
        _ = addWindow(to: fixture["2"], fixture)
        try pinLocally(resident, in: fixture["2"], fixture)
        switchTo(fixture["1"], fixture)
        try pin(traveler, in: fixture["1"], fixture)
        switchTo(fixture["2"], fixture)
        XCTAssertEqual(pinnedTokens(in: fixture["2"], fixture), [resident, traveler])
        fixture.engine.pinnedWindowPolicy.followScope = .column

        switchTo(fixture["1"], fixture)

        XCTAssertEqual(fixture.manager.workspace(for: traveler), fixture["1"])
        XCTAssertEqual(pinnedTokens(in: fixture["1"], fixture), [traveler])
        XCTAssertEqual(fixture.manager.workspace(for: resident), fixture["2"])
        XCTAssertEqual(pinnedTokens(in: fixture["2"], fixture), [resident])
    }

    func testReplaceRestoresTheSuspendedPinWhenTheTravelerCloses() throws {
        let fixture = try makeFixture()
        fixture.engine.pinnedWindowPolicy.followConflict = .replace
        let traveler = addWindow(to: fixture["1"], fixture)
        _ = addWindow(to: fixture["1"], fixture)
        let resident = addWindow(to: fixture["2"], fixture)
        _ = addWindow(to: fixture["2"], fixture)
        try pin(resident, in: fixture["2"], fixture)
        try adjustRatio(in: fixture["2"], by: 0.1, fixture)
        let residentRatio = try XCTUnwrap(fixture.engine.pinnedCanvasIntent(in: fixture["2"])?.primaryRatio)
        try pin(traveler, in: fixture["1"], fixture)
        switchTo(fixture["2"], fixture)
        XCTAssertEqual(pinnedTokens(in: fixture["2"], fixture), [traveler])

        fixture.controller.axEventHandler.handleRemoved(token: traveler)
        relayout(fixture["2"], fixture)

        XCTAssertEqual(pinnedTokens(in: fixture["2"], fixture), [resident])
        XCTAssertEqual(fixture.engine.pinnedCanvasIntent(in: fixture["2"])?.primaryRatio, residentRatio)
        XCTAssertEqual(fixture.engine.pinnedTraveler(in: fixture["2"])?.token, resident)
    }

    func testReplaceRestoresTheSuspendedPinWhenTheTravelerIsMovedAway() throws {
        let fixture = try makeFixture()
        fixture.engine.pinnedWindowPolicy.followConflict = .replace
        let traveler = addWindow(to: fixture["1"], fixture)
        _ = addWindow(to: fixture["1"], fixture)
        let resident = addWindow(to: fixture["2"], fixture)
        _ = addWindow(to: fixture["2"], fixture)
        try pinLocally(resident, in: fixture["2"], fixture)
        try pin(traveler, in: fixture["1"], fixture)
        switchTo(fixture["2"], fixture)
        XCTAssertEqual(pinnedTokens(in: fixture["2"], fixture), [traveler])
        try select(traveler, in: fixture["2"], fixture)

        XCTAssertEqual(
            fixture.controller.workspaceNavigationHandler.moveFocusedWindow(toRawWorkspaceID: "3"),
            .executed
        )
        relayout(fixture["2"], fixture)

        XCTAssertEqual(fixture.manager.workspace(for: traveler), fixture["3"])
        XCTAssertEqual(pinnedTokens(in: fixture["2"], fixture), [resident])
    }

    func testStayHomeSkipsADestinationWithItsOwnPin() throws {
        let fixture = try makeFixture()
        fixture.engine.pinnedWindowPolicy.followConflict = .stayHome
        let traveler = addWindow(to: fixture["1"], fixture)
        let resident = addWindow(to: fixture["2"], fixture)
        _ = addWindow(to: fixture["2"], fixture)
        try pinLocally(resident, in: fixture["2"], fixture)
        switchTo(fixture["1"], fixture)
        try pin(traveler, in: fixture["1"], fixture)

        switchTo(fixture["2"], fixture)

        XCTAssertEqual(fixture.manager.workspace(for: traveler), fixture["1"])
        XCTAssertEqual(pinnedTokens(in: fixture["1"], fixture), [traveler])
        XCTAssertEqual(pinnedTokens(in: fixture["2"], fixture), [resident])
    }

    func testUnpinClearsTheTraveler() throws {
        let fixture = try makeFixture()
        let traveler = addWindow(to: fixture["1"], fixture)
        _ = addWindow(to: fixture["1"], fixture)
        try pin(traveler, in: fixture["1"], fixture)
        XCTAssertEqual(fixture.engine.pinnedTraveler(in: fixture["1"])?.token, traveler)

        fixture.controller.niriLayoutHandler.unpinCanvas()
        XCTAssertNil(fixture.engine.pinnedTraveler(in: fixture["1"]))

        switchTo(fixture["2"], fixture)
        XCTAssertEqual(fixture.manager.workspace(for: traveler), fixture["1"])
    }

    func testPinRecordsTheFocusedWindowAsTraveler() throws {
        let fixture = try makeFixture()
        let top = addWindow(to: fixture["1"], fixture)
        let focused = addWindow(to: fixture["1"], fixture)
        try stack(focused, in: fixture)

        try pin(focused, in: fixture["1"], fixture)

        XCTAssertEqual(Set(pinnedTokens(in: fixture["1"], fixture)), [top, focused])
        XCTAssertEqual(fixture.engine.pinnedTraveler(in: fixture["1"])?.token, focused)
    }

    func testExpelledTravelerIsDroppedLazily() throws {
        let fixture = try makeFixture()
        let top = addWindow(to: fixture["1"], fixture)
        let traveler = addWindow(to: fixture["1"], fixture)
        try stack(traveler, in: fixture)
        try pin(traveler, in: fixture["1"], fixture)
        let handle = try XCTUnwrap(fixture.manager.handle(for: traveler))
        XCTAssertTrue(
            fixture.controller.niriLayoutHandler.consumeOrExpelWindow(handle: handle, direction: .right).didMutate
        )

        XCTAssertNil(fixture.engine.pinnedTraveler(in: fixture["1"]))
        XCTAssertEqual(pinnedTokens(in: fixture["1"], fixture), [top])
        switchTo(fixture["2"], fixture)
        XCTAssertEqual(fixture.manager.workspace(for: traveler), fixture["1"])
    }

    func testTravelerOnAnotherMonitorIsNotAffected() throws {
        let fixture = try makeFixture(dualMonitor: true)
        let traveler = addWindow(to: fixture["3"], fixture)
        _ = addWindow(to: fixture["1"], fixture)
        _ = addWindow(to: fixture["2"], fixture)
        try pin(traveler, in: fixture["3"], fixture)

        switchTo(fixture["2"], fixture)

        XCTAssertEqual(fixture.manager.workspace(for: traveler), fixture["3"])
        XCTAssertEqual(pinnedTokens(in: fixture["3"], fixture), [traveler])
        XCTAssertNil(fixture.engine.pinnedCanvasIntent(in: fixture["2"]))
    }

    func testRehomeFollowsOnlyOnItsOwnMonitor() throws {
        let fixture = try makeFixture(dualMonitor: true)
        let traveler = addWindow(to: fixture["3"], fixture)
        _ = addWindow(to: fixture["4"], fixture)
        try pin(traveler, in: fixture["3"], fixture)

        switchTo(fixture["4"], fixture)

        XCTAssertEqual(fixture.manager.workspace(for: traveler), fixture["4"])
        XCTAssertNil(fixture.engine.pinnedCanvasIntent(in: fixture["1"]))
        XCTAssertNil(fixture.engine.pinnedCanvasIntent(in: fixture["2"]))
    }

    func testRehomeLeavesDestinationFocusAndSelectionUnchanged() throws {
        let fixture = try makeFixture()
        let traveler = addWindow(to: fixture["1"], fixture)
        _ = addWindow(to: fixture["2"], fixture)
        let resident = addWindow(to: fixture["2"], fixture)
        try pin(traveler, in: fixture["1"], fixture)
        try select(resident, in: fixture["2"], fixture, activate: false)
        let monitor = fixture.monitors[0]
        XCTAssertTrue(fixture.manager.setActiveWorkspace(fixture["2"], on: monitor.id))
        try select(resident, in: fixture["2"], fixture, activate: true)
        let selectedNode = fixture.manager.niriViewportState(for: fixture["2"]).selectedNodeId
        let focusedToken = fixture.manager.selectedManagedToken

        fixture.controller.rehomeStickyPins(
            activeWorkspaceIds: fixture.controller.layoutRefreshController.currentActiveWorkspaceIds()
        )

        XCTAssertEqual(fixture.manager.workspace(for: traveler), fixture["2"])
        XCTAssertEqual(fixture.manager.niriViewportState(for: fixture["2"]).selectedNodeId, selectedNode)
        XCTAssertEqual(fixture.manager.selectedManagedToken, focusedToken)
        XCTAssertEqual(fixture.manager.lastFocusedToken(in: fixture["2"]), resident)
        XCTAssertTrue(fixture.focusRecorder.focusedTokens.isEmpty)
    }

    func testNoWorkWhenNothingIsPinned() throws {
        let fixture = try makeFixture()
        let window = addWindow(to: fixture["1"], fixture)
        XCTAssertFalse(fixture.engine.hasPinnedCanvases)
        XCTAssertTrue(fixture.manager.setActiveWorkspace(fixture["2"], on: fixture.monitors[0].id))
        let seq = fixture.manager.worldSeq

        fixture.controller.rehomeStickyPins(activeWorkspaceIds: [fixture["2"]])

        XCTAssertEqual(fixture.manager.worldSeq, seq)
        XCTAssertEqual(fixture.manager.workspace(for: window), fixture["1"])
        XCTAssertNil(fixture.controller.layoutRefreshController.layoutState.pendingRefresh)
    }

    private func makeFixture(dualMonitor: Bool = false) throws -> Fixture {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("NiriPinnedTravelerTests-\(UUID().uuidString)", isDirectory: true)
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
        let monitors = (0 ..< (dualMonitor ? 2 : 1)).map { index in
            let frame = CGRect(x: CGFloat(index) * 1_600, y: 0, width: 1_600, height: 900)
            return Monitor(
                id: .init(displayId: CGDirectDisplayID(893_000 + index)),
                displayId: CGDirectDisplayID(893_000 + index),
                frame: frame,
                visibleFrame: frame,
                hasNotch: false,
                name: "Pinned traveler \(index)"
            )
        }
        let names = dualMonitor ? ["1", "2", "3", "4"] : ["1", "2", "3"]
        settings.workspaces.configurations = names.enumerated().map { index, name in
            WorkspaceConfiguration(
                name: name,
                monitorAssignment: .specificDisplay(OutputId(from: monitors[dualMonitor ? index / 2 : 0])),
                layoutType: .niri
            )
        }
        let focusRecorder = FocusRecorder()
        let controller = WMController(
            settings: settings,
            windowFocusOperations: WindowFocusOperations(
                activateApp: { _ in },
                focusSpecificWindow: { pid, windowId, _ in
                    focusRecorder.focusedTokens.append(WindowToken(pid: pid, windowId: Int(windowId)))
                },
                raiseWindow: { _ in }
            )
        )
        controller.layoutRefreshController.fastFrameProvider = { _, _ in
            CGRect(x: 100, y: 100, width: 600, height: 500)
        }
        controller.workspaceManager.applyMonitorConfigurationChange(monitors)
        controller.workspaceManager.applySettings()
        let engine = NiriLayoutEngine()
        engine.animationClock = controller.animationClock
        controller.niriEngine = engine
        controller.niriLayoutHandler.syncMonitorsToNiriEngine()

        var ids: [String: WorkspaceDescriptor.ID] = [:]
        for name in names {
            ids[name] = try XCTUnwrap(controller.workspaceManager.workspaceId(for: name, createIfMissing: false))
        }
        if dualMonitor {
            XCTAssertTrue(controller.workspaceManager.setActiveWorkspace(
                try XCTUnwrap(ids["3"]), on: monitors[1].id, updateInteractionMonitor: false
            ))
        }
        XCTAssertTrue(controller.workspaceManager.setActiveWorkspace(try XCTUnwrap(ids["1"]), on: monitors[0].id))
        controller.layoutRefreshController.resetState()
        addTeardownBlock { @MainActor in controller.layoutRefreshController.resetState() }
        return Fixture(controller: controller, monitors: monitors, workspaceIds: ids, focusRecorder: focusRecorder)
    }

    private func addWindow(to workspaceId: WorkspaceDescriptor.ID, _ fixture: Fixture) -> WindowToken {
        nextWindowId += 1
        let windowId = nextWindowId
        let token = fixture.manager.addWindow(
            AXWindowRef(element: AXUIElementCreateApplication(pid), windowId: windowId),
            pid: pid,
            windowId: windowId,
            to: workspaceId
        )
        fixture.manager.withEngineMutationScope(in: workspaceId) {
            _ = fixture.engine.addWindow(token: token, to: workspaceId, afterSelection: nil)
        }
        return token
    }

    private func monitor(for workspaceId: WorkspaceDescriptor.ID, _ fixture: Fixture) throws -> Monitor {
        try XCTUnwrap(fixture.manager.monitor(for: workspaceId))
    }

    private func select(
        _ token: WindowToken,
        in workspaceId: WorkspaceDescriptor.ID,
        _ fixture: Fixture,
        activate: Bool = true
    ) throws {
        let node = try XCTUnwrap(fixture.engine.findNode(for: token, in: workspaceId))
        let monitor = try monitor(for: workspaceId, fixture)
        fixture.manager.withEngineMutationScope(in: workspaceId) {
            fixture.engine.activateWindow(node.id, in: workspaceId)
        }
        _ = fixture.manager.commitWorkspaceSelection(
            nodeId: node.id, focusedToken: token, in: workspaceId, onMonitor: monitor.id
        )
        if activate {
            _ = fixture.manager.setManagedFocus(token, in: workspaceId, onMonitor: monitor.id)
        }
    }

    private func pin(_ token: WindowToken, in workspaceId: WorkspaceDescriptor.ID, _ fixture: Fixture) throws {
        XCTAssertTrue(fixture.manager.setActiveWorkspace(workspaceId, on: try monitor(for: workspaceId, fixture).id))
        try select(token, in: workspaceId, fixture)
        fixture.controller.niriLayoutHandler.pinFocusedColumn()
        XCTAssertTrue(
            fixture.engine.pinnedCanvasIntent(in: workspaceId).map { intent in
                fixture.engine.root(for: workspaceId)?.columns.first?.id == intent.primaryColumnId
            } == true
        )
    }

    private func pinLocally(_ token: WindowToken, in workspaceId: WorkspaceDescriptor.ID, _ fixture: Fixture) throws {
        try pin(token, in: workspaceId, fixture)
        fixture.engine.states[workspaceId]?.pinnedCanvas?.travelerTokens = []
    }

    private func stack(_ token: WindowToken, in fixture: Fixture) throws {
        let handle = try XCTUnwrap(fixture.manager.handle(for: token))
        XCTAssertTrue(
            fixture.controller.niriLayoutHandler.consumeOrExpelWindow(handle: handle, direction: .left)
                .didMutate
        )
    }

    private func adjustRatio(in workspaceId: WorkspaceDescriptor.ID, by delta: CGFloat, _ fixture: Fixture) throws {
        let adjusted = fixture.manager.withEngineMutationScope(in: workspaceId) {
            fixture.engine.adjustPinnedCanvasRatio(by: delta, in: workspaceId)
        }
        XCTAssertTrue(adjusted)
    }

    private func switchTo(_ workspaceId: WorkspaceDescriptor.ID, _ fixture: Fixture) {
        let monitorId = fixture.manager.monitor(for: workspaceId)!.id
        XCTAssertTrue(fixture.manager.setActiveWorkspace(workspaceId, on: monitorId))
        fixture.controller.rehomeStickyPins(
            activeWorkspaceIds: fixture.controller.layoutRefreshController.currentActiveWorkspaceIds()
        )
    }

    private func rehome(_ fixture: Fixture) {
        fixture.controller.rehomeStickyPins(
            activeWorkspaceIds: fixture.controller.layoutRefreshController.currentActiveWorkspaceIds()
        )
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

    private func pinnedTokens(in workspaceId: WorkspaceDescriptor.ID, _ fixture: Fixture) -> [WindowToken] {
        guard let intent = fixture.engine.pinnedCanvasIntent(in: workspaceId),
              let column = fixture.engine.root(for: workspaceId)?.columns.first,
              column.id == intent.primaryColumnId
        else { return [] }
        return column.windowNodes.map(\.token)
    }
}
