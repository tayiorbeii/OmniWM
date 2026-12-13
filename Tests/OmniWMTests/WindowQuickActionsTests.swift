// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import ApplicationServices
import Carbon
@testable import OmniWM
import XCTest

@MainActor
final class WindowQuickActionsTests: XCTestCase {
    private final class ChromeTabRecorder {
        var tabsToReturn: [ChromeTabEntry] = []
        var selectedTabIds: [String] = []
        var summonJoinLeftTargets: [(WindowToken, WindowToken)] = []
        var summonJoinRightTargets: [(WindowToken, WindowToken)] = []
        var shiftSide = CommandPaletteShiftSideState(left: false, right: false)
    }

    func testWindowQuickActionCatalogSpecsAndSearchTermsStayValid() throws {
        let expectations: [(WindowQuickAction, String, String, HotkeyCategory, LayoutCompatibility)] = [
            (.gatherFinderWindows, "gatherFinderWindows", "Gather All Finder Windows", .layout, .niri),
            (.gatherFocusedAppWindows, "gatherFocusedAppWindows", "Gather Focused App Windows", .layout, .niri),
            (.gatherAppWindows, "gatherAppWindows", "Gather Windows of App…", .layout, .niri),
            (.toggleAccordionAll, "toggleAccordionAll", "Accordion All Workspaces", .layout, .niri),
            (.closeFocusedAppWindows, "closeFocusedAppWindows", "Close All Windows of Focused App", .focus, .shared),
            (.closeAppWindows, "closeAppWindows", "Close All Windows of App…", .focus, .shared),
            (.summonJoinLeft, "summonAndJoinLeftColumn", "Summon & Join Window to Left Column…", .layout, .niri),
            (.summonJoinRight, "summonAndJoinRightColumn", "Summon & Join Window to Right Column…", .layout, .niri)
        ]

        XCTAssertEqual(WindowQuickAction.allCases.count, expectations.count)
        for (action, id, title, category, compatibility) in expectations {
            let command = HotkeyCommand.windowQuickAction(action)
            let spec = try XCTUnwrap(ActionCatalog.spec(for: id), id)
            XCTAssertEqual(spec.command, command)
            XCTAssertEqual(spec.title, title)
            XCTAssertEqual(spec.category, category)
            XCTAssertEqual(spec.layoutCompatibility, compatibility)
            XCTAssertEqual(command.layoutCompatibility, compatibility)
            XCTAssertEqual(spec.defaultBinding, .unassigned)
            XCTAssertEqual(spec.visibility, .normal)
            XCTAssertNil(spec.ipcCommandName)
            XCTAssertEqual(ActionCatalog.spec(for: command), spec)
            XCTAssertFalse(ActionCatalog.normalizedSearchTerms(for: id)?.isEmpty ?? true)
        }

        let summonJoin = try XCTUnwrap(ActionCatalog.spec(for: .paletteShortcut(.summonJoin)))
        XCTAssertEqual(summonJoin.id, "palette.summonJoin")
        XCTAssertEqual(summonJoin.title, "Summon and join into side column")
        XCTAssertEqual(
            summonJoin.defaultBinding,
            KeyBinding(keyCode: UInt32(kVK_Return), modifiers: UInt32(optionKey | shiftKey))
        )
    }

    func testGatherFinderWindowsGathersEligibleTiledWindowsAndSkipsFloating() async throws {
        let monitor = NiriGatherFixture.monitor(displayId: 9101)
        let fixture = try NiriGatherFixture(
            prefix: "GatherFinder",
            monitors: [monitor],
            workspaces: [
                .init(name: "1", layoutType: .niri),
                .init(name: "2", layoutType: .niri),
                .init(name: "3", layoutType: .dwindle)
            ]
        )
        defer { fixture.controller.layoutRefreshController.resetState() }

        let ws1 = fixture.workspace("1")
        let ws2 = fixture.workspace("2")
        let ws3 = fixture.workspace("3")
        XCTAssertTrue(fixture.manager.setActiveWorkspace(ws1, on: monitor.id))
        fixture.add([1], to: ws1)
        fixture.add([2], to: ws2)
        let floatingFinder = WindowToken(pid: 73_003, windowId: 73_003)
        _ = fixture.manager.addWindow(
            WindowAdmissionTestSupport.axRef(for: floatingFinder),
            pid: floatingFinder.pid,
            windowId: floatingFinder.windowId,
            to: ws2,
            mode: .floating
        )
        fixture.add([4, 5], to: ws2)
        for id in [2, 3, 5] {
            registerApp(
                fixture.controller,
                token: fixture.token(id),
                name: "Finder",
                bundleId: WMController.finderBundleID
            )
        }
        registerApp(fixture.controller, token: fixture.token(1), name: "Terminal", bundleId: "com.apple.Terminal")
        registerApp(fixture.controller, token: fixture.token(4), name: "Notes", bundleId: "com.apple.Notes")
        fixture.select(1, in: ws1)
        await WindowAdmissionTestSupport.drainLayoutRefreshes(fixture.controller)

        XCTAssertEqual(
            fixture.controller.commandHandler.performCommand(.windowQuickAction(.gatherFinderWindows)),
            .executed
        )
        XCTAssertEqual(fixture.layout(ws1), [[1], [2, 5]])
        XCTAssertEqual(fixture.layout(ws2), [[4]])
        XCTAssertEqual(fixture.manager.entry(for: floatingFinder)?.workspaceId, ws2)

        XCTAssertEqual(
            fixture.controller.commandHandler.performCommand(.windowQuickAction(.gatherFinderWindows)),
            .noChange
        )

        XCTAssertTrue(fixture.manager.setActiveWorkspace(ws3, on: monitor.id))
        fixture.controller.commandHandler.chooseAppForWindowQuickAction = { _, _, _ in
            XCTFail("App picker should not run on an incompatible layout")
            return nil
        }
        XCTAssertEqual(
            fixture.controller.commandHandler.performCommand(.windowQuickAction(.gatherFinderWindows)),
            .ignoredLayoutMismatch
        )
        XCTAssertEqual(
            fixture.controller.commandHandler.performCommand(.windowQuickAction(.gatherAppWindows)),
            .ignoredLayoutMismatch
        )
    }

    func testGatherFocusedAndPickedAppWindowsWithCancelAndEmpty() async throws {
        let monitor = NiriGatherFixture.monitor(displayId: 9102)
        let fixture = try NiriGatherFixture(
            prefix: "GatherApp",
            monitors: [monitor],
            workspaces: [
                .init(name: "1", layoutType: .niri),
                .init(name: "2", layoutType: .niri)
            ]
        )
        defer { fixture.controller.layoutRefreshController.resetState() }

        let ws1 = fixture.workspace("1")
        let ws2 = fixture.workspace("2")
        XCTAssertTrue(fixture.manager.setActiveWorkspace(ws1, on: monitor.id))
        fixture.add([1], to: ws1)
        fixture.add([2, 3], to: ws2)
        registerApp(fixture.controller, token: fixture.token(1), name: "Safari", bundleId: "com.apple.Safari")
        registerApp(fixture.controller, token: fixture.token(2), name: "Safari", bundleId: "com.apple.Safari")
        registerApp(fixture.controller, token: fixture.token(3), name: "Preview", bundleId: "com.apple.Preview")
        _ = fixture.manager.setManagedFocus(fixture.token(1), in: ws1, onMonitor: monitor.id)
        fixture.select(1, in: ws1)
        await WindowAdmissionTestSupport.drainLayoutRefreshes(fixture.controller)

        XCTAssertEqual(
            fixture.controller.commandHandler.performCommand(.windowQuickAction(.gatherFocusedAppWindows)),
            .executed
        )
        XCTAssertEqual(fixture.layout(ws1), [[1, 2]])
        XCTAssertEqual(fixture.layout(ws2), [[3]])

        fixture.controller.commandHandler.chooseAppForWindowQuickAction = { _, _, _ in nil }
        XCTAssertEqual(
            fixture.controller.commandHandler.performCommand(.windowQuickAction(.gatherAppWindows)),
            .noChange
        )
        fixture.controller.commandHandler.chooseAppForWindowQuickAction = { _, _, choices in
            choices.first { $0.bundleId == "com.apple.Preview" }
        }
        XCTAssertEqual(
            fixture.controller.commandHandler.performCommand(.windowQuickAction(.gatherAppWindows)),
            .executed
        )
        XCTAssertEqual(fixture.layout(ws1), [[1, 2], [3]])
        XCTAssertEqual(fixture.layout(ws2), [])
    }

    func testToggleAccordionAllTogglesNiriWorkspacesAndSkipsDwindle() throws {
        let monitor = NiriGatherFixture.monitor(displayId: 9103)
        let fixture = try NiriGatherFixture(
            prefix: "AccordionAll",
            monitors: [monitor],
            workspaces: [
                .init(name: "1", layoutType: .niri),
                .init(name: "2", layoutType: .defaultLayout),
                .init(name: "3", layoutType: .dwindle)
            ]
        )
        defer { fixture.controller.layoutRefreshController.resetState() }

        let ws1 = fixture.workspace("1")
        let ws2 = fixture.workspace("2")
        let ws3 = fixture.workspace("3")
        XCTAssertTrue(fixture.manager.setActiveWorkspace(ws1, on: monitor.id))
        fixture.controller.settings.workspaces.configurations[0] =
            fixture.controller.settings.workspaces.configurations[0].with(accordion: true)
        fixture.controller.niriLayoutHandler.syncAccordion(true, in: ws1)

        XCTAssertEqual(
            fixture.controller.commandHandler.performCommand(.windowQuickAction(.toggleAccordionAll)),
            .executed
        )
        XCTAssertTrue(fixture.controller.settings.workspaces.isAccordion(for: "1"))
        XCTAssertTrue(fixture.controller.settings.workspaces.isAccordion(for: "2"))
        XCTAssertFalse(fixture.controller.settings.workspaces.isAccordion(for: "3"))
        XCTAssertTrue(fixture.engine.isAccordion(in: ws1))
        XCTAssertTrue(fixture.engine.isAccordion(in: ws2))

        XCTAssertEqual(
            fixture.controller.commandHandler.performCommand(.windowQuickAction(.toggleAccordionAll)),
            .executed
        )
        XCTAssertFalse(fixture.controller.settings.workspaces.isAccordion(for: "1"))
        XCTAssertFalse(fixture.controller.settings.workspaces.isAccordion(for: "2"))
        XCTAssertFalse(fixture.controller.settings.workspaces.isAccordion(for: "3"))
        XCTAssertFalse(fixture.engine.isAccordion(in: ws1))
        XCTAssertFalse(fixture.engine.isAccordion(in: ws2))
        XCTAssertEqual(fixture.controller.settings.workspaces.layoutType(for: "3"), .dwindle)
        _ = ws3
    }

    func testToggleAccordionAllRaisesSelectedNonFirstColumnOnOtherDisplayWithClearedHistory() throws {
        let monitorA = NiriGatherFixture.monitor(displayId: 9168, x: 0)
        let monitorB = NiriGatherFixture.monitor(displayId: 9169, x: 1_200)
        var raisedPids: [pid_t] = []
        let controller = WindowAdmissionTestSupport.controller(
            prefix: "AccordionAllTwoMonitorsClearedHistory",
            windowFocusOperations: WindowFocusOperations(
                activateApp: { _ in },
                focusSpecificWindow: { _, _, _ in },
                raiseWindow: { element in
                    var pid: pid_t = 0
                    if AXUIElementGetPid(element, &pid) == .success {
                        raisedPids.append(pid)
                    }
                }
            )
        )
        defer { controller.layoutRefreshController.resetState() }

        controller.workspaceManager.applyMonitorConfigurationChange([monitorA, monitorB])
        controller.settings.workspaces.configurations = [
            WorkspaceConfiguration(
                name: "1",
                monitorAssignment: .specificDisplay(OutputId(from: monitorA)),
                layoutType: .niri
            ),
            WorkspaceConfiguration(
                name: "2",
                monitorAssignment: .specificDisplay(OutputId(from: monitorB)),
                layoutType: .niri
            )
        ]
        controller.workspaceManager.applySettings()
        controller.niriLayoutHandler.enableNiriLayout()
        let engine = try XCTUnwrap(controller.niriEngine)

        let wsA = try XCTUnwrap(controller.workspaceManager.workspaceId(for: "1", createIfMissing: true))
        let wsB = try XCTUnwrap(controller.workspaceManager.workspaceId(for: "2", createIfMissing: true))
        XCTAssertTrue(
            controller.workspaceManager.setActiveWorkspace(wsB, on: monitorB.id, updateInteractionMonitor: false)
        )
        XCTAssertTrue(
            controller.workspaceManager.setActiveWorkspace(wsA, on: monitorA.id, updateInteractionMonitor: true)
        )

        let tokA = WindowToken(pid: 9201, windowId: 9201)
        let tokB0 = WindowToken(pid: 9202, windowId: 9202)
        let tokB1 = WindowToken(pid: 9203, windowId: 9203)
        _ = WindowAdmissionTestSupport.track(tokA, in: wsA, controller: controller)
        _ = WindowAdmissionTestSupport.track(tokB0, in: wsB, controller: controller)
        _ = WindowAdmissionTestSupport.track(tokB1, in: wsB, controller: controller)

        var nodeAId: NodeId?
        var nodeB1Id: NodeId?
        controller.workspaceManager.withEngineMutationScope {
            nodeAId = engine.addWindow(token: tokA, to: wsA, afterSelection: nil).id
            let nodeB0 = engine.addWindow(token: tokB0, to: wsB, afterSelection: nil)
            nodeB1Id = engine.addWindow(token: tokB1, to: wsB, afterSelection: nodeB0.id).id
        }
        let resolvedNodeAId = try XCTUnwrap(nodeAId)
        let resolvedNodeB1Id = try XCTUnwrap(nodeB1Id)
        XCTAssertEqual(engine.columns(in: wsB).map { $0.windowNodes.map(\.token) }, [[tokB0], [tokB1]])

        _ = controller.workspaceManager.commitWorkspaceSelection(
            nodeId: resolvedNodeAId, focusedToken: tokA, in: wsA, onMonitor: monitorA.id
        )
        _ = controller.workspaceManager.setManagedFocus(tokA, in: wsA, onMonitor: monitorA.id)
        controller.workspaceManager.withNiriViewportState(for: wsB) { state in
            state.selectedNodeId = resolvedNodeB1Id
            state.activeColumnIndex = 1
        }
        controller.workspaceManager.forgetRememberedFocus(in: wsB)
        XCTAssertNil(controller.workspaceManager.focusSessionSnapshot.lastFocusedByWorkspace[wsB])
        XCTAssertNil(controller.workspaceManager.focusSessionSnapshot.lastTiledFocusedByWorkspace[wsB])

        raisedPids.removeAll()
        XCTAssertEqual(
            controller.commandHandler.performCommand(.windowQuickAction(.toggleAccordionAll)),
            .executed
        )
        XCTAssertEqual(raisedPids.filter { $0 == 9202 || $0 == 9203 }, [9202, 9203])
    }

    func testToggleFloatingFocusWithClearedTiledHistoryFocusesSelectedVisibleTab() async throws {
        let monitor = NiriGatherFixture.monitor(displayId: 9171)
        let fixture = try NiriGatherFixture(
            prefix: "ToggleFloatingFocusClearedTiledHistory",
            monitors: [monitor],
            workspaces: [
                .init(name: "1", layoutType: .niri)
            ]
        )
        defer { fixture.controller.layoutRefreshController.resetState() }

        let workspaceId = fixture.workspace("1")
        XCTAssertTrue(fixture.manager.setActiveWorkspace(workspaceId, on: monitor.id))
        fixture.add([2, 3, 4], to: workspaceId)
        fixture.stack(4, onto: 3, in: workspaceId)
        fixture.manager.withEngineMutationScope(in: workspaceId) {
            let cols = fixture.engine.columns(in: workspaceId)
            guard cols.count == 2 else {
                return XCTFail("Expected 2 columns")
            }
            cols[1].displayMode = .tabbed
            cols[1].setActiveTileIdx(1)
            fixture.engine.updateTabbedColumnVisibility(column: cols[1])
        }
        XCTAssertEqual(fixture.layout(workspaceId), [[2], [3, 4]])
        XCTAssertEqual(fixture.node(3, in: workspaceId)?.isHiddenInTabbedMode, true)
        XCTAssertEqual(fixture.node(4, in: workspaceId)?.isHiddenInTabbedMode, false)

        let floatTok = WindowToken(pid: 73_971, windowId: 73_971)
        _ = fixture.manager.addWindow(
            WindowAdmissionTestSupport.axRef(for: floatTok),
            pid: floatTok.pid,
            windowId: floatTok.windowId,
            to: workspaceId,
            mode: .floating
        )

        fixture.select(3, in: workspaceId)
        fixture.manager.forgetRememberedFocus(in: workspaceId)
        XCTAssertTrue(fixture.manager.setManagedFocus(floatTok, in: workspaceId, onMonitor: monitor.id))
        _ = fixture.manager.rememberFocus(floatTok, in: workspaceId)
        XCTAssertNil(fixture.manager.focusSessionSnapshot.lastTiledFocusedByWorkspace[workspaceId])
        XCTAssertEqual(fixture.manager.focusSessionSnapshot.lastFocusedByWorkspace[workspaceId], floatTok)

        fixture.focusRecorder.operations.removeAll()
        XCTAssertEqual(fixture.controller.commandHandler.performCommand(.toggleFloatingFocus), .executed)
        await WindowAdmissionTestSupport.drainLayoutRefreshes(fixture.controller)

        XCTAssertEqual(fixture.controller.intentLedger.activeManagedRequest?.token, fixture.token(4))
        XCTAssertTrue(fixture.focusRecorder.operations.contains("focusSpecificWindow \(fixture.token(4).windowId)"))
        XCTAssertFalse(fixture.focusRecorder.operations.contains("focusSpecificWindow \(fixture.token(2).windowId)"))
        XCTAssertFalse(fixture.focusRecorder.operations.contains("focusSpecificWindow \(fixture.token(3).windowId)"))
    }

    func testScratchpadHideRecoveryFocusesProjectedReplacementTabWhenActiveTabMinimized() async throws {
        let monitor = NiriGatherFixture.monitor(displayId: 9172)
        let fixture = try NiriGatherFixture(
            prefix: "ScratchpadHideMinimizedActiveTab",
            monitors: [monitor],
            workspaces: [
                .init(name: "1", layoutType: .niri)
            ]
        )
        defer { fixture.controller.layoutRefreshController.resetState() }

        let workspaceId = fixture.workspace("1")
        XCTAssertTrue(fixture.manager.setActiveWorkspace(workspaceId, on: monitor.id))
        fixture.add([2, 3, 4], to: workspaceId)
        fixture.stack(4, onto: 3, in: workspaceId)
        fixture.manager.withEngineMutationScope(in: workspaceId) {
            let cols = fixture.engine.columns(in: workspaceId)
            guard cols.count == 2 else {
                return XCTFail("Expected 2 columns")
            }
            cols[1].displayMode = .tabbed
            cols[1].setActiveTileIdx(1)
            fixture.engine.updateTabbedColumnVisibility(column: cols[1])
        }
        XCTAssertEqual(fixture.layout(workspaceId), [[2], [3, 4]])
        XCTAssertEqual(fixture.node(3, in: workspaceId)?.isHiddenInTabbedMode, true)
        XCTAssertEqual(fixture.node(4, in: workspaceId)?.isHiddenInTabbedMode, false)

        fixture.select(4, in: workspaceId)
        _ = fixture.manager.rememberFocus(fixture.token(4), in: workspaceId)
        XCTAssertTrue(fixture.manager.setWindowMinimized(true, token: fixture.token(4)))
        fixture.controller.niriLayoutHandler.requestLayoutCommandRelayout(in: workspaceId)
        await WindowAdmissionTestSupport.drainLayoutRefreshes(fixture.controller)

        let node3 = try XCTUnwrap(fixture.node(3, in: workspaceId))
        XCTAssertTrue(fixture.engine.isExcludedFromProjection(fixture.token(4), in: workspaceId))
        XCTAssertTrue(node3.isHiddenInTabbedMode)
        XCTAssertNil(fixture.manager.entry(for: fixture.token(3))?.hiddenState)
        XCTAssertTrue(fixture.engine.isProjectedFocusableWindow(node3, in: workspaceId))
        XCTAssertEqual(fixture.manager.preferredVisibleTiledFocusToken(in: workspaceId), fixture.token(3))

        let scratchTok = WindowToken(pid: 73_972, windowId: 73_972)
        _ = fixture.manager.addWindow(
            WindowAdmissionTestSupport.axRef(for: scratchTok),
            pid: scratchTok.pid,
            windowId: scratchTok.windowId,
            to: workspaceId,
            mode: .floating
        )
        if let activeRequest = fixture.controller.intentLedger.activeManagedRequest {
            _ = fixture.controller.cancelManagedFocusRequest(activeRequest)
        }
        _ = fixture.manager.cancelCurrentManagedFocusRequest()
        XCTAssertTrue(fixture.manager.setManagedFocus(scratchTok, in: workspaceId, onMonitor: monitor.id))

        fixture.focusRecorder.operations.removeAll()
        fixture.controller.recoverFocusAfterScratchpadHide(
            in: workspaceId,
            excluding: [scratchTok],
            on: monitor.id
        )

        XCTAssertEqual(fixture.controller.intentLedger.activeManagedRequest?.token, fixture.token(3))
        XCTAssertTrue(fixture.focusRecorder.operations.contains("focusSpecificWindow \(fixture.token(3).windowId)"))
        XCTAssertFalse(fixture.focusRecorder.operations.contains("focusSpecificWindow \(fixture.token(2).windowId)"))
        XCTAssertFalse(fixture.focusRecorder.operations.contains("focusSpecificWindow \(fixture.token(4).windowId)"))
    }

    func testCloseAllAppWindowsClosesTargetAppAcrossWorkspacesAndProtectsOwnProcess() throws {
        let monitor = NiriGatherFixture.monitor(displayId: 9104)
        let fixture = try NiriGatherFixture(
            prefix: "CloseApp",
            monitors: [monitor],
            workspaces: [
                .init(name: "1", layoutType: .niri),
                .init(name: "2", layoutType: .niri)
            ]
        )
        defer { fixture.controller.layoutRefreshController.resetState() }

        let ws1 = fixture.workspace("1")
        let ws2 = fixture.workspace("2")
        XCTAssertTrue(fixture.manager.setActiveWorkspace(ws1, on: monitor.id))
        let notes1 = WindowToken(pid: 81_001, windowId: 81_101)
        let notes2 = WindowToken(pid: 81_002, windowId: 81_102)
        let other = WindowToken(pid: 81_003, windowId: 81_103)
        let selfToken = WindowToken(pid: ProcessInfo.processInfo.processIdentifier, windowId: 81_999)
        for (token, ws) in [(notes1, ws1), (notes2, ws2), (other, ws2), (selfToken, ws1)] {
            _ = fixture.manager.addWindow(
                WindowAdmissionTestSupport.axRef(for: token),
                pid: token.pid,
                windowId: token.windowId,
                to: ws
            )
        }
        registerApp(fixture.controller, token: notes1, name: "Notes", bundleId: "com.apple.Notes")
        registerApp(fixture.controller, token: notes2, name: "Notes", bundleId: "com.apple.Notes")
        registerApp(fixture.controller, token: other, name: "Safari", bundleId: "com.apple.Safari")
        _ = fixture.manager.setManagedFocus(notes1, in: ws1, onMonitor: monitor.id)

        var closedTokens: [WindowToken] = []
        fixture.controller.commandHandler.closeWindowForQuickAction = { handle in
            closedTokens.append(handle.id)
            return true
        }
        XCTAssertEqual(
            fixture.controller.commandHandler.performCommand(.windowQuickAction(.closeFocusedAppWindows)),
            .executed
        )
        XCTAssertEqual(Set(closedTokens), [notes1, notes2])
        XCTAssertFalse(closedTokens.contains(selfToken))
        XCTAssertFalse(fixture.controller.closableAppChoices().contains {
            $0.pid == ProcessInfo.processInfo.processIdentifier
        })
        XCTAssertEqual(
            fixture.controller.closeAllAppWindows(pid: ProcessInfo.processInfo.processIdentifier) { _ in true },
            .notFound
        )

        closedTokens.removeAll()
        fixture.controller.commandHandler.chooseAppForWindowQuickAction = { _, _, _ in nil }
        XCTAssertEqual(
            fixture.controller.commandHandler.performCommand(.windowQuickAction(.closeAppWindows)),
            .noChange
        )
        fixture.controller.commandHandler.chooseAppForWindowQuickAction = { _, _, choices in
            choices.first { $0.bundleId == "com.apple.Safari" }
        }
        XCTAssertEqual(
            fixture.controller.commandHandler.performCommand(.windowQuickAction(.closeAppWindows)),
            .executed
        )
        XCTAssertEqual(closedTokens, [other])
    }

    func testSummonAndJoinSideColumnCrossWorkspaceAndInWorkspace() async throws {
        let monitor = NiriGatherFixture.monitor(displayId: 9105)
        let fixture = try NiriGatherFixture(
            prefix: "SummonJoin",
            monitors: [monitor],
            workspaces: [
                .init(name: "1", layoutType: .niri),
                .init(name: "2", layoutType: .niri)
            ]
        )
        defer { fixture.controller.layoutRefreshController.resetState() }

        let ws1 = fixture.workspace("1")
        let ws2 = fixture.workspace("2")
        XCTAssertTrue(fixture.manager.setActiveWorkspace(ws1, on: monitor.id))
        fixture.add([1, 2, 3], to: ws1)
        fixture.add([4, 5], to: ws2)
        _ = fixture.manager.setManagedFocus(fixture.token(2), in: ws1, onMonitor: monitor.id)
        fixture.select(2, in: ws1)
        await WindowAdmissionTestSupport.drainLayoutRefreshes(fixture.controller)

        fixture.manager.withEngineMutationScope {
            fixture.node(4, in: ws2)?.height = .fixed(240)
        }
        let handle4 = try XCTUnwrap(fixture.manager.handle(for: fixture.token(4)))
        XCTAssertEqual(
            fixture.controller.windowActionHandler.summonAndJoinSideColumnOutcome(
                handle: handle4,
                side: .right,
                anchorToken: fixture.token(2),
                anchorWorkspaceId: ws1
            ),
            .summoned
        )
        let rightColumn = try XCTUnwrap(fixture.engine.columns(in: ws1).last)
        XCTAssertEqual(rightColumn.windowNodes.map(\.token), [fixture.token(3), fixture.token(4)])
        XCTAssertEqual(rightColumn.displayMode, .tabbed)
        XCTAssertEqual(rightColumn.activeWindow?.token, fixture.token(4))
        XCTAssertEqual(rightColumn.windowNodes.map(\.height), [.auto(weight: 1), .auto(weight: 1)])
        XCTAssertEqual(rightColumn.windowNodes.map(\.isHiddenInTabbedMode), [true, false])

        let handle5 = try XCTUnwrap(fixture.manager.handle(for: fixture.token(5)))
        XCTAssertEqual(
            fixture.controller.windowActionHandler.summonAndJoinSideColumnOutcome(
                handle: handle5,
                side: .left,
                anchorToken: fixture.token(2),
                anchorWorkspaceId: ws1
            ),
            .summoned
        )
        let leftColumn = try XCTUnwrap(fixture.engine.columns(in: ws1).first)
        XCTAssertEqual(leftColumn.windowNodes.map(\.token), [fixture.token(1), fixture.token(5)])
        XCTAssertEqual(leftColumn.displayMode, .tabbed)
        XCTAssertEqual(leftColumn.activeWindow?.token, fixture.token(5))
        XCTAssertEqual(leftColumn.windowNodes.map(\.isHiddenInTabbedMode), [true, false])

        XCTAssertEqual(
            fixture.controller.windowActionHandler.summonAndJoinSideColumnOutcome(
                handle: try XCTUnwrap(fixture.manager.handle(for: fixture.token(3))),
                side: .right,
                anchorToken: fixture.token(2),
                anchorWorkspaceId: ws1
            ),
            .summoned
        )
        XCTAssertEqual(rightColumn.activeWindow?.token, fixture.token(3))
        XCTAssertEqual(rightColumn.windowNodes.map(\.isHiddenInTabbedMode), [false, true])
    }

    func testSummonAndJoinRefusalCases() async throws {
        let monitor = NiriGatherFixture.monitor(displayId: 9108)
        let fixture = try NiriGatherFixture(
            prefix: "SummonJoinRefusal",
            monitors: [monitor],
            workspaces: [
                .init(name: "1", layoutType: .niri),
                .init(name: "2", layoutType: .niri),
                .init(name: "3", layoutType: .dwindle)
            ]
        )
        defer { fixture.controller.layoutRefreshController.resetState() }

        let ws1 = fixture.workspace("1")
        let ws2 = fixture.workspace("2")
        let ws3 = fixture.workspace("3")
        XCTAssertTrue(fixture.manager.setActiveWorkspace(ws1, on: monitor.id))
        fixture.add([1], to: ws1)
        fixture.add([2], to: ws2)
        fixture.add([3], to: ws3)
        await WindowAdmissionTestSupport.drainLayoutRefreshes(fixture.controller)

        let handle1 = try XCTUnwrap(fixture.manager.handle(for: fixture.token(1)))
        let handle2 = try XCTUnwrap(fixture.manager.handle(for: fixture.token(2)))
        XCTAssertEqual(
            fixture.controller.windowActionHandler.summonAndJoinSideColumnOutcome(
                handle: handle1,
                side: .right,
                anchorToken: fixture.token(1),
                anchorWorkspaceId: ws1
            ),
            .selfSummon
        )
        XCTAssertEqual(
            fixture.controller.windowActionHandler.summonAndJoinSideColumnOutcome(
                handle: handle2,
                side: .right,
                anchorToken: fixture.token(3),
                anchorWorkspaceId: ws1
            ),
            .noAnchor
        )
        XCTAssertEqual(
            fixture.controller.windowActionHandler.summonAndJoinSideColumnOutcome(
                handle: handle2,
                side: .right,
                anchorToken: fixture.token(3),
                anchorWorkspaceId: ws3
            ),
            .unsupportedLayout
        )
        XCTAssertEqual(
            fixture.controller.windowActionHandler.summonAndJoinSideColumnOutcome(
                handle: WindowHandle(id: fixture.token(2)),
                side: .right,
                anchorToken: fixture.token(1),
                anchorWorkspaceId: ws1
            ),
            .staleTarget
        )
        XCTAssertTrue(fixture.manager.updateScratchpadMembership(fixture.token(2), to: 1, notify: false))
        XCTAssertEqual(
            fixture.controller.windowActionHandler.summonAndJoinSideColumnOutcome(
                handle: handle2,
                side: .right,
                anchorToken: fixture.token(1),
                anchorWorkspaceId: ws1
            ),
            .actionFailed
        )
    }

    func testSummonAndJoinWithoutAdjacentColumnCreatesFullHeightSideColumn() async throws {
        let monitor = NiriGatherFixture.monitor(displayId: 9106)
        let fixture = try NiriGatherFixture(
            prefix: "SummonJoinEdge",
            monitors: [monitor],
            workspaces: [
                .init(name: "1", layoutType: .niri),
                .init(name: "2", layoutType: .niri)
            ]
        )
        defer { fixture.controller.layoutRefreshController.resetState() }

        let ws1 = fixture.workspace("1")
        let ws2 = fixture.workspace("2")
        XCTAssertTrue(fixture.manager.setActiveWorkspace(ws1, on: monitor.id))
        fixture.add([1], to: ws1)
        fixture.add([2], to: ws2)
        fixture.manager.withEngineMutationScope {
            fixture.node(2, in: ws2)?.height = .fixed(240)
        }
        _ = fixture.manager.setManagedFocus(fixture.token(1), in: ws1, onMonitor: monitor.id)
        fixture.select(1, in: ws1)
        await WindowAdmissionTestSupport.drainLayoutRefreshes(fixture.controller)

        let handle2 = try XCTUnwrap(fixture.manager.handle(for: fixture.token(2)))
        XCTAssertEqual(
            fixture.controller.windowActionHandler.summonAndJoinSideColumnOutcome(
                handle: handle2,
                side: .left,
                anchorToken: fixture.token(1),
                anchorWorkspaceId: ws1
            ),
            .summoned
        )
        XCTAssertEqual(fixture.layout(ws1), [[2], [1]])
        XCTAssertEqual(fixture.engine.columns(in: ws1).first?.displayMode, .normal)
        XCTAssertEqual(fixture.engine.columns(in: ws1).first?.windowNodes.first?.height, .auto(weight: 1))
    }

    func testCommandHandlerSummonJoinActionUsesPickerAndDispatches() async throws {
        let monitor = NiriGatherFixture.monitor(displayId: 9107)
        let fixture = try NiriGatherFixture(
            prefix: "SummonJoinCmd",
            monitors: [monitor],
            workspaces: [
                .init(name: "1", layoutType: .niri),
                .init(name: "2", layoutType: .niri)
            ]
        )
        defer { fixture.controller.layoutRefreshController.resetState() }

        let ws1 = fixture.workspace("1")
        let ws2 = fixture.workspace("2")
        XCTAssertTrue(fixture.manager.setActiveWorkspace(ws1, on: monitor.id))
        fixture.add([1, 2], to: ws1)
        fixture.add([3], to: ws2)
        _ = fixture.manager.setManagedFocus(fixture.token(1), in: ws1, onMonitor: monitor.id)
        fixture.select(1, in: ws1)
        await WindowAdmissionTestSupport.drainLayoutRefreshes(fixture.controller)

        fixture.controller.commandHandler.chooseWindowForSummonJoin = { _, _ in nil }
        XCTAssertEqual(
            fixture.controller.commandHandler.performCommand(.windowQuickAction(.summonJoinRight)),
            .noChange
        )

        var chosenSide: WindowSummonSide?
        let targetToken = fixture.token(3)
        fixture.controller.commandHandler.chooseWindowForSummonJoin = { side, choices in
            chosenSide = side
            return choices.first { $0.token == targetToken }
        }
        XCTAssertEqual(
            fixture.controller.commandHandler.performCommand(.windowQuickAction(.summonJoinRight)),
            .executed
        )
        XCTAssertEqual(chosenSide, .right)
        let joinedCol = try XCTUnwrap(fixture.engine.columns(in: ws1).last)
        XCTAssertEqual(joinedCol.windowNodes.map(\.token), [fixture.token(2), fixture.token(3)])
        XCTAssertEqual(joinedCol.displayMode, .tabbed)
    }

    func testCommandPaletteSummonJoinDispatchesLeftRightForWindowsAndChromeTabs() async throws {
        let recorder = ChromeTabRecorder()
        let fixture = CommandPaletteFocusFixture { environment in
            environment.shiftSideState = { _ in recorder.shiftSide }
            environment.summonJoinWindowLeftOutcome = { _, handle, anchor in
                recorder.summonJoinLeftTargets.append((handle.id, anchor?.token ?? handle.id))
                return .summoned
            }
            environment.summonJoinWindowRightOutcome = { _, handle, anchor in
                recorder.summonJoinRightTargets.append((handle.id, anchor?.token ?? handle.id))
                return .summoned
            }
            environment.fetchChromeTabs = { _, _ in recorder.tabsToReturn }
            environment.selectChromeTab = { _, tabId in
                recorder.selectedTabIds.append(tabId)
                return ChromeTabSelectionResult(chromeWindowId: "880", tabId: tabId)
            }
            environment.stopFileSearch = {}
            environment.stopApplicationSearch = {}
        }
        defer { fixture.cleanup() }

        let ws1 = try XCTUnwrap(fixture.controller.workspaceManager.workspaceId(for: "1", createIfMissing: true))
        let ws2 = try XCTUnwrap(fixture.controller.workspaceManager.workspaceId(for: "2", createIfMissing: true))
        let anchor = WindowToken(pid: 88_001, windowId: 88_101)
        let target = WindowToken(pid: 88_002, windowId: 88_102)
        let chrome = WindowToken(pid: 88_003, windowId: 88_103)
        for (token, ws) in [(anchor, ws1), (target, ws2), (chrome, ws2)] {
            _ = fixture.controller.workspaceManager.addWindow(
                WindowAdmissionTestSupport.axRef(for: token),
                pid: token.pid,
                windowId: token.windowId,
                to: ws
            )
        }
        _ = fixture.controller.workspaceManager.setManagedFocus(anchor, in: ws1, onMonitor: nil)
        registerApp(
            fixture.controller,
            token: chrome,
            name: "Google Chrome",
            bundleId: ChromeAppleScriptBridge.googleChromeBundleId
        )
        fixture.controller.chromeTabRegistry.recordAssociation(token: chrome, chromeWindowId: "880")
        recorder.tabsToReturn = [
            ChromeTabEntry(
                tabId: "tab-880",
                chromeWindowId: "880",
                title: "OmniWM Notes",
                url: "https://example.com/notes",
                profileName: nil,
                windowToken: chrome,
                workspaceName: "2"
            )
        ]

        _ = try fixture.show(mode: .windows)
        fixture.palette.expandResults()
        fixture.palette.selectedItemID = .window(target)
        recorder.shiftSide = CommandPaletteShiftSideState(left: true, right: false)
        XCTAssertTrue(fixture.palette.handleKeyDown(try CommandPaletteTestShortcuts.event(.summonJoin)))
        XCTAssertEqual(recorder.summonJoinLeftTargets.count, 1)
        XCTAssertEqual(recorder.summonJoinLeftTargets.first?.0, target)
        XCTAssertEqual(recorder.summonJoinLeftTargets.first?.1, anchor)
        XCTAssertFalse(fixture.palette.isVisible)

        fixture.controller.settings.commandPalette.unifiedSearch = true
        fixture.controller.settings.commandPalette.searchedModes = [.windows, .clipboard]
        _ = try fixture.show()
        XCTAssertTrue(fixture.palette.isUnifiedSearch)
        let clipboard = try XCTUnwrap(fixture.palette.clipboardItems.first)
        fixture.palette.highlightUnifiedRow(.clipboard(clipboard.id))
        XCTAssertNil(fixture.palette.resolvedSelectionAction(for: .summonJoinRight))

        fixture.palette.searchText = "omn"
        await waitUntil { fixture.palette.unifiedSelectionList.contains(.browserTab("tab-880")) }
        fixture.palette.highlightUnifiedRow(.browserTab("tab-880"))
        recorder.shiftSide = CommandPaletteShiftSideState(left: false, right: true)
        XCTAssertTrue(fixture.palette.handleKeyDown(try CommandPaletteTestShortcuts.event(.summonJoin)))
        await waitUntil { !recorder.summonJoinRightTargets.isEmpty }
        XCTAssertEqual(recorder.selectedTabIds, ["tab-880"])
        XCTAssertEqual(recorder.summonJoinRightTargets.first?.0, chrome)
        XCTAssertEqual(recorder.summonJoinRightTargets.first?.1, anchor)
    }

    func testSummonJoinAllowsInactiveWorkspaceHiddenStateAndExcludesScratchpad() async throws {
        let monitor = NiriGatherFixture.monitor(displayId: 9109)
        let fixture = try NiriGatherFixture(
            prefix: "SummonJoinHidden",
            monitors: [monitor],
            workspaces: [
                .init(name: "1", layoutType: .niri),
                .init(name: "2", layoutType: .niri)
            ]
        )
        defer { fixture.controller.layoutRefreshController.resetState() }

        let ws1 = fixture.workspace("1")
        let ws2 = fixture.workspace("2")
        XCTAssertTrue(fixture.manager.setActiveWorkspace(ws1, on: monitor.id))
        fixture.add([1, 2], to: ws1)
        fixture.add([3, 4], to: ws2)
        _ = fixture.manager.setManagedFocus(fixture.token(1), in: ws1, onMonitor: monitor.id)
        fixture.select(1, in: ws1)
        await WindowAdmissionTestSupport.drainLayoutRefreshes(fixture.controller)

        fixture.manager.setHiddenState(
            HiddenState(proportionalPosition: .zero, referenceMonitorId: monitor.id, reason: .workspaceInactive),
            for: fixture.token(3)
        )
        XCTAssertTrue(fixture.manager.updateScratchpadMembership(fixture.token(4), to: 1, notify: false))

        let choices = fixture.controller.summonJoinWindowChoices(anchorToken: fixture.token(1))
        XCTAssertTrue(choices.contains { $0.token == fixture.token(3) })
        XCTAssertFalse(choices.contains { $0.token == fixture.token(4) })

        let handle3 = try XCTUnwrap(fixture.manager.handle(for: fixture.token(3)))
        let handle4 = try XCTUnwrap(fixture.manager.handle(for: fixture.token(4)))
        XCTAssertEqual(
            fixture.controller.windowActionHandler.summonAndJoinSideColumnOutcome(
                handle: handle3,
                side: .right,
                anchorToken: fixture.token(1),
                anchorWorkspaceId: ws1
            ),
            .summoned
        )
        let rightColumn = try XCTUnwrap(fixture.engine.columns(in: ws1).last)
        XCTAssertEqual(rightColumn.windowNodes.map(\.token), [fixture.token(2), fixture.token(3)])
        XCTAssertEqual(rightColumn.displayMode, .tabbed)
        XCTAssertEqual(
            fixture.controller.windowActionHandler.summonAndJoinSideColumnOutcome(
                handle: handle4,
                side: .right,
                anchorToken: fixture.token(1),
                anchorWorkspaceId: ws1
            ),
            .actionFailed
        )
    }

    func testSummonJoinTriggerIgnoresNonWindowItemsInUnifiedAndModeSearch() throws {
        var dispatchedCommands: [HotkeyCommand] = []
        let fixture = CommandPaletteFocusFixture { environment in
            environment.performCommand = { _, command in
                dispatchedCommands.append(command)
                return .executed
            }
        }
        defer { fixture.cleanup() }

        fixture.controller.settings.commandPalette.unifiedSearch = true
        fixture.controller.settings.commandPalette.searchedModes = [.windows, .commands, .clipboard]
        _ = try fixture.show()
        fixture.palette.searchText = "settings"
        let cmdID = try XCTUnwrap(fixture.palette.commandItems.first?.id)
        for itemID in [
            CommandPaletteSelectionID.command(cmdID),
            .application(.all, "app-id"),
            .file(.results, "file-id"),
            .menu(UUID())
        ] {
            fixture.palette.highlightUnifiedRow(itemID)
            XCTAssertNil(fixture.palette.resolvedSelectionAction(for: .summonJoinLeft))
            XCTAssertNil(fixture.palette.resolvedSelectionAction(for: .summonJoinRight))
        }
        fixture.palette.highlightUnifiedRow(.command(cmdID))
        fixture.palette.selectCurrent(trigger: .summonJoinRight)
        XCTAssertTrue(dispatchedCommands.isEmpty)

        fixture.palette.leaveUnifiedSearch(to: .commands)
        fixture.palette.selectedItemID = .command(cmdID)
        XCTAssertNil(fixture.palette.resolvedSelectionAction(for: .summonJoinLeft))
        XCTAssertNil(fixture.palette.resolvedSelectionAction(for: .summonJoinRight))
    }

    func testFocusedAppQuickActionsRespectExternalFocusAndIgnoreHiddenWorkspaceFocus() throws {
        let monitor = NiriGatherFixture.monitor(displayId: 9110)
        let fixture = try NiriGatherFixture(
            prefix: "ExternalFocus",
            monitors: [monitor],
            workspaces: [
                .init(name: "1", layoutType: .niri),
                .init(name: "2", layoutType: .niri)
            ]
        )
        defer { fixture.controller.layoutRefreshController.resetState() }

        let ws1 = fixture.workspace("1")
        let ws2 = fixture.workspace("2")
        XCTAssertTrue(fixture.manager.setActiveWorkspace(ws1, on: monitor.id))
        let safariToken = WindowToken(pid: 82_001, windowId: 82_101)
        let notesToken = WindowToken(pid: 82_002, windowId: 82_102)
        for token in [safariToken, notesToken] {
            _ = fixture.manager.addWindow(
                WindowAdmissionTestSupport.axRef(for: token),
                pid: token.pid,
                windowId: token.windowId,
                to: ws1
            )
        }
        registerApp(fixture.controller, token: safariToken, name: "Safari", bundleId: "com.apple.Safari")
        registerApp(fixture.controller, token: notesToken, name: "Notes", bundleId: "com.apple.Notes")
        _ = fixture.manager.setManagedFocus(safariToken, in: ws1, onMonitor: monitor.id)

        var closedTokens: [WindowToken] = []
        fixture.controller.commandHandler.closeWindowForQuickAction = { handle in
            closedTokens.append(handle.id)
            return true
        }
        XCTAssertTrue(fixture.manager.recordExternalFocus(pid: notesToken.pid, windowId: notesToken.windowId))
        fixture.controller.commandHandler.frontmostAppPidProvider = { notesToken.pid }
        XCTAssertEqual(
            fixture.controller.commandHandler.performCommand(.windowQuickAction(.closeFocusedAppWindows)),
            .executed
        )
        XCTAssertEqual(closedTokens, [notesToken])

        _ = fixture.manager.setManagedFocus(safariToken, in: ws1, onMonitor: monitor.id)
        XCTAssertTrue(fixture.manager.setActiveWorkspace(ws2, on: monitor.id))
        fixture.controller.commandHandler.frontmostAppPidProvider = { ProcessInfo.processInfo.processIdentifier }
        XCTAssertEqual(
            fixture.controller.commandHandler.performCommand(.windowQuickAction(.closeFocusedAppWindows)),
            .notFound
        )
    }

    func testWindowQuickActionPickersHandleDuplicateTitlesWithoutIndexShift() {
        let appChoices = [
            WindowQuickActionAppChoice(
                displayName: "Notes",
                bundleId: "com.example.notes.one",
                pid: 901,
                windowCount: 2
            ),
            WindowQuickActionAppChoice(
                displayName: "Notes",
                bundleId: "com.example.notes.two",
                pid: 902,
                windowCount: 2
            ),
            WindowQuickActionAppChoice(displayName: "Safari", bundleId: "com.apple.Safari", pid: 903, windowCount: 1)
        ]
        let appPicker = WindowQuickActionPrompt.makeAppPicker(title: "Apps", choices: appChoices)
        XCTAssertEqual(appPicker.numberOfItems, 3)
        XCTAssertEqual(appPicker.itemTitle(at: 0), "Notes (2 windows) — com.example.notes.one")
        XCTAssertEqual(appPicker.itemTitle(at: 1), "Notes (2 windows) — com.example.notes.two")
        XCTAssertEqual(appPicker.itemTitle(at: 2), "Safari (1 window)")
        for index in appChoices.indices {
            appPicker.selectItem(at: index)
            XCTAssertEqual(WindowQuickActionPrompt.selectedChoice(from: appPicker, in: appChoices), appChoices[index])
        }

        let windowChoices = [
            WindowQuickActionWindowChoice(
                token: WindowToken(pid: 911, windowId: 1001),
                title: "README",
                appName: "Editor",
                workspaceName: "1"
            ),
            WindowQuickActionWindowChoice(
                token: WindowToken(pid: 912, windowId: 1002),
                title: "README",
                appName: "Editor",
                workspaceName: "1"
            ),
            WindowQuickActionWindowChoice(
                token: WindowToken(pid: 913, windowId: 1003),
                title: "Notes",
                appName: "Notes",
                workspaceName: "2"
            )
        ]
        let windowPicker = WindowQuickActionPrompt.makeWindowPicker(title: "Windows", choices: windowChoices)
        XCTAssertEqual(windowPicker.numberOfItems, 3)
        XCTAssertEqual(windowPicker.itemTitle(at: 0), "Editor — README [1] (#1001)")
        XCTAssertEqual(windowPicker.itemTitle(at: 1), "Editor — README [1] (#1002)")
        XCTAssertEqual(windowPicker.itemTitle(at: 2), "Notes — Notes [2]")
        for index in windowChoices.indices {
            windowPicker.selectItem(at: index)
            XCTAssertEqual(
                WindowQuickActionPrompt.selectedChoice(from: windowPicker, in: windowChoices),
                windowChoices[index]
            )
        }
    }

    func testGatherAndSummonChoicesUseDeterministicNiriOrder() async throws {
        let monitor = NiriGatherFixture.monitor(displayId: 9111)
        let fixture = try NiriGatherFixture(
            prefix: "DeterministicOrder",
            monitors: [monitor],
            workspaces: [
                .init(name: "1", layoutType: .niri),
                .init(name: "2", layoutType: .niri)
            ]
        )
        defer { fixture.controller.layoutRefreshController.resetState() }

        let ws1 = fixture.workspace("1")
        let ws2 = fixture.workspace("2")
        XCTAssertTrue(fixture.manager.setActiveWorkspace(ws1, on: monitor.id))
        fixture.add([1, 2, 3], to: ws1)
        fixture.add([4, 5, 6], to: ws2)
        for id in [2, 3, 5, 6] {
            registerApp(
                fixture.controller,
                token: fixture.token(id),
                name: "Finder",
                bundleId: WMController.finderBundleID
            )
        }
        registerApp(fixture.controller, token: fixture.token(1), name: "Terminal", bundleId: "com.apple.Terminal")
        registerApp(fixture.controller, token: fixture.token(4), name: "Notes", bundleId: "com.apple.Notes")
        fixture.select(1, in: ws1)
        await WindowAdmissionTestSupport.drainLayoutRefreshes(fixture.controller)

        let summonChoices = fixture.controller.summonJoinWindowChoices(anchorToken: fixture.token(1))
        XCTAssertEqual(summonChoices.map(\.token), [2, 3, 4, 5, 6].map(fixture.token))

        XCTAssertEqual(
            fixture.controller.commandHandler.performCommand(.windowQuickAction(.gatherFinderWindows)),
            .executed
        )
        XCTAssertEqual(fixture.layout(ws1), [[1], [2, 3, 5, 6]])
    }

    func testSummonAndJoinCommitsFocusFalsePreservesSelectionAndViewport() async throws {
        let monitor = NiriGatherFixture.monitor(displayId: 9112)
        let fixture = try NiriGatherFixture(
            prefix: "CommitsFocusFalse",
            monitors: [monitor],
            workspaces: [
                .init(name: "1", layoutType: .niri),
                .init(name: "2", layoutType: .niri)
            ]
        )
        defer { fixture.controller.layoutRefreshController.resetState() }

        let ws1 = fixture.workspace("1")
        let ws2 = fixture.workspace("2")
        XCTAssertTrue(fixture.manager.setActiveWorkspace(ws1, on: monitor.id))
        fixture.add([1, 2, 3], to: ws1)
        fixture.add([4, 5], to: ws2)
        _ = fixture.manager.setManagedFocus(fixture.token(2), in: ws1, onMonitor: monitor.id)
        fixture.select(2, in: ws1)
        await WindowAdmissionTestSupport.drainLayoutRefreshes(fixture.controller)
        let anchorNodeId = try XCTUnwrap(fixture.node(2, in: ws1)?.id)

        let handle4 = try XCTUnwrap(fixture.manager.handle(for: fixture.token(4)))
        XCTAssertEqual(
            fixture.controller.windowActionHandler.summonAndJoinSideColumnOutcome(
                handle: handle4,
                side: .right,
                anchorToken: fixture.token(2),
                anchorWorkspaceId: ws1,
                options: .init(commitsFocus: false)
            ),
            .summoned
        )
        XCTAssertEqual(fixture.manager.niriViewportState(for: ws1).selectedNodeId, anchorNodeId)
        XCTAssertEqual(fixture.manager.lastFocusedToken(in: ws1), fixture.token(2))

        XCTAssertEqual(
            fixture.controller.windowActionHandler.summonAndJoinSideColumnOutcome(
                handle: try XCTUnwrap(fixture.manager.handle(for: fixture.token(3))),
                side: .right,
                anchorToken: fixture.token(2),
                anchorWorkspaceId: ws1,
                options: .init(commitsFocus: false)
            ),
            .summoned
        )
        let rightColumn = try XCTUnwrap(fixture.engine.columns(in: ws1).last)
        XCTAssertEqual(rightColumn.activeWindow?.token, fixture.token(3))
        XCTAssertEqual(rightColumn.windowNodes.map(\.isHiddenInTabbedMode), [false, true])
        XCTAssertEqual(fixture.manager.niriViewportState(for: ws1).selectedNodeId, anchorNodeId)
        XCTAssertEqual(fixture.manager.lastFocusedToken(in: ws1), fixture.token(2))

        XCTAssertEqual(
            fixture.controller.windowActionHandler.summonAndJoinSideColumnOutcome(
                handle: try XCTUnwrap(fixture.manager.handle(for: fixture.token(5))),
                side: .left,
                anchorToken: fixture.token(1),
                anchorWorkspaceId: ws1,
                options: .init(commitsFocus: false)
            ),
            .summoned
        )
        let anchor2ColIdx = try XCTUnwrap(
            fixture.engine.columns(in: ws1).firstIndex { $0.windowNodes.contains { $0.token == fixture.token(2) } }
        )
        XCTAssertEqual(fixture.manager.niriViewportState(for: ws1).selectedNodeId, anchorNodeId)
        XCTAssertEqual(fixture.manager.niriViewportState(for: ws1).activeColumnIndex, anchor2ColIdx)
        XCTAssertEqual(fixture.manager.lastFocusedToken(in: ws1), fixture.token(2))

        // Finding 4A: when preserved selection is the active tab of the destination column, joining another tab
        // in that column with commitsFocus=false must keep the preserved selection visible (not hidden).
        fixture.manager.withEngineMutationScope {
            if let node3 = fixture.node(3, in: ws1) {
                fixture.engine.activateWindow(node3.id, in: ws1)
            }
        }
        fixture.select(3, in: ws1)
        let node3Id = try XCTUnwrap(fixture.node(3, in: ws1)?.id)
        XCTAssertEqual(
            fixture.controller.windowActionHandler.summonAndJoinSideColumnOutcome(
                handle: handle4,
                side: .right,
                anchorToken: fixture.token(2),
                anchorWorkspaceId: ws1,
                options: .init(commitsFocus: false)
            ),
            .summoned
        )
        XCTAssertEqual(fixture.manager.niriViewportState(for: ws1).selectedNodeId, node3Id)
        XCTAssertEqual(fixture.node(3, in: ws1)?.isHiddenInTabbedMode, false)
        XCTAssertEqual(fixture.node(4, in: ws1)?.isHiddenInTabbedMode, true)
    }

    func testSummonAndJoinCommitsFocusFalseDoesNotFabricateAbsentRememberedFocus() async throws {
        let monitor = NiriGatherFixture.monitor(displayId: 9115)
        let fixture = try NiriGatherFixture(
            prefix: "AbsentFocusPreserve",
            monitors: [monitor],
            workspaces: [
                .init(name: "1", layoutType: .niri),
                .init(name: "2", layoutType: .niri)
            ]
        )
        defer { fixture.controller.layoutRefreshController.resetState() }

        let ws1 = fixture.workspace("1")
        let ws2 = fixture.workspace("2")
        XCTAssertTrue(fixture.manager.setActiveWorkspace(ws1, on: monitor.id))
        fixture.add([1], to: ws1)
        fixture.add([2, 3], to: ws2)
        fixture.select(1, in: ws1)
        await WindowAdmissionTestSupport.drainLayoutRefreshes(fixture.controller)
        fixture.manager.forgetRememberedFocus(in: ws1)
        fixture.manager.forgetRememberedFocus(in: ws2)
        XCTAssertNil(fixture.manager.lastFocusedToken(in: ws1))
        XCTAssertNil(fixture.manager.focusSessionSnapshot.lastFocusedByWorkspace[ws1])
        XCTAssertNil(fixture.manager.lastFocusedToken(in: ws2))
        XCTAssertNil(fixture.manager.focusSessionSnapshot.lastFocusedByWorkspace[ws2])

        let handle2 = try XCTUnwrap(fixture.manager.handle(for: fixture.token(2)))
        XCTAssertEqual(
            fixture.controller.windowActionHandler.summonAndJoinSideColumnOutcome(
                handle: handle2,
                side: .left,
                anchorToken: fixture.token(1),
                anchorWorkspaceId: ws1,
                options: .init(commitsFocus: false)
            ),
            .summoned
        )
        XCTAssertEqual(fixture.layout(ws1), [[2], [1]])
        XCTAssertEqual(fixture.layout(ws2), [[3]])
        XCTAssertNil(fixture.manager.lastFocusedToken(in: ws1))
        XCTAssertNil(fixture.manager.focusSessionSnapshot.lastFocusedByWorkspace[ws1])
        XCTAssertNil(fixture.manager.lastFocusedToken(in: ws2))
        XCTAssertNil(fixture.manager.focusSessionSnapshot.lastFocusedByWorkspace[ws2])
    }

    func testCrossWorkspaceSummonJoinFailureReturnsActionFailedAndRollsBack() async throws {
        let monitor = NiriGatherFixture.monitor(displayId: 9113)
        let fixture = try NiriGatherFixture(
            prefix: "JoinRollback",
            monitors: [monitor],
            workspaces: [
                .init(name: "1", layoutType: .niri),
                .init(name: "2", layoutType: .niri)
            ]
        )
        defer { fixture.controller.layoutRefreshController.resetState() }

        let ws1 = fixture.workspace("1")
        let ws2 = fixture.workspace("2")
        XCTAssertTrue(fixture.manager.setActiveWorkspace(ws1, on: monitor.id))
        fixture.add([1, 2], to: ws1)
        fixture.add([3, 4, 5], to: ws2)
        let floatSrc = WindowToken(pid: 73_906, windowId: 73_906)
        _ = fixture.manager.addWindow(
            WindowAdmissionTestSupport.axRef(for: floatSrc),
            pid: floatSrc.pid,
            windowId: floatSrc.windowId,
            to: ws2,
            mode: .floating
        )
        fixture.stack(4, onto: 3, in: ws2)
        fixture.manager.withEngineMutationScope {
            if let sourceCol0 = fixture.engine.columns(in: ws2).first {
                sourceCol0.displayMode = .tabbed
                sourceCol0.setActiveTileIdx(0)
                fixture.engine.updateTabbedColumnVisibility(column: sourceCol0)
            }
            fixture.node(3, in: ws2)?.height = .fixed(240)
            fixture.node(3, in: ws2)?.sizingMode = .maximized
        }
        _ = fixture.manager.setManagedFocus(fixture.token(5), in: ws2, onMonitor: monitor.id)
        fixture.select(5, in: ws2)
        _ = fixture.manager.applySessionPatch(.init(
            workspaceId: ws2, viewportState: nil,
            rememberedFocusToken: fixture.token(3), plannedSeq: fixture.manager.worldSeq
        ))
        _ = fixture.manager.applySessionPatch(.init(
            workspaceId: ws2, viewportState: nil,
            rememberedFocusToken: floatSrc, plannedSeq: fixture.manager.worldSeq
        ))
        _ = fixture.manager.setManagedFocus(fixture.token(1), in: ws1, onMonitor: monitor.id)
        fixture.select(1, in: ws1)
        await WindowAdmissionTestSupport.drainLayoutRefreshes(fixture.controller)

        let anchorNodeId = try XCTUnwrap(fixture.node(1, in: ws1)?.id)
        let ws2SelectedId = try XCTUnwrap(fixture.node(5, in: ws2)?.id)
        fixture.manager.withNiriViewportState(for: ws2) { state in
            state.viewOffset = 123
            state.preservesGestureOffset = true
            state.explicitlyAlignedNodeId = ws2SelectedId
            state.activatePrevColumnOnRemoval = 42
        }
        fixture.manager.withNiriViewportState(for: ws1) { state in
            state.viewOffset = 77
            state.preservesGestureOffset = true
            state.explicitlyAlignedNodeId = anchorNodeId
            state.activatePrevColumnOnRemoval = 19
        }

        let expectedWs2Viewport = fixture.manager.niriViewportState(for: ws2)
        let expectedWs1Viewport = fixture.manager.niriViewportState(for: ws1)
        XCTAssertEqual(fixture.manager.lastFocusedToken(in: ws2), fixture.token(3))
        XCTAssertEqual(fixture.manager.lastFloatingFocusedToken(in: ws2), floatSrc)
        XCTAssertEqual(fixture.manager.focusSessionSnapshot.lastFocusedByWorkspace[ws2], fixture.token(5))

        fixture.controller.windowActionHandler.joinTargetIntoSideColumnOverride = { _, _ in false }
        let handle3 = try XCTUnwrap(fixture.manager.handle(for: fixture.token(3)))
        XCTAssertEqual(
            fixture.controller.windowActionHandler.summonAndJoinSideColumnOutcome(
                handle: handle3,
                side: .right,
                anchorToken: fixture.token(1),
                anchorWorkspaceId: ws1
            ),
            .actionFailed
        )
        XCTAssertEqual(fixture.manager.workspace(for: fixture.token(3)), ws2)
        XCTAssertEqual(fixture.layout(ws2), [[3, 4], [5]])
        let restoredCol0 = try XCTUnwrap(fixture.engine.columns(in: ws2).first)
        XCTAssertEqual(restoredCol0.displayMode, .tabbed)
        XCTAssertEqual(restoredCol0.activeWindow?.token, fixture.token(3))
        XCTAssertEqual(restoredCol0.windowNodes.map(\.isHiddenInTabbedMode), [false, true])
        XCTAssertEqual(fixture.node(3, in: ws2)?.height, .fixed(240))
        XCTAssertEqual(fixture.node(3, in: ws2)?.sizingMode, .maximized)
        let actualWs2Viewport = fixture.manager.niriViewportState(for: ws2)
        XCTAssertEqual(actualWs2Viewport, expectedWs2Viewport)
        XCTAssertTrue(actualWs2Viewport.preservesGestureOffset)
        XCTAssertEqual(actualWs2Viewport.explicitlyAlignedNodeId, ws2SelectedId)
        XCTAssertEqual(actualWs2Viewport.activatePrevColumnOnRemoval, 42)
        XCTAssertEqual(fixture.manager.lastFocusedToken(in: ws2), fixture.token(3))
        XCTAssertEqual(fixture.manager.lastFloatingFocusedToken(in: ws2), floatSrc)
        XCTAssertEqual(fixture.manager.focusSessionSnapshot.lastFocusedByWorkspace[ws2], fixture.token(5))
        XCTAssertEqual(fixture.layout(ws1), [[1], [2]])
        let actualWs1Viewport = fixture.manager.niriViewportState(for: ws1)
        XCTAssertEqual(actualWs1Viewport, expectedWs1Viewport)
        XCTAssertTrue(actualWs1Viewport.preservesGestureOffset)
        XCTAssertEqual(actualWs1Viewport.explicitlyAlignedNodeId, anchorNodeId)
        XCTAssertEqual(actualWs1Viewport.activatePrevColumnOnRemoval, 19)
        XCTAssertEqual(fixture.manager.lastFocusedToken(in: ws1), fixture.token(1))
    }

    func testFocusPreservingTransferRepairsModeFallbackWithoutOverwritingLastFocus() async throws {
        let monitor = NiriGatherFixture.monitor(displayId: 9121)
        let fixture = try NiriGatherFixture(
            prefix: "FocusPreservingTransfer",
            monitors: [monitor],
            workspaces: [
                .init(name: "1", layoutType: .niri),
                .init(name: "2", layoutType: .niri)
            ]
        )
        defer { fixture.controller.layoutRefreshController.resetState() }

        let ws1 = fixture.workspace("1")
        let ws2 = fixture.workspace("2")
        XCTAssertTrue(fixture.manager.setActiveWorkspace(ws1, on: monitor.id))
        fixture.add([1, 2], to: ws1)
        fixture.add([3, 4], to: ws2)
        let floatSrc = WindowToken(pid: 73_921, windowId: 73_921)
        let floatOther = WindowToken(pid: 73_922, windowId: 73_922)
        for token in [floatSrc, floatOther] {
            _ = fixture.manager.addWindow(
                WindowAdmissionTestSupport.axRef(for: token),
                pid: token.pid,
                windowId: token.windowId,
                to: ws2,
                mode: .floating
            )
        }
        _ = fixture.manager.applySessionPatch(.init(
            workspaceId: ws2, viewportState: nil,
            rememberedFocusToken: fixture.token(3), plannedSeq: fixture.manager.worldSeq
        ))
        _ = fixture.manager.rememberFocus(floatSrc, in: ws2)
        _ = fixture.manager.setManagedFocus(fixture.token(1), in: ws1, onMonitor: monitor.id)
        fixture.select(1, in: ws1)
        await WindowAdmissionTestSupport.drainLayoutRefreshes(fixture.controller)

        let handle3 = try XCTUnwrap(fixture.manager.handle(for: fixture.token(3)))
        XCTAssertEqual(
            fixture.controller.windowActionHandler.summonAndJoinSideColumnOutcome(
                handle: handle3,
                side: .right,
                anchorToken: fixture.token(1),
                anchorWorkspaceId: ws1,
                options: .init(commitsFocus: false)
            ),
            .summoned
        )
        XCTAssertEqual(fixture.layout(ws1), [[1], [2, 3]])
        XCTAssertEqual(fixture.layout(ws2), [[4]])
        XCTAssertEqual(fixture.manager.focusSessionSnapshot.lastFocusedByWorkspace[ws2], floatSrc)
        XCTAssertEqual(fixture.manager.lastFloatingFocusedToken(in: ws2), floatSrc)
        XCTAssertEqual(fixture.manager.lastFocusedToken(in: ws2), fixture.token(4))

        _ = fixture.manager.applySessionPatch(.init(
            workspaceId: ws2, viewportState: nil,
            rememberedFocusToken: floatSrc, plannedSeq: fixture.manager.worldSeq
        ))
        _ = fixture.manager.rememberFocus(fixture.token(4), in: ws2)
        let floatSrcHandle = try XCTUnwrap(fixture.manager.handle(for: floatSrc))
        let moveOutcome = fixture.controller.workspaceNavigationHandler.moveWindow(
            handle: floatSrcHandle,
            toWorkspaceId: ws1,
            focusUpdate: .sourceOnly
        )
        guard case .changed = moveOutcome else {
            XCTFail("Expected floating source transfer to succeed")
            return
        }
        XCTAssertEqual(fixture.manager.focusSessionSnapshot.lastFocusedByWorkspace[ws2], fixture.token(4))
        XCTAssertEqual(fixture.manager.lastFocusedToken(in: ws2), fixture.token(4))
        XCTAssertEqual(fixture.manager.lastFloatingFocusedToken(in: ws2), floatOther)
    }

    func testCrossWorkspaceSummonJoinFailureFromDwindleRollsBackTopologyAndStack() async throws {
        let monitor = NiriGatherFixture.monitor(displayId: 9120)
        let fixture = try NiriGatherFixture(
            prefix: "DwindleJoinRollback",
            monitors: [monitor],
            workspaces: [
                .init(name: "1", layoutType: .niri),
                .init(name: "2", layoutType: .dwindle)
            ]
        )
        defer { fixture.controller.layoutRefreshController.resetState() }

        let ws1 = fixture.workspace("1")
        let ws2 = fixture.workspace("2")
        let dwindleEngine = try XCTUnwrap(fixture.controller.dwindleEngine)
        XCTAssertTrue(fixture.manager.setActiveWorkspace(ws1, on: monitor.id))
        fixture.add([1, 2], to: ws1)
        fixture.add([3, 4, 5], to: ws2)

        let (maybeSnapshot, maybeActiveMember): (DwindleLayoutSnapshot?, WindowToken?) =
            fixture.manager.withEngineMutationScope(in: ws2) {
                XCTAssertTrue(dwindleEngine.groupWindow(fixture.token(4), into: fixture.token(3), in: ws2))
                if let root = dwindleEngine.root(for: ws2), let orientation = root.splitOrientation {
                    root.kind = .split(orientation: orientation, ratio: 0.37)
                } else {
                    XCTFail("Expected split root in Dwindle source workspace")
                }
                _ = dwindleEngine.activateWindow(fixture.token(3), in: ws2)
                let activeMember = dwindleEngine.findNode(for: fixture.token(3), in: ws2)?.tile?.activeToken
                XCTAssertTrue(dwindleEngine.setPreselection(.down, in: ws2))
                dwindleEngine.setSelectedNode(dwindleEngine.findNode(for: fixture.token(5), in: ws2), in: ws2)

                // Seed non-empty undo and redo stacks on both engines while keeping ws1/ws2 in exact target states.
                if let niriRoot = fixture.engine.root(for: ws1),
                   let col1 = fixture.engine.columns(in: ws1).last,
                   let snap0 = fixture.engine.layoutSnapshot(in: ws1, focused: fixture.token(1))
                {
                    niriRoot.insertChild(col1, at: 0)
                    fixture.engine.recordLayoutChange(in: ws1, since: snap0)
                    if let snap1 = fixture.engine.layoutSnapshot(in: ws1, focused: fixture.token(1)) {
                        niriRoot.insertChild(col1, at: 1)
                        fixture.engine.recordLayoutChange(in: ws1, since: snap1)
                    }
                    if let snap2 = fixture.engine.layoutSnapshot(in: ws1, focused: fixture.token(1)) {
                        niriRoot.insertChild(col1, at: 0)
                        fixture.engine.recordLayoutChange(in: ws1, since: snap2)
                    }
                    XCTAssertNotNil(fixture.engine.stepLayoutHistory(.undo, in: ws1, focused: fixture.token(1)))
                }

                let desiredSnapshot = dwindleEngine.layoutSnapshot(in: ws2)
                if let desired = desiredSnapshot {
                    XCTAssertTrue(dwindleEngine.setPreselection(.left, in: ws2))
                    if let leftSnap = dwindleEngine.layoutSnapshot(in: ws2) {
                        _ = dwindleEngine.setPreselection(.down, in: ws2)
                        dwindleEngine.recordLayoutChange(in: ws2, since: leftSnap)
                        XCTAssertTrue(dwindleEngine.setPreselection(.up, in: ws2))
                        dwindleEngine.recordLayoutChange(in: ws2, since: desired)
                        XCTAssertNotNil(dwindleEngine.stepLayoutHistory(.undo, in: ws2))
                    }
                }
                return (dwindleEngine.layoutSnapshot(in: ws2), activeMember)
            }
        let expectedSnapshot = try XCTUnwrap(maybeSnapshot)
        let expectedActiveMember = try XCTUnwrap(maybeActiveMember)

        _ = fixture.manager.setManagedFocus(fixture.token(5), in: ws2, onMonitor: monitor.id)
        _ = fixture.manager.applySessionPatch(.init(
            workspaceId: ws2, viewportState: nil,
            rememberedFocusToken: fixture.token(3), plannedSeq: fixture.manager.worldSeq
        ))
        _ = fixture.manager.setManagedFocus(fixture.token(1), in: ws1, onMonitor: monitor.id)
        fixture.select(1, in: ws1)
        await WindowAdmissionTestSupport.drainLayoutRefreshes(fixture.controller)

        let niriCountsBefore = fixture.engine.layoutHistoryCounts(in: ws1)
        let dwindleCountsBefore = dwindleEngine.layoutHistoryCounts(in: ws2)
        XCTAssertGreaterThan(niriCountsBefore.undo, 0)
        XCTAssertGreaterThan(niriCountsBefore.redo, 0)
        XCTAssertGreaterThan(dwindleCountsBefore.undo, 0)
        XCTAssertGreaterThan(dwindleCountsBefore.redo, 0)

        let anchorNodeId = try XCTUnwrap(fixture.node(1, in: ws1)?.id)
        fixture.manager.withNiriViewportState(for: ws1) { state in
            state.viewOffset = 77
            state.preservesGestureOffset = true
            state.explicitlyAlignedNodeId = anchorNodeId
            state.activatePrevColumnOnRemoval = 19
        }
        let expectedWs1Viewport = fixture.manager.niriViewportState(for: ws1)

        fixture.controller.windowActionHandler.joinTargetIntoSideColumnOverride = { _, _ in false }
        let handle3 = try XCTUnwrap(fixture.manager.handle(for: fixture.token(3)))
        XCTAssertEqual(
            fixture.controller.windowActionHandler.summonAndJoinSideColumnOutcome(
                handle: handle3,
                side: .right,
                anchorToken: fixture.token(1),
                anchorWorkspaceId: ws1
            ),
            .actionFailed
        )

        XCTAssertEqual(fixture.manager.workspace(for: fixture.token(3)), ws2)
        let afterRoot = try XCTUnwrap(dwindleEngine.root(for: ws2))
        XCTAssertTrue(expectedSnapshot.matches(afterRoot))
        XCTAssertEqual(afterRoot.splitRatio, 0.37)
        let restoredTile = try XCTUnwrap(dwindleEngine.findNode(for: fixture.token(3), in: ws2)?.tile)
        XCTAssertEqual(restoredTile.members.map(\.token), [fixture.token(3), fixture.token(4)])
        XCTAssertEqual(restoredTile.activeToken, expectedActiveMember)
        XCTAssertEqual(dwindleEngine.selectedNode(in: ws2)?.windowToken, fixture.token(5))
        XCTAssertEqual(dwindleEngine.existingState(for: ws2)?.preselection, .down)
        XCTAssertEqual(fixture.manager.lastFocusedToken(in: ws2), fixture.token(3))
        XCTAssertEqual(fixture.manager.focusSessionSnapshot.lastFocusedByWorkspace[ws2], fixture.token(5))
        XCTAssertEqual(fixture.manager.niriViewportState(for: ws1), expectedWs1Viewport)
        XCTAssertEqual(fixture.layout(ws1), [[1], [2]])
        XCTAssertEqual(fixture.engine.layoutHistoryCounts(in: ws1).undo, niriCountsBefore.undo)
        XCTAssertEqual(fixture.engine.layoutHistoryCounts(in: ws1).redo, niriCountsBefore.redo)
        XCTAssertEqual(dwindleEngine.layoutHistoryCounts(in: ws2).undo, dwindleCountsBefore.undo)
        XCTAssertEqual(dwindleEngine.layoutHistoryCounts(in: ws2).redo, dwindleCountsBefore.redo)

        fixture.controller.windowActionHandler.joinTargetIntoSideColumnOverride = nil
        XCTAssertEqual(
            fixture.controller.windowActionHandler.summonAndJoinSideColumnOutcome(
                handle: handle3,
                side: .right,
                anchorToken: fixture.token(1),
                anchorWorkspaceId: ws1
            ),
            .summoned
        )
        XCTAssertEqual(fixture.layout(ws1), [[1], [2, 3]])
        XCTAssertEqual(fixture.engine.layoutHistoryCounts(in: ws1).undo, niriCountsBefore.undo + 1)
        XCTAssertEqual(fixture.engine.layoutHistoryCounts(in: ws1).redo, 0)
        XCTAssertEqual(dwindleEngine.layoutHistoryCounts(in: ws2).undo, dwindleCountsBefore.undo + 1)
        XCTAssertEqual(dwindleEngine.layoutHistoryCounts(in: ws2).redo, 0)
        XCTAssertTrue(fixture.engine.hasForeignLayoutHistory(.undo, in: ws1))
    }

    func testRollbackRestoresDurableColumnIndexAcrossSuppressedColumnAndReportsReversalFailure() async throws {
        let monitor = NiriGatherFixture.monitor(displayId: 9119)
        let fixture = try NiriGatherFixture(
            prefix: "JoinDurableRollback",
            monitors: [monitor],
            workspaces: [
                .init(name: "1", layoutType: .niri),
                .init(name: "2", layoutType: .niri)
            ]
        )
        defer { fixture.controller.layoutRefreshController.resetState() }

        let ws1 = fixture.workspace("1")
        let ws2 = fixture.workspace("2")
        XCTAssertTrue(fixture.manager.setActiveWorkspace(ws1, on: monitor.id))
        fixture.add([1, 2], to: ws1)
        fixture.add([6, 3, 5], to: ws2)
        XCTAssertTrue(fixture.manager.setWindowMinimized(true, token: fixture.token(6)))
        _ = fixture.manager.setManagedFocus(fixture.token(1), in: ws1, onMonitor: monitor.id)
        fixture.select(1, in: ws1)
        await WindowAdmissionTestSupport.drainLayoutRefreshes(fixture.controller)

        fixture.controller.windowActionHandler.joinTargetIntoSideColumnOverride = { _, _ in false }
        let handle3 = try XCTUnwrap(fixture.manager.handle(for: fixture.token(3)))
        XCTAssertEqual(
            fixture.controller.windowActionHandler.summonAndJoinSideColumnOutcome(
                handle: handle3,
                side: .right,
                anchorToken: fixture.token(1),
                anchorWorkspaceId: ws1
            ),
            .actionFailed
        )
        XCTAssertEqual(fixture.layout(ws2), [[6], [3], [5]])

        let entry3 = try XCTUnwrap(fixture.manager.entry(for: fixture.token(3)))
        let target = WindowActionHandler.SummonJoinTarget(
            liveHandle: handle3, targetEntry: entry3, engine: fixture.engine, adjacentColumn: nil
        )
        let request = WindowActionHandler.SummonJoinExecutionRequest(
            controller: fixture.controller, side: .right, anchorToken: fixture.token(1),
            anchorWorkspaceId: ws1, options: .init()
        )
        let snapshot = fixture.controller.windowActionHandler.captureSummonJoinSnapshot(
            target: target,
            request: request
        )
        _ = fixture.manager.removeWindow(pid: fixture.token(3).pid, windowId: fixture.token(3).windowId)
        XCTAssertFalse(
            fixture.controller.windowActionHandler.rollbackFailedCrossWorkspaceJoin(
                target: target, request: request, snapshot: snapshot
            )
        )
    }

    func testCrossMonitorSummonAndJoinRelayoutsBothMonitors() async throws {
        let monitorA = NiriGatherFixture.monitor(displayId: 9116, x: 0, width: 1_200, height: 800)
        let monitorB = NiriGatherFixture.monitor(displayId: 9117, x: 1_200, width: 1_200, height: 800)
        let fixture = try NiriGatherFixture(
            prefix: "CrossMonitorRelayout",
            monitors: [monitorA, monitorB],
            workspaces: [
                .init(name: "1", layoutType: .niri, monitor: monitorA),
                .init(name: "2", layoutType: .niri, monitor: monitorB)
            ]
        )
        defer { fixture.controller.layoutRefreshController.resetState() }

        let ws1 = fixture.workspace("1")
        let ws2 = fixture.workspace("2")
        XCTAssertTrue(fixture.manager.setActiveWorkspace(ws1, on: monitorA.id))
        XCTAssertTrue(fixture.manager.setActiveWorkspace(ws2, on: monitorB.id))
        fixture.add([1, 2], to: ws1)
        fixture.add([3, 4, 5], to: ws2)
        _ = fixture.manager.setManagedFocus(fixture.token(1), in: ws1, onMonitor: monitorA.id)
        fixture.select(1, in: ws1)
        await WindowAdmissionTestSupport.drainLayoutRefreshes(fixture.controller)

        let anchorNodeId = try XCTUnwrap(fixture.node(1, in: ws1)?.id)
        let initialFrame5 = try XCTUnwrap(fixture.node(5, in: ws2)?.frame)
        let handle3 = try XCTUnwrap(fixture.manager.handle(for: fixture.token(3)))
        XCTAssertEqual(
            fixture.controller.windowActionHandler.summonAndJoinSideColumnOutcome(
                handle: handle3,
                side: .right,
                anchorToken: fixture.token(1),
                anchorWorkspaceId: ws1,
                options: .init(commitsFocus: false)
            ),
            .summoned
        )
        await WindowAdmissionTestSupport.drainLayoutRefreshes(fixture.controller)

        XCTAssertEqual(fixture.layout(ws1), [[1], [2, 3]])
        XCTAssertEqual(fixture.layout(ws2), [[4], [5]])
        XCTAssertEqual(fixture.manager.niriViewportState(for: ws1).selectedNodeId, anchorNodeId)
        XCTAssertEqual(fixture.manager.lastFocusedToken(in: ws1), fixture.token(1))
        let midFrame5 = try XCTUnwrap(fixture.node(5, in: ws2)?.frame)
        XCTAssertLessThan(midFrame5.minX, initialFrame5.minX)

        let handle4 = try XCTUnwrap(fixture.manager.handle(for: fixture.token(4)))
        XCTAssertEqual(
            fixture.controller.windowActionHandler.summonAndJoinSideColumnOutcome(
                handle: handle4,
                side: .right,
                anchorToken: fixture.token(1),
                anchorWorkspaceId: ws1,
                options: .init(commitsFocus: true)
            ),
            .summoned
        )
        await WindowAdmissionTestSupport.drainLayoutRefreshes(fixture.controller)

        XCTAssertEqual(fixture.layout(ws1), [[1], [2, 3, 4]])
        XCTAssertEqual(fixture.layout(ws2), [[5]])
        let finalFrame5 = try XCTUnwrap(fixture.node(5, in: ws2)?.frame)
        XCTAssertLessThan(finalFrame5.minX, midFrame5.minX)
        XCTAssertGreaterThan(finalFrame5.width, midFrame5.width)
    }

    func testCrossWorkspaceSummonJoinPreservesSurvivingSourceActiveTabAndVisibility() async throws {
        let monitor = NiriGatherFixture.monitor(displayId: 9122)
        let fixture = try NiriGatherFixture(
            prefix: "SurvivingSourceTabs",
            monitors: [monitor],
            workspaces: [
                .init(name: "1", layoutType: .niri),
                .init(name: "2", layoutType: .niri)
            ]
        )
        defer { fixture.controller.layoutRefreshController.resetState() }

        let ws1 = fixture.workspace("1")
        let ws2 = fixture.workspace("2")
        XCTAssertTrue(fixture.manager.setActiveWorkspace(ws1, on: monitor.id))
        fixture.add([1, 2], to: ws1)
        fixture.add([3, 4, 5, 6], to: ws2)
        fixture.stack(4, onto: 3, in: ws2)
        fixture.stack(5, onto: 4, in: ws2)
        fixture.manager.withEngineMutationScope(in: ws2) {
            if let sourceCol0 = fixture.engine.columns(in: ws2).first {
                sourceCol0.displayMode = .tabbed
                sourceCol0.setActiveTileIdx(1)
                fixture.engine.updateTabbedColumnVisibility(column: sourceCol0)
            }
        }
        _ = fixture.manager.setManagedFocus(fixture.token(1), in: ws1, onMonitor: monitor.id)
        fixture.select(1, in: ws1)
        await WindowAdmissionTestSupport.drainLayoutRefreshes(fixture.controller)

        let sourceColInitial = try XCTUnwrap(fixture.engine.columns(in: ws2).first)
        XCTAssertEqual(sourceColInitial.activeWindow?.token, fixture.token(4))
        XCTAssertEqual(sourceColInitial.windowNodes.map(\.isHiddenInTabbedMode), [true, false, true])

        let handle3 = try XCTUnwrap(fixture.manager.handle(for: fixture.token(3)))
        XCTAssertEqual(
            fixture.controller.windowActionHandler.summonAndJoinSideColumnOutcome(
                handle: handle3,
                side: .right,
                anchorToken: fixture.token(1),
                anchorWorkspaceId: ws1,
                options: .init(commitsFocus: false)
            ),
            .summoned
        )
        XCTAssertEqual(fixture.layout(ws1), [[1], [2, 3]])
        XCTAssertEqual(fixture.layout(ws2), [[4, 5], [6]])
        let sourceColAfterInactiveDetach = try XCTUnwrap(fixture.engine.columns(in: ws2).first)
        XCTAssertEqual(sourceColAfterInactiveDetach.activeTileIdx, 0)
        XCTAssertEqual(sourceColAfterInactiveDetach.activeWindow?.token, fixture.token(4))
        XCTAssertEqual(sourceColAfterInactiveDetach.windowNodes.map(\.isHiddenInTabbedMode), [false, true])

        let handle4 = try XCTUnwrap(fixture.manager.handle(for: fixture.token(4)))
        XCTAssertEqual(
            fixture.controller.windowActionHandler.summonAndJoinSideColumnOutcome(
                handle: handle4,
                side: .left,
                anchorToken: fixture.token(1),
                anchorWorkspaceId: ws1,
                options: .init(commitsFocus: false)
            ),
            .summoned
        )
        XCTAssertEqual(fixture.layout(ws1), [[4], [1], [2, 3]])
        XCTAssertEqual(fixture.layout(ws2), [[5], [6]])
        let sourceColAfterActiveDetach = try XCTUnwrap(fixture.engine.columns(in: ws2).first)
        XCTAssertEqual(sourceColAfterActiveDetach.activeTileIdx, 0)
        XCTAssertEqual(sourceColAfterActiveDetach.activeWindow?.token, fixture.token(5))
        XCTAssertEqual(fixture.node(5, in: ws2)?.isHiddenInTabbedMode, false)
        XCTAssertEqual(fixture.node(4, in: ws1)?.isHiddenInTabbedMode, false)

        fixture.stack(6, onto: 5, in: ws2)
        fixture.manager.withEngineMutationScope(in: ws2) {
            if let sourceCol0 = fixture.engine.columns(in: ws2).first {
                sourceCol0.displayMode = .tabbed
                sourceCol0.setActiveTileIdx(0)
                fixture.engine.updateTabbedColumnVisibility(column: sourceCol0)
            }
        }
        XCTAssertEqual(fixture.node(6, in: ws2)?.isHiddenInTabbedMode, true)
        let handle6 = try XCTUnwrap(fixture.manager.handle(for: fixture.token(6)))
        XCTAssertEqual(
            fixture.controller.windowActionHandler.summonAndJoinSideColumnOutcome(
                handle: handle6,
                side: .left,
                anchorToken: fixture.token(4),
                anchorWorkspaceId: ws1,
                options: .init(commitsFocus: false)
            ),
            .summoned
        )
        XCTAssertEqual(fixture.layout(ws1), [[6], [4], [1], [2, 3]])
        XCTAssertEqual(fixture.layout(ws2), [[5]])
        XCTAssertEqual(fixture.node(6, in: ws1)?.isHiddenInTabbedMode, false)
        XCTAssertEqual(fixture.node(5, in: ws2)?.isHiddenInTabbedMode, false)
    }

    func testCommandPaletteSummonJoinFeedbackAndChromeTabFailureHandling() async throws {
        let recorder = ChromeTabRecorder()
        var presentedFailures: [String] = []
        var navigatedTokens: [WindowToken] = []
        var joinOutcomeOverride: WindowSummonRightOutcome = .summoned
        var dropAnchorOnSelect = false
        var selectWindowIdOverride = "881"
        let fixture = CommandPaletteFocusFixture { environment in
            environment.shiftSideState = { _ in recorder.shiftSide }
            environment.presentCommandFailure = { presentedFailures.append($0) }
            environment.navigateToWindow = { _, handle in navigatedTokens.append(handle.id) }
            environment.summonJoinWindowLeftOutcome = { _, handle, anchor in
                recorder.summonJoinLeftTargets.append((handle.id, anchor?.token ?? handle.id))
                return joinOutcomeOverride
            }
            environment.summonJoinWindowRightOutcome = { _, handle, anchor in
                recorder.summonJoinRightTargets.append((handle.id, anchor?.token ?? handle.id))
                return joinOutcomeOverride
            }
            environment.fetchChromeTabs = { _, _ in recorder.tabsToReturn }
            environment.selectChromeTab = { controller, tabId in
                recorder.selectedTabIds.append(tabId)
                if dropAnchorOnSelect, let anchorToken = controller.workspaceManager.selectedManagedToken {
                    _ = controller.workspaceManager.removeWindow(pid: anchorToken.pid, windowId: anchorToken.windowId)
                }
                return ChromeTabSelectionResult(chromeWindowId: selectWindowIdOverride, tabId: tabId)
            }
            environment.stopFileSearch = {}
            environment.stopApplicationSearch = {}
        }
        defer { fixture.cleanup() }

        let ws1 = try XCTUnwrap(fixture.controller.workspaceManager.workspaceId(for: "1", createIfMissing: true))
        let ws2 = try XCTUnwrap(fixture.controller.workspaceManager.workspaceId(for: "2", createIfMissing: true))
        let anchor = WindowToken(pid: 89_001, windowId: 89_101)
        let target = WindowToken(pid: 89_002, windowId: 89_102)
        let chrome = WindowToken(pid: 89_003, windowId: 89_103)
        for (token, ws) in [(anchor, ws1), (target, ws2), (chrome, ws2)] {
            _ = fixture.controller.workspaceManager.addWindow(
                WindowAdmissionTestSupport.axRef(for: token),
                pid: token.pid,
                windowId: token.windowId,
                to: ws
            )
        }
        _ = fixture.controller.workspaceManager.setManagedFocus(anchor, in: ws1, onMonitor: nil)
        registerApp(
            fixture.controller, token: chrome, name: "Google Chrome",
            bundleId: ChromeAppleScriptBridge.googleChromeBundleId
        )
        fixture.controller.chromeTabRegistry.recordAssociation(token: chrome, chromeWindowId: "881")
        recorder.tabsToReturn = [
            ChromeTabEntry(
                tabId: "tab-linked", chromeWindowId: "881", title: "Linked Tab",
                url: "https://example.com/linked", profileName: nil, windowToken: chrome, workspaceName: "2"
            ),
            ChromeTabEntry(
                tabId: "tab-unindexed", chromeWindowId: "882", title: "Unindexed Tab",
                url: "https://example.com/unindexed", profileName: nil, windowToken: nil, workspaceName: nil
            )
        ]

        _ = try fixture.show(mode: .windows)
        fixture.palette.expandResults()
        fixture.palette.selectedItemID = .window(target)
        recorder.shiftSide = CommandPaletteShiftSideState(left: true, right: true)
        XCTAssertTrue(fixture.palette.handleKeyDown(try CommandPaletteTestShortcuts.event(.summonJoin)))
        XCTAssertTrue(fixture.palette.isVisible)
        XCTAssertTrue(recorder.summonJoinLeftTargets.isEmpty && recorder.summonJoinRightTargets.isEmpty)
        XCTAssertEqual(
            fixture.palette.actionFeedbackText,
            "Release Shift and press just Left Shift or Right Shift, then Enter."
        )

        joinOutcomeOverride = .unsupportedLayout
        fixture.palette.selectCurrent(trigger: .summonJoinRight)
        XCTAssertTrue(fixture.palette.isVisible)
        XCTAssertEqual(
            fixture.palette.actionFeedbackText,
            "Summon and join is only supported in Niri workspaces. Press Enter to focus this window instead."
        )

        fixture.palette.searchText = "tab"
        await waitUntil { fixture.palette.browserTabs.count == 2 }
        fixture.palette.selectedItemID = .browserTab("tab-unindexed")
        fixture.palette.selectCurrent(trigger: .summonJoinLeft)
        XCTAssertTrue(fixture.palette.isVisible)
        XCTAssertTrue(recorder.selectedTabIds.isEmpty)
        XCTAssertTrue(navigatedTokens.isEmpty)
        XCTAssertEqual(
            fixture.palette.actionFeedbackText,
            "This Chrome tab is not linked to a managed window. Index Chrome windows or press Enter to focus it."
        )

        fixture.palette.selectedItemID = .browserTab("tab-linked")
        fixture.palette.selectCurrent(trigger: .summonJoinRight)
        await waitUntil { !presentedFailures.isEmpty }
        XCTAssertTrue(navigatedTokens.isEmpty)
        XCTAssertEqual(presentedFailures.last, "Summon and join is only supported in Niri workspaces.")

        presentedFailures.removeAll()
        selectWindowIdOverride = "999"
        joinOutcomeOverride = .summoned
        let rightJoinCountBeforeMismatch = recorder.summonJoinRightTargets.count
        _ = try fixture.show(mode: .windows)
        fixture.palette.searchText = "tab"
        await waitUntil { fixture.palette.browserTabs.count == 2 }
        fixture.palette.selectedItemID = .browserTab("tab-linked")
        fixture.palette.selectCurrent(trigger: .summonJoinRight)
        await waitUntil { !presentedFailures.isEmpty }
        XCTAssertTrue(navigatedTokens.isEmpty)
        XCTAssertEqual(recorder.summonJoinRightTargets.count, rightJoinCountBeforeMismatch)
        XCTAssertEqual(
            presentedFailures.last,
            "Could not summon and join this Chrome tab because its window could not be verified."
        )
        XCTAssertEqual(fixture.controller.chromeTabRegistry.associatedWindowToken(for: "881"), chrome)
        XCTAssertNil(fixture.controller.chromeTabRegistry.associatedWindowToken(for: "999"))

        presentedFailures.removeAll()
        selectWindowIdOverride = "881"
        joinOutcomeOverride = .summoned
        dropAnchorOnSelect = true
        let leftJoinCountBeforeMissingAnchor = recorder.summonJoinLeftTargets.count
        _ = try fixture.show(mode: .windows)
        fixture.palette.searchText = "tab"
        await waitUntil { fixture.palette.browserTabs.count == 2 }
        fixture.palette.selectedItemID = .browserTab("tab-linked")
        fixture.palette.selectCurrent(trigger: .summonJoinLeft)
        await waitUntil { !presentedFailures.isEmpty }
        XCTAssertTrue(navigatedTokens.isEmpty)
        XCTAssertEqual(recorder.summonJoinLeftTargets.count, leftJoinCountBeforeMissingAnchor)
        XCTAssertEqual(
            presentedFailures.last,
            "Could not summon and join this Chrome tab: no active anchor window in the current workspace."
        )
    }

    func testSummonJoinExcludesFullscreenAndSuppressedWindowsAndEmptyWorkspaceIneligibleTargets() async throws {
        let monitor = NiriGatherFixture.monitor(displayId: 9118)
        let fixture = try NiriGatherFixture(
            prefix: "FullscreenEligibility",
            monitors: [monitor],
            workspaces: [
                .init(name: "1", layoutType: .niri),
                .init(name: "2", layoutType: .niri)
            ]
        )
        defer { fixture.controller.layoutRefreshController.resetState() }

        let ws1 = fixture.workspace("1")
        let ws2 = fixture.workspace("2")
        XCTAssertTrue(fixture.manager.setActiveWorkspace(ws1, on: monitor.id))
        fixture.add([1, 2], to: ws1)
        fixture.add([3, 4], to: ws2)
        fixture.manager.withEngineMutationScope {
            fixture.node(3, in: ws2)?.sizingMode = .fullscreen
        }
        XCTAssertTrue(fixture.manager.requestNativeFullscreenEnter(fixture.token(4), in: ws2))
        _ = fixture.manager.setManagedFocus(fixture.token(1), in: ws1, onMonitor: monitor.id)
        fixture.select(1, in: ws1)
        await WindowAdmissionTestSupport.drainLayoutRefreshes(fixture.controller)

        let choices = fixture.controller.summonJoinWindowChoices(anchorToken: fixture.token(1))
        XCTAssertEqual(choices.map(\.token), [fixture.token(2)])
        XCTAssertEqual(
            fixture.controller.windowActionHandler.summonAndJoinSideColumnOutcome(
                handle: try XCTUnwrap(fixture.manager.handle(for: fixture.token(3))),
                side: .right,
                anchorToken: fixture.token(1),
                anchorWorkspaceId: ws1
            ),
            .actionFailed
        )
        XCTAssertEqual(
            fixture.controller.windowActionHandler.summonAndJoinSideColumnOutcome(
                handle: try XCTUnwrap(fixture.manager.handle(for: fixture.token(4))),
                side: .right,
                anchorToken: fixture.token(1),
                anchorWorkspaceId: ws1
            ),
            .actionFailed
        )

        XCTAssertTrue(fixture.manager.setWindowMinimized(true, token: fixture.token(1)))
        XCTAssertEqual(
            fixture.controller.windowActionHandler.summonAndJoinSideColumnOutcome(
                handle: try XCTUnwrap(fixture.manager.handle(for: fixture.token(2))),
                side: .right,
                anchorToken: fixture.token(1),
                anchorWorkspaceId: ws1
            ),
            .noAnchor
        )
        XCTAssertEqual(
            fixture.controller.commandHandler.performCommand(.windowQuickAction(.summonJoinRight)),
            .notFound
        )

        XCTAssertTrue(fixture.manager.setWindowMinimized(false, token: fixture.token(1)))
        fixture.add([5], to: ws2)
        XCTAssertTrue(fixture.manager.setWindowNativeWithdrawn(true, token: fixture.token(5)))
        XCTAssertEqual(fixture.controller.summonJoinWindowChoices(anchorToken: fixture.token(1)).map(\.token), [
            fixture.token(2)
        ])
        XCTAssertEqual(
            fixture.controller.windowActionHandler.summonAndJoinSideColumnOutcome(
                handle: try XCTUnwrap(fixture.manager.handle(for: fixture.token(5))),
                side: .right,
                anchorToken: fixture.token(1),
                anchorWorkspaceId: ws1
            ),
            .actionFailed
        )

        let floatAnchor = WindowToken(pid: 73_950, windowId: 73_950)
        _ = fixture.manager.addWindow(
            WindowAdmissionTestSupport.axRef(for: floatAnchor),
            pid: floatAnchor.pid,
            windowId: floatAnchor.windowId,
            to: ws1,
            mode: .floating
        )
        XCTAssertFalse(fixture.controller.isSummonJoinAnchorEligible(floatAnchor, in: ws1))
        XCTAssertEqual(
            fixture.controller.windowActionHandler.summonAndJoinSideColumnOutcome(
                handle: try XCTUnwrap(fixture.manager.handle(for: fixture.token(2))),
                side: .right,
                anchorToken: floatAnchor,
                anchorWorkspaceId: ws1
            ),
            .noAnchor
        )

        var movedTokens: [WindowToken] = []
        var presentedFailures: [String] = []
        let recorder = ChromeTabRecorder()
        let scratchToken = WindowToken(pid: 93_001, windowId: 93_101)
        let floatToken = WindowToken(pid: 93_002, windowId: 93_102)
        let tiledChromeToken = WindowToken(pid: 93_003, windowId: 93_103)
        let tiledChromeToken2 = WindowToken(pid: 93_004, windowId: 93_104)
        let floatAnchorToken = WindowToken(pid: 93_005, windowId: 93_105)
        let paletteFixture = CommandPaletteFocusFixture { environment in
            environment.moveWindowToWorkspace = { _, handle, _ in
                movedTokens.append(handle.id)
                return true
            }
            environment.presentCommandFailure = { presentedFailures.append($0) }
            environment.fetchChromeTabs = { _, _ in recorder.tabsToReturn }
            environment.selectChromeTab = { controller, tabId in
                recorder.selectedTabIds.append(tabId)
                if tabId == "tab-raced" {
                    _ = controller.workspaceManager.updateScratchpadMembership(
                        tiledChromeToken, to: 2, notify: false
                    )
                } else if tabId == "tab-raced-dwindle" {
                    controller.settings.workspaces.configurations.removeAll { $0.name == "1" }
                    controller.settings.workspaces.configurations.append(
                        WorkspaceConfiguration(name: "1", monitorAssignment: .main, layoutType: .dwindle)
                    )
                }
                return ChromeTabSelectionResult(
                    chromeWindowId: tabId == "tab-raced-dwindle" ? "885" : "884",
                    tabId: tabId
                )
            }
            environment.stopFileSearch = {}
            environment.stopApplicationSearch = {}
        }
        defer { paletteFixture.cleanup() }

        let emptyWs = try XCTUnwrap(
            paletteFixture.controller.workspaceManager.workspaceId(for: "1", createIfMissing: true)
        )
        let remoteWs = try XCTUnwrap(
            paletteFixture.controller.workspaceManager.workspaceId(for: "2", createIfMissing: true)
        )
        let floatWs = try XCTUnwrap(
            paletteFixture.controller.workspaceManager.workspaceId(for: "3", createIfMissing: true)
        )
        _ = paletteFixture.controller.workspaceManager.addWindow(
            WindowAdmissionTestSupport.axRef(for: scratchToken),
            pid: scratchToken.pid,
            windowId: scratchToken.windowId,
            to: remoteWs,
            mode: .tiling
        )
        XCTAssertTrue(paletteFixture.controller.workspaceManager.updateScratchpadMembership(
            scratchToken, to: 1, notify: false
        ))
        _ = paletteFixture.controller.workspaceManager.addWindow(
            WindowAdmissionTestSupport.axRef(for: floatToken),
            pid: floatToken.pid,
            windowId: floatToken.windowId,
            to: remoteWs,
            mode: .floating
        )
        _ = paletteFixture.controller.workspaceManager.addWindow(
            WindowAdmissionTestSupport.axRef(for: tiledChromeToken),
            pid: tiledChromeToken.pid,
            windowId: tiledChromeToken.windowId,
            to: remoteWs,
            mode: .tiling
        )
        _ = paletteFixture.controller.workspaceManager.addWindow(
            WindowAdmissionTestSupport.axRef(for: tiledChromeToken2),
            pid: tiledChromeToken2.pid,
            windowId: tiledChromeToken2.windowId,
            to: remoteWs,
            mode: .tiling
        )
        _ = paletteFixture.controller.workspaceManager.addWindow(
            WindowAdmissionTestSupport.axRef(for: floatAnchorToken),
            pid: floatAnchorToken.pid,
            windowId: floatAnchorToken.windowId,
            to: floatWs,
            mode: .floating
        )
        XCTAssertNotNil(paletteFixture.controller.workspaceManager.focusWorkspace(id: emptyWs))
        for token in [floatToken, tiledChromeToken, tiledChromeToken2] {
            registerApp(
                paletteFixture.controller, token: token, name: "Google Chrome",
                bundleId: ChromeAppleScriptBridge.googleChromeBundleId
            )
        }
        paletteFixture.controller.chromeTabRegistry.recordAssociation(token: tiledChromeToken, chromeWindowId: "884")
        paletteFixture.controller.chromeTabRegistry.recordAssociation(token: tiledChromeToken2, chromeWindowId: "885")
        recorder.tabsToReturn = [
            ChromeTabEntry(
                tabId: "tab-raced", chromeWindowId: "884", title: "Raced Tab",
                url: "https://example.com/raced", profileName: nil, windowToken: tiledChromeToken, workspaceName: "2"
            ),
            ChromeTabEntry(
                tabId: "tab-raced-dwindle", chromeWindowId: "885", title: "Dwindle Tab",
                url: "https://example.com/dwindle", profileName: nil,
                windowToken: tiledChromeToken2, workspaceName: "2"
            )
        ]

        _ = try paletteFixture.show(mode: .windows)
        XCTAssertTrue(paletteFixture.palette.isCurrentWorkspaceEmpty)
        paletteFixture.palette.expandResults()
        paletteFixture.palette.selectedItemID = .window(scratchToken)
        XCTAssertNil(paletteFixture.palette.resolvedSelectionAction(for: .summonJoinRight))
        paletteFixture.palette.selectedItemID = .window(floatToken)
        XCTAssertNil(paletteFixture.palette.resolvedSelectionAction(for: .summonJoinLeft))
        guard case .moveWindowToWorkspace? = paletteFixture.palette.resolvedSelectionAction(for: .alternate) else {
            return XCTFail("Shift+Enter on empty workspace should preserve floating window move behavior")
        }

        paletteFixture.palette.searchText = "raced"
        await waitUntil { !paletteFixture.palette.browserTabs.isEmpty }
        paletteFixture.palette.selectedItemID = .browserTab("tab-raced")
        paletteFixture.palette.selectCurrent(trigger: .summonJoinRight)
        await waitUntil { !presentedFailures.isEmpty }
        XCTAssertTrue(movedTokens.isEmpty)
        XCTAssertEqual(presentedFailures.last, "Could not summon and join this Chrome tab into the side column.")

        presentedFailures.removeAll()
        _ = try paletteFixture.show(mode: .windows)
        paletteFixture.palette.searchText = "dwindle"
        await waitUntil { !paletteFixture.palette.browserTabs.isEmpty }
        paletteFixture.palette.selectedItemID = .browserTab("tab-raced-dwindle")
        paletteFixture.palette.selectCurrent(trigger: .summonJoinRight)
        await waitUntil { !presentedFailures.isEmpty }
        XCTAssertTrue(movedTokens.isEmpty)
        XCTAssertEqual(presentedFailures.last, "Summon and join is only supported in Niri workspaces.")

        // Upfront Dwindle empty-workspace rejection
        _ = try paletteFixture.show(mode: .windows)
        paletteFixture.palette.expandResults()
        paletteFixture.palette.selectedItemID = .window(tiledChromeToken2)
        paletteFixture.palette.selectCurrent(trigger: .summonJoinRight)
        XCTAssertTrue(paletteFixture.palette.isVisible)
        XCTAssertEqual(
            paletteFixture.palette.actionFeedbackText,
            "Summon and join is only supported in Niri workspaces. Press Enter to focus this window instead."
        )

        // Floating anchor blocks Chrome tab summon-join preflight without invoking selectChromeTab
        recorder.selectedTabIds.removeAll()
        XCTAssertNotNil(paletteFixture.controller.workspaceManager.focusWorkspace(id: floatWs))
        _ = paletteFixture.controller.workspaceManager.setManagedFocus(floatAnchorToken, in: floatWs, onMonitor: nil)
        _ = try paletteFixture.show(mode: .windows)
        paletteFixture.palette.searchText = "dwindle"
        await waitUntil { !paletteFixture.palette.browserTabs.isEmpty }
        paletteFixture.palette.selectedItemID = .browserTab("tab-raced-dwindle")
        XCTAssertNil(paletteFixture.palette.resolvedSelectionAction(for: .summonJoinRight))
        XCTAssertTrue(recorder.selectedTabIds.isEmpty)
    }

    func testGatherDistinguishesHostedAppsAndExcludesThemFromClose() async throws {
        let monitor = NiriGatherFixture.monitor(displayId: 9114)
        let fixture = try NiriGatherFixture(
            prefix: "HostedGather",
            monitors: [monitor],
            workspaces: [
                .init(name: "1", layoutType: .niri),
                .init(name: "2", layoutType: .niri)
            ]
        )
        defer { fixture.controller.layoutRefreshController.resetState() }

        let ws1 = fixture.workspace("1")
        let ws2 = fixture.workspace("2")
        XCTAssertTrue(fixture.manager.setActiveWorkspace(ws1, on: monitor.id))
        let ownPid = ProcessInfo.processInfo.processIdentifier
        let alpha1 = WindowToken(pid: ownPid, windowId: 92_101)
        let alpha2 = WindowToken(pid: ownPid, windowId: 92_102)
        let beta1 = WindowToken(pid: ownPid, windowId: 92_103)
        let hostedMetaAlpha = HostedWindowMetadata(
            appId: "hosted.alpha", title: "Alpha", minimumSize: CGSize(width: 200, height: 150)
        )
        let hostedMetaBeta = HostedWindowMetadata(
            appId: "hosted.beta", title: "Beta", minimumSize: CGSize(width: 200, height: 150)
        )
        XCTAssertEqual(
            fixture.manager.addHostedWindow(
                token: alpha1, metadata: hostedMetaAlpha, to: ws1,
                initialFrame: CGRect(origin: .zero, size: hostedMetaAlpha.minimumSize)
            ),
            alpha1
        )
        XCTAssertEqual(
            fixture.manager.addHostedWindow(
                token: alpha2, metadata: hostedMetaAlpha, to: ws2,
                initialFrame: CGRect(origin: .zero, size: hostedMetaAlpha.minimumSize)
            ),
            alpha2
        )
        XCTAssertEqual(
            fixture.manager.addHostedWindow(
                token: beta1, metadata: hostedMetaBeta, to: ws2,
                initialFrame: CGRect(origin: .zero, size: hostedMetaBeta.minimumSize)
            ),
            beta1
        )
        fixture.manager.withEngineMutationScope {
            _ = fixture.engine.addWindow(token: alpha1, to: ws1, afterSelection: nil)
            _ = fixture.engine.addWindow(token: alpha2, to: ws2, afterSelection: nil)
            _ = fixture.engine.addWindow(token: beta1, to: ws2, afterSelection: nil)
        }
        _ = fixture.manager.setManagedFocus(alpha1, in: ws1, onMonitor: monitor.id)
        fixture.manager.withNiriViewportState(for: ws1) {
            $0.selectedNodeId = fixture.engine.findNode(for: alpha1, in: ws1)?.id
        }
        await WindowAdmissionTestSupport.drainLayoutRefreshes(fixture.controller)

        let choices = fixture.controller.gatherableAppChoices()
        XCTAssertEqual(
            choices,
            [
                WindowQuickActionAppChoice(
                    displayName: "Alpha", bundleId: nil, hostedAppId: "hosted.alpha", pid: ownPid, windowCount: 2
                ),
                WindowQuickActionAppChoice(
                    displayName: "Beta", bundleId: nil, hostedAppId: "hosted.beta", pid: ownPid, windowCount: 1
                )
            ]
        )
        XCTAssertTrue(fixture.controller.closableAppChoices().isEmpty)
        XCTAssertEqual(
            fixture.controller.commandHandler.performCommand(.windowQuickAction(.closeFocusedAppWindows)),
            .notFound
        )
        XCTAssertEqual(
            fixture.controller.commandHandler.performCommand(.windowQuickAction(.gatherFocusedAppWindows)),
            .executed
        )
        XCTAssertEqual(fixture.engine.columns(in: ws1).map { $0.windowNodes.map(\.token) }, [[alpha1, alpha2]])
        XCTAssertEqual(fixture.engine.columns(in: ws2).map { $0.windowNodes.map(\.token) }, [[beta1]])
    }

    func testNiriSummonJoinAndGatherRecordUndoHistoryAndClearRedo() async throws {
        let monitor = NiriGatherFixture.monitor(displayId: 9123)
        let fixture = try NiriGatherFixture(
            prefix: "NiriHistoryQuickActions",
            monitors: [monitor],
            workspaces: [
                .init(name: "1", layoutType: .niri),
                .init(name: "2", layoutType: .niri)
            ]
        )
        defer { fixture.controller.layoutRefreshController.resetState() }

        let ws1 = fixture.workspace("1")
        let ws2 = fixture.workspace("2")
        XCTAssertTrue(fixture.manager.setActiveWorkspace(ws1, on: monitor.id))
        fixture.add([1, 2, 3], to: ws1)
        fixture.add([4, 5], to: ws2)
        registerApp(fixture.controller, token: fixture.token(4), name: "Finder", bundleId: WMController.finderBundleID)
        _ = fixture.manager.setManagedFocus(fixture.token(1), in: ws1, onMonitor: monitor.id)
        fixture.select(1, in: ws1)
        await WindowAdmissionTestSupport.drainLayoutRefreshes(fixture.controller)

        func seedRedoOnWs1() {
            fixture.manager.withEngineMutationScope(in: ws1) {
                if let root = fixture.engine.root(for: ws1),
                   let secondCol = fixture.engine.columns(in: ws1).dropFirst().first,
                   let snap0 = fixture.engine.layoutSnapshot(in: ws1, focused: fixture.token(1))
                {
                    root.insertChild(secondCol, at: 0)
                    fixture.engine.recordLayoutChange(in: ws1, since: snap0)
                    if let snap1 = fixture.engine.layoutSnapshot(in: ws1, focused: fixture.token(1)) {
                        root.insertChild(secondCol, at: 1)
                        fixture.engine.recordLayoutChange(in: ws1, since: snap1)
                    }
                    if let snap2 = fixture.engine.layoutSnapshot(in: ws1, focused: fixture.token(1)) {
                        root.insertChild(secondCol, at: 0)
                        fixture.engine.recordLayoutChange(in: ws1, since: snap2)
                    }
                    XCTAssertNotNil(fixture.engine.stepLayoutHistory(.undo, in: ws1, focused: fixture.token(1)))
                }
            }
        }

        // 1. Same-workspace Niri summon-join records undo, clears redo, and undoes cleanly.
        seedRedoOnWs1()
        let beforeSame = fixture.engine.layoutHistoryCounts(in: ws1)
        XCTAssertGreaterThan(beforeSame.redo, 0)
        let handle3 = try XCTUnwrap(fixture.manager.handle(for: fixture.token(3)))
        XCTAssertEqual(
            fixture.controller.windowActionHandler.summonAndJoinSideColumnOutcome(
                handle: handle3,
                side: .right,
                anchorToken: fixture.token(1),
                anchorWorkspaceId: ws1,
                options: .init(commitsFocus: false)
            ),
            .summoned
        )
        XCTAssertEqual(fixture.layout(ws1), [[1], [2, 3]])
        XCTAssertEqual(fixture.engine.layoutHistoryCounts(in: ws1).undo, beforeSame.undo + 1)
        XCTAssertEqual(fixture.engine.layoutHistoryCounts(in: ws1).redo, 0)
        XCTAssertTrue(fixture.handler.stepLayoutHistory(.undo, in: ws1))
        XCTAssertEqual(fixture.layout(ws1), [[1], [2], [3]])

        // 2. Cross-workspace Niri summon-join via picker clears redo and undoes across workspaces.
        seedRedoOnWs1()
        let beforeCrossPicker = fixture.engine.layoutHistoryCounts(in: ws1)
        XCTAssertGreaterThan(beforeCrossPicker.redo, 0)
        let handle5 = try XCTUnwrap(fixture.manager.handle(for: fixture.token(5)))
        fixture.controller.commandHandler.chooseWindowForSummonJoin = { _, choices in
            choices.first { $0.token == fixture.token(5) }
        }
        XCTAssertEqual(
            fixture.controller.commandHandler.performCommand(.windowQuickAction(.summonJoinRight)),
            .executed
        )
        XCTAssertEqual(fixture.layout(ws1), [[1], [2, 5], [3]])
        XCTAssertEqual(fixture.layout(ws2), [[4]])
        XCTAssertEqual(fixture.engine.layoutHistoryCounts(in: ws1).undo, beforeCrossPicker.undo + 1)
        XCTAssertEqual(fixture.engine.layoutHistoryCounts(in: ws1).redo, 0)
        XCTAssertTrue(fixture.handler.stepLayoutHistory(.undo, in: ws1))
        XCTAssertEqual(fixture.layout(ws1), [[1], [2], [3]])
        XCTAssertEqual(fixture.layout(ws2), [[4], [5]])

        // 3. CommandPalette live environment summon-join also records undo and clears redo.
        let beforePalette = fixture.engine.layoutHistoryCounts(in: ws1)
        XCTAssertGreaterThan(beforePalette.redo, 0)
        XCTAssertEqual(
            CommandPaletteEnvironment().summonJoinWindowRightOutcome(
                fixture.controller,
                handle5,
                CommandPaletteSummonAnchor(token: fixture.token(1), workspaceId: ws1)
            ),
            .summoned
        )
        XCTAssertEqual(fixture.layout(ws1), [[1], [2, 5], [3]])
        XCTAssertEqual(fixture.engine.layoutHistoryCounts(in: ws1).undo, beforePalette.undo + 1)
        XCTAssertEqual(fixture.engine.layoutHistoryCounts(in: ws1).redo, 0)
        XCTAssertTrue(fixture.handler.stepLayoutHistory(.undo, in: ws1))
        XCTAssertEqual(fixture.layout(ws1), [[1], [2], [3]])
        XCTAssertEqual(fixture.layout(ws2), [[4], [5]])

        // 4. gatherFinderWindows records undo, clears redo, and undoes across workspaces.
        seedRedoOnWs1()
        let beforeGather = fixture.engine.layoutHistoryCounts(in: ws1)
        XCTAssertGreaterThan(beforeGather.redo, 0)
        XCTAssertEqual(
            fixture.controller.commandHandler.performCommand(.windowQuickAction(.gatherFinderWindows)),
            .executed
        )
        XCTAssertEqual(fixture.layout(ws1), [[1], [4], [2], [3]])
        XCTAssertEqual(fixture.layout(ws2), [[5]])
        XCTAssertEqual(fixture.engine.layoutHistoryCounts(in: ws1).undo, beforeGather.undo + 1)
        XCTAssertEqual(fixture.engine.layoutHistoryCounts(in: ws1).redo, 0)
        XCTAssertTrue(fixture.handler.stepLayoutHistory(.undo, in: ws1))
        XCTAssertEqual(fixture.layout(ws1), [[1], [2], [3]])
        XCTAssertEqual(fixture.layout(ws2), [[4], [5]])
    }

    func testFailedCrossWorkspaceJoinPreservesPinnedSourceColumn() async throws {
        let monitor = NiriGatherFixture.monitor(displayId: 9124)
        let fixture = try NiriGatherFixture(
            prefix: "PinnedSourceRollback",
            monitors: [monitor],
            workspaces: [
                .init(name: "1", layoutType: .niri),
                .init(name: "2", layoutType: .niri)
            ]
        )
        defer { fixture.controller.layoutRefreshController.resetState() }

        let ws1 = fixture.workspace("1")
        let ws2 = fixture.workspace("2")
        XCTAssertTrue(fixture.manager.setActiveWorkspace(ws1, on: monitor.id))
        fixture.add([1, 2], to: ws1)
        fixture.add([3, 5], to: ws2)
        _ = fixture.manager.setManagedFocus(fixture.token(1), in: ws1, onMonitor: monitor.id)
        fixture.select(1, in: ws1)
        await WindowAdmissionTestSupport.drainLayoutRefreshes(fixture.controller)

        let context2 = try XCTUnwrap(
            fixture.controller.windowActionHandler.niriInteractionContextForSummonJoin(
                controller: fixture.controller,
                engine: fixture.engine,
                workspaceId: ws2
            )
        )
        fixture.manager.withNiriViewportState(for: ws2) { state in
            if let col3 = fixture.node(3, in: ws2).flatMap({ fixture.engine.findColumn(containing: $0, in: ws2) }) {
                XCTAssertTrue(fixture.engine.pinColumn(
                    col3,
                    context: context2,
                    state: &state,
                    traveler: fixture.token(3)
                ))
                XCTAssertTrue(fixture.engine.adjustPinnedCanvasRatio(by: -0.15, in: ws2))
            } else {
                XCTFail("Expected column for token 3")
            }
        }
        let expectedIntent = try XCTUnwrap(fixture.engine.pinnedCanvasIntent(in: ws2))
        XCTAssertEqual(expectedIntent.primaryRatio, 0.35, accuracy: 0.001)
        XCTAssertEqual(expectedIntent.travelerTokens, [fixture.token(3)])

        fixture.controller.windowActionHandler.joinTargetIntoSideColumnOverride = { _, _ in false }
        let handle3 = try XCTUnwrap(fixture.manager.handle(for: fixture.token(3)))
        XCTAssertEqual(
            fixture.controller.windowActionHandler.summonAndJoinSideColumnOutcome(
                handle: handle3,
                side: .right,
                anchorToken: fixture.token(1),
                anchorWorkspaceId: ws1
            ),
            .actionFailed
        )

        XCTAssertEqual(fixture.layout(ws2), [[3], [5]])
        XCTAssertTrue(fixture.engine.hasPinnedCanvases)
        let restoredIntent = try XCTUnwrap(fixture.engine.pinnedCanvasIntent(in: ws2))
        let restoredCol3 = try XCTUnwrap(
            fixture.node(3, in: ws2).flatMap { fixture.engine.findColumn(containing: $0, in: ws2) }
        )
        XCTAssertEqual(restoredIntent.primaryColumnId, restoredCol3.id)
        XCTAssertEqual(restoredIntent.primaryRatio, 0.35, accuracy: 0.001)
        XCTAssertEqual(restoredIntent.travelerTokens, [fixture.token(3)])
        XCTAssertTrue(fixture.engine.pinnedCanvasPrimaryColumn(in: ws2) === restoredCol3)
    }

    func testSameWorkspaceEdgeSummonJoinCommitsTargetSelection() async throws {
        let monitor = NiriGatherFixture.monitor(displayId: 9125)
        let fixture = try NiriGatherFixture(
            prefix: "SameWsEdgeFocus",
            monitors: [monitor],
            workspaces: [.init(name: "1", layoutType: .niri)]
        )
        defer { fixture.controller.layoutRefreshController.resetState() }

        let ws1 = fixture.workspace("1")
        XCTAssertTrue(fixture.manager.setActiveWorkspace(ws1, on: monitor.id))
        fixture.add([1, 2, 3], to: ws1)
        _ = fixture.manager.setManagedFocus(fixture.token(1), in: ws1, onMonitor: monitor.id)
        fixture.select(1, in: ws1)
        await WindowAdmissionTestSupport.drainLayoutRefreshes(fixture.controller)
        fixture.focusRecorder.operations.removeAll()

        let handle3 = try XCTUnwrap(fixture.manager.handle(for: fixture.token(3)))
        XCTAssertEqual(
            fixture.controller.windowActionHandler.summonAndJoinSideColumnOutcome(
                handle: handle3,
                side: .left,
                anchorToken: fixture.token(1),
                anchorWorkspaceId: ws1,
                options: .init(commitsFocus: true)
            ),
            .summoned
        )
        await WindowAdmissionTestSupport.drainLayoutRefreshes(fixture.controller)

        XCTAssertEqual(fixture.layout(ws1), [[3], [1], [2]])
        let node3Id = try XCTUnwrap(fixture.node(3, in: ws1)?.id)
        XCTAssertEqual(fixture.manager.niriViewportState(for: ws1).selectedNodeId, node3Id)
        XCTAssertEqual(fixture.manager.niriViewportState(for: ws1).activeColumnIndex, 0)
        XCTAssertEqual(fixture.manager.lastFocusedToken(in: ws1), fixture.token(3))
        XCTAssertTrue(fixture.focusRecorder.operations.contains { $0.contains("\(fixture.token(3).windowId)") })
    }

    func testMixedDwindleToNiriSummonJoinRefusesWhenLiveHomeSpotBlocksHistoryCapture() async throws {
        let monitor = NiriGatherFixture.monitor(displayId: 9126)
        let fixture = try NiriGatherFixture(
            prefix: "MixedCaptureRefusal",
            monitors: [monitor],
            workspaces: [
                .init(name: "1", layoutType: .niri),
                .init(name: "2", layoutType: .dwindle)
            ]
        )
        defer { fixture.controller.layoutRefreshController.resetState() }

        let ws1 = fixture.workspace("1")
        let ws2 = fixture.workspace("2")
        let dwindleEngine = try XCTUnwrap(fixture.controller.dwindleEngine)
        XCTAssertTrue(fixture.manager.setActiveWorkspace(ws1, on: monitor.id))
        fixture.add([1, 2], to: ws1)
        fixture.add([3, 4], to: ws2)
        _ = fixture.manager.setManagedFocus(fixture.token(1), in: ws1, onMonitor: monitor.id)
        fixture.select(1, in: ws1)
        await WindowAdmissionTestSupport.drainLayoutRefreshes(fixture.controller)

        fixture.manager.withEngineMutationScope(in: ws1) {
            fixture.engine.columns(in: ws1).last?.isLiveHomeSpot = true
        }
        let handle3 = try XCTUnwrap(fixture.manager.handle(for: fixture.token(3)))
        XCTAssertEqual(
            fixture.controller.windowActionHandler.summonAndJoinSideColumnOutcome(
                handle: handle3,
                side: .right,
                anchorToken: fixture.token(1),
                anchorWorkspaceId: ws1
            ),
            .actionFailed
        )

        XCTAssertEqual(fixture.manager.workspace(for: fixture.token(3)), ws2)
        XCTAssertEqual(fixture.layout(ws1), [[1], [2]])
        XCTAssertEqual(fixture.engine.layoutHistoryCounts(in: ws1).undo, 0)
        XCTAssertEqual(dwindleEngine.layoutHistoryCounts(in: ws2).undo, 0)
    }

    func testGatherExcludesLayoutFullscreenWindowsFromChoicesAndGathersEligibleSiblings() async throws {
        let monitor = NiriGatherFixture.monitor(displayId: 9127)
        let fixture = try NiriGatherFixture(
            prefix: "GatherFullscreenFilter",
            monitors: [monitor],
            workspaces: [
                .init(name: "1", layoutType: .niri),
                .init(name: "2", layoutType: .niri)
            ]
        )
        defer { fixture.controller.layoutRefreshController.resetState() }

        let ws1 = fixture.workspace("1")
        let ws2 = fixture.workspace("2")
        XCTAssertTrue(fixture.manager.setActiveWorkspace(ws1, on: monitor.id))
        fixture.add([1], to: ws1)
        fixture.add([2, 3, 4], to: ws2)
        registerApp(fixture.controller, token: fixture.token(1), name: "Terminal", bundleId: "com.apple.Terminal")
        registerApp(fixture.controller, token: fixture.token(2), name: "Finder", bundleId: WMController.finderBundleID)
        registerApp(fixture.controller, token: fixture.token(3), name: "Finder", bundleId: WMController.finderBundleID)
        registerApp(fixture.controller, token: fixture.token(4), name: "Safari", bundleId: "com.apple.Safari")
        fixture.manager.withEngineMutationScope(in: ws2) {
            fixture.node(2, in: ws2)?.sizingMode = .fullscreen
            fixture.node(4, in: ws2)?.sizingMode = .fullscreen
        }
        fixture.select(1, in: ws1)
        await WindowAdmissionTestSupport.drainLayoutRefreshes(fixture.controller)

        let choices = fixture.controller.gatherableAppChoices()
        let finderChoice = try XCTUnwrap(choices.first { $0.bundleId == WMController.finderBundleID })
        XCTAssertEqual(finderChoice.windowCount, 1)
        XCTAssertFalse(choices.contains { $0.bundleId == "com.apple.Safari" })
        XCTAssertEqual(fixture.controller.gatherAppWindows(bundleId: "com.apple.Safari"), .notFound)

        XCTAssertEqual(
            fixture.controller.commandHandler.performCommand(.windowQuickAction(.gatherFinderWindows)),
            .executed
        )
        XCTAssertEqual(fixture.layout(ws1), [[1], [3]])
        XCTAssertEqual(fixture.layout(ws2), [[2], [4]])
        let postGatherFinderChoice = try XCTUnwrap(
            fixture.controller.gatherableAppChoices().first { $0.bundleId == WMController.finderBundleID }
        )
        XCTAssertEqual(postGatherFinderChoice.windowCount, 1)

        fixture.manager.withEngineMutationScope(in: ws1) {
            fixture.engine.removeWindow(token: fixture.token(3), in: ws1)
        }
        _ = fixture.manager.removeWindow(pid: fixture.token(3).pid, windowId: fixture.token(3).windowId)
        XCTAssertFalse(
            fixture.controller.gatherableAppChoices().contains { $0.bundleId == WMController.finderBundleID }
        )
        XCTAssertEqual(fixture.controller.gatherAppWindows(bundleId: WMController.finderBundleID), .notFound)
    }

    func testNiriSummonJoinAndGatherRejectLiveDragPlaceholdersAndHandleEmptyDestination() throws {
        let monitor = NiriGatherFixture.monitor(displayId: 9128)
        let fixture = try NiriGatherFixture(
            prefix: "PlaceholderAndEmptyGather",
            monitors: [monitor],
            workspaces: [
                .init(name: "1", layoutType: .niri),
                .init(name: "2", layoutType: .niri),
                .init(name: "3", layoutType: .niri)
            ]
        )
        defer { fixture.controller.layoutRefreshController.resetState() }

        let ws1 = fixture.workspace("1")
        let ws2 = fixture.workspace("2")
        let ws3 = fixture.workspace("3")
        XCTAssertTrue(fixture.manager.setActiveWorkspace(ws1, on: monitor.id))
        fixture.add([1, 2], to: ws1)
        fixture.add([3], to: ws2)
        XCTAssertTrue(fixture.engine.columns(in: ws3).isEmpty)
        fixture.select(1, in: ws1)
        _ = fixture.manager.setManagedFocus(fixture.token(1), in: ws1, onMonitor: monitor.id)

        let bundleId = "com.example.quick-gather-placeholder"
        registerApp(fixture.controller, token: fixture.token(1), name: "GatherApp", bundleId: bundleId)
        registerApp(fixture.controller, token: fixture.token(3), name: "GatherApp", bundleId: bundleId)

        let handle2 = try XCTUnwrap(fixture.manager.handle(for: fixture.token(2)))
        let handle3 = try XCTUnwrap(fixture.manager.handle(for: fixture.token(3)))

        let anchorPlaceholder = NiriContainer()
        anchorPlaceholder.isLiveDropSpace = true
        fixture.manager.withEngineMutationScope(in: ws1) {
            fixture.engine.root(for: ws1)?.appendChild(anchorPlaceholder)
        }
        XCTAssertEqual(
            fixture.controller.windowActionHandler.summonAndJoinSideColumnOutcome(
                handle: handle2, side: .right, anchorToken: fixture.token(1), anchorWorkspaceId: ws1
            ),
            .actionFailed
        )
        XCTAssertEqual(
            fixture.controller.windowActionHandler.summonAndJoinSideColumnOutcome(
                handle: handle3, side: .right, anchorToken: fixture.token(1), anchorWorkspaceId: ws1
            ),
            .actionFailed
        )
        XCTAssertEqual(fixture.controller.gatherAppWindows(bundleId: bundleId), .windowActionFailed)
        XCTAssertEqual(fixture.layout(ws1).filter { !$0.isEmpty }, [[1], [2]])
        XCTAssertEqual(fixture.layout(ws2), [[3]])
        fixture.manager.withEngineMutationScope(in: ws1) {
            anchorPlaceholder.remove()
        }

        let sourcePlaceholder = NiriContainer()
        sourcePlaceholder.isLiveHomeSpot = true
        fixture.manager.withEngineMutationScope(in: ws2) {
            fixture.engine.root(for: ws2)?.appendChild(sourcePlaceholder)
        }
        XCTAssertEqual(
            fixture.controller.windowActionHandler.summonAndJoinSideColumnOutcome(
                handle: handle3, side: .right, anchorToken: fixture.token(1), anchorWorkspaceId: ws1
            ),
            .actionFailed
        )
        XCTAssertEqual(fixture.controller.gatherAppWindows(bundleId: bundleId), .windowActionFailed)
        XCTAssertEqual(fixture.manager.workspace(for: fixture.token(3)), ws2)
        fixture.manager.withEngineMutationScope(in: ws2) {
            sourcePlaceholder.remove()
        }

        XCTAssertTrue(fixture.manager.setActiveWorkspace(ws3, on: monitor.id))
        fixture.manager.withEngineMutationScope {
            fixture.engine.removeWorkspaceState(ws3)
        }
        XCTAssertNil(fixture.engine.root(for: ws3))
        XCTAssertEqual(fixture.controller.gatherAppWindows(bundleId: bundleId), .executed)
        XCTAssertEqual(fixture.layout(ws3), [[1, 3]])
        XCTAssertEqual(fixture.layout(ws1), [[2]])
        XCTAssertTrue(fixture.layout(ws2).isEmpty)
        let afterGatherCounts = fixture.engine.layoutHistoryCounts(in: ws3)
        XCTAssertEqual(afterGatherCounts.undo, 1)
        XCTAssertEqual(afterGatherCounts.redo, 0)

        XCTAssertTrue(fixture.handler.stepLayoutHistory(.undo, in: ws3))
        XCTAssertTrue(fixture.layout(ws3).isEmpty)
        XCTAssertEqual(fixture.layout(ws1), [[1], [2]])
        XCTAssertEqual(fixture.layout(ws2), [[3]])

        XCTAssertTrue(fixture.handler.stepLayoutHistory(.redo, in: ws3))
        XCTAssertEqual(fixture.layout(ws3), [[1, 3]])
    }

    func testEmptyWorkspaceCommandPaletteSummonJoinRecordsNiriUndoForWindowsAndChromeTabs() async throws {
        let recorder = ChromeTabRecorder()
        let fixture = CommandPaletteFocusFixture { environment in
            environment.shiftSideState = { _ in recorder.shiftSide }
            environment.fetchChromeTabs = { _, _ in recorder.tabsToReturn }
            environment.selectChromeTab = { _, tabId in
                recorder.selectedTabIds.append(tabId)
                return ChromeTabSelectionResult(chromeWindowId: "889", tabId: tabId)
            }
            environment.stopFileSearch = {}
            environment.stopApplicationSearch = {}
        }
        defer { fixture.cleanup() }

        let controller = fixture.controller
        let monitor = NiriGatherFixture.monitor(displayId: 9129)
        controller.workspaceManager.applyMonitorConfigurationChange([monitor])
        let workspaceNames = ["1", "2", "3", "4", "5"]
        let nameSet = Set(workspaceNames)
        controller.settings.workspaces.configurations.removeAll { nameSet.contains($0.name) }
        for name in workspaceNames {
            controller.settings.workspaces.configurations.append(
                WorkspaceConfiguration(name: name, monitorAssignment: .main, layoutType: .niri)
            )
        }
        controller.workspaceManager.applySettings()
        controller.niriLayoutHandler.enableNiriLayout()
        controller.syncMonitorsToNiriEngine()

        let ws1 = try XCTUnwrap(controller.workspaceManager.workspaceId(for: "1", createIfMissing: true))
        let ws2 = try XCTUnwrap(controller.workspaceManager.workspaceId(for: "2", createIfMissing: true))
        let ws3 = try XCTUnwrap(controller.workspaceManager.workspaceId(for: "3", createIfMissing: true))
        let ws4 = try XCTUnwrap(controller.workspaceManager.workspaceId(for: "4", createIfMissing: true))
        let ws5 = try XCTUnwrap(controller.workspaceManager.workspaceId(for: "5", createIfMissing: true))

        let win1 = WindowToken(pid: 91_291, windowId: 91_291)
        let chrome = WindowToken(pid: 91_292, windowId: 91_292)
        let engine = try XCTUnwrap(controller.niriEngine)
        for (token, ws) in [(win1, ws1), (chrome, ws2)] {
            _ = WindowAdmissionTestSupport.track(token, in: ws, controller: controller)
            controller.workspaceManager.withEngineMutationScope(in: ws) {
                _ = engine.addWindow(token: token, to: ws, afterSelection: nil)
            }
        }
        registerApp(
            controller,
            token: chrome,
            name: "Google Chrome",
            bundleId: ChromeAppleScriptBridge.googleChromeBundleId
        )
        controller.chromeTabRegistry.recordAssociation(token: chrome, chromeWindowId: "889")
        recorder.tabsToReturn = [
            ChromeTabEntry(
                tabId: "tab-empty",
                chromeWindowId: "889",
                title: "Empty Workspace Tab",
                url: "https://example.com/empty",
                profileName: nil,
                windowToken: chrome,
                workspaceName: "2"
            )
        ]

        XCTAssertTrue(controller.workspaceManager.setActiveWorkspace(ws5, on: monitor.id))
        controller.workspaceManager.withEngineMutationScope(in: ws5) {
            let root = engine.ensureState(for: ws5).root
            let placeholder = NiriContainer()
            placeholder.isLiveDropSpace = true
            root.appendChild(placeholder)
        }
        let win1Handle = try XCTUnwrap(controller.workspaceManager.handle(for: win1))
        XCTAssertFalse(controller.moveCommandPaletteWindowToEmptyWorkspace(win1Handle, to: ws5))
        XCTAssertEqual(controller.workspaceManager.workspace(for: win1), ws1)

        XCTAssertTrue(controller.workspaceManager.setActiveWorkspace(ws3, on: monitor.id))
        XCTAssertTrue(engine.columns(in: ws3).isEmpty)
        _ = try fixture.show(mode: .windows)
        fixture.palette.expandResults()
        fixture.palette.selectedItemID = .window(win1)
        recorder.shiftSide = CommandPaletteShiftSideState(left: false, right: true)
        XCTAssertTrue(fixture.palette.handleKeyDown(try CommandPaletteTestShortcuts.event(.summonJoin)))
        XCTAssertEqual(controller.workspaceManager.workspace(for: win1), ws3)
        XCTAssertEqual(engine.layoutHistoryCounts(in: ws3).undo, 1)

        XCTAssertTrue(controller.niriLayoutHandler.stepLayoutHistory(.undo, in: ws3))
        XCTAssertEqual(controller.workspaceManager.workspace(for: win1), ws1)
        XCTAssertEqual(controller.workspaceManager.windowCount(in: ws3), 0)
        XCTAssertTrue(controller.niriLayoutHandler.stepLayoutHistory(.redo, in: ws3))
        XCTAssertEqual(controller.workspaceManager.workspace(for: win1), ws3)

        XCTAssertTrue(controller.workspaceManager.setActiveWorkspace(ws4, on: monitor.id))
        controller.workspaceManager.withEngineMutationScope {
            engine.removeWorkspaceState(ws4)
        }
        XCTAssertNil(engine.root(for: ws4))
        controller.settings.commandPalette.unifiedSearch = true
        controller.settings.commandPalette.searchedModes = [.windows, .clipboard]
        _ = try fixture.show()
        fixture.palette.searchText = "empty"
        await waitUntil { fixture.palette.unifiedSelectionList.contains(.browserTab("tab-empty")) }
        fixture.palette.highlightUnifiedRow(.browserTab("tab-empty"))
        recorder.shiftSide = CommandPaletteShiftSideState(left: false, right: true)
        XCTAssertTrue(fixture.palette.handleKeyDown(try CommandPaletteTestShortcuts.event(.summonJoin)))
        await waitUntil { controller.workspaceManager.workspace(for: chrome) == ws4 }
        XCTAssertEqual(recorder.selectedTabIds, ["tab-empty"])
        XCTAssertEqual(engine.layoutHistoryCounts(in: ws4).undo, 1)

        XCTAssertTrue(controller.niriLayoutHandler.stepLayoutHistory(.undo, in: ws4))
        XCTAssertEqual(controller.workspaceManager.workspace(for: chrome), ws2)
        XCTAssertEqual(controller.workspaceManager.windowCount(in: ws4), 0)
        XCTAssertTrue(controller.niriLayoutHandler.stepLayoutHistory(.redo, in: ws4))
        XCTAssertEqual(controller.workspaceManager.workspace(for: chrome), ws4)
    }

    func testCrossWorkspaceSummonJoinPreservesManualFittedColumnSizingOnSuccessAndRollback() throws {
        try verifyCrossWorkspaceSummonJoinFittedSizing(orientation: .horizontal, displayId: 9130)
        try verifyCrossWorkspaceSummonJoinFittedSizing(orientation: .vertical, displayId: 9133)
        try verifyDestinationUndoRestoresOrPreservesSourceFittedSizing(orientation: .horizontal, displayId: 9134)
        try verifyDestinationUndoRestoresOrPreservesSourceFittedSizing(orientation: .vertical, displayId: 9135)
    }

    func testCrossWorkspaceHistoryUndoPreservesEntryOnSuppressedTransferAndRemotePlaceholder() throws {
        let monitor = NiriGatherFixture.monitor(displayId: 9131)
        let fixture = try NiriGatherFixture(
            prefix: "SuppressedAndPlaceholderReplay",
            monitors: [monitor],
            workspaces: [
                .init(name: "1", layoutType: .niri),
                .init(name: "2", layoutType: .niri),
                .init(name: "3", layoutType: .niri)
            ]
        )
        defer { fixture.controller.layoutRefreshController.resetState() }

        let ws1 = fixture.workspace("1")
        let ws2 = fixture.workspace("2")
        let ws3 = fixture.workspace("3")
        XCTAssertTrue(fixture.manager.setActiveWorkspace(ws3, on: monitor.id))
        fixture.add([1], to: ws1)
        fixture.add([2], to: ws2)

        let handle1 = try XCTUnwrap(fixture.manager.handle(for: fixture.token(1)))
        XCTAssertTrue(fixture.controller.moveCommandPaletteWindowToEmptyWorkspace(handle1, to: ws3))
        XCTAssertEqual(fixture.manager.workspace(for: fixture.token(1)), ws3)
        XCTAssertEqual(fixture.engine.layoutHistoryCounts(in: ws3).undo, 1)

        XCTAssertTrue(fixture.manager.setWindowMinimized(true, token: fixture.token(1)))
        XCTAssertTrue(fixture.manager.isWindowSuppressedByMacOS(fixture.token(1)))
        XCTAssertFalse(fixture.handler.stepLayoutHistory(.undo, in: ws3))
        XCTAssertEqual(fixture.manager.workspace(for: fixture.token(1)), ws3)
        XCTAssertEqual(fixture.engine.layoutHistoryCounts(in: ws3).undo, 1)
        XCTAssertTrue(fixture.manager.setWindowMinimized(false, token: fixture.token(1)))

        let dropSpace = NiriContainer()
        dropSpace.isLiveDropSpace = true
        fixture.manager.withEngineMutationScope(in: ws1) {
            fixture.engine.root(for: ws1)?.appendChild(dropSpace)
        }
        XCTAssertFalse(fixture.handler.stepLayoutHistory(.undo, in: ws3))
        XCTAssertEqual(fixture.manager.workspace(for: fixture.token(1)), ws3)
        XCTAssertEqual(fixture.engine.layoutHistoryCounts(in: ws3).undo, 1)
        XCTAssertTrue(fixture.engine.hasLiveDragPlaceholders(in: ws1))
        fixture.manager.withEngineMutationScope(in: ws1) {
            dropSpace.remove()
        }

        XCTAssertTrue(fixture.handler.stepLayoutHistory(.undo, in: ws3))
        XCTAssertEqual(fixture.manager.workspace(for: fixture.token(1)), ws1)
        XCTAssertTrue(fixture.layout(ws3).isEmpty)
        XCTAssertEqual(fixture.engine.layoutHistoryCounts(in: ws3).redo, 1)

        let homeSpot = NiriContainer()
        homeSpot.isLiveHomeSpot = true
        fixture.manager.withEngineMutationScope(in: ws1) {
            fixture.engine.root(for: ws1)?.appendChild(homeSpot)
        }
        XCTAssertFalse(fixture.handler.stepLayoutHistory(.redo, in: ws3))
        XCTAssertEqual(fixture.manager.workspace(for: fixture.token(1)), ws1)
        XCTAssertEqual(fixture.engine.layoutHistoryCounts(in: ws3).redo, 1)
        XCTAssertTrue(fixture.engine.hasLiveDragPlaceholders(in: ws1))
        fixture.manager.withEngineMutationScope(in: ws1) {
            homeSpot.remove()
        }

        XCTAssertTrue(fixture.handler.stepLayoutHistory(.redo, in: ws3))
        XCTAssertEqual(fixture.manager.workspace(for: fixture.token(1)), ws3)
    }

    func testCrossWorkspaceUndoPreservesSurvivingSourceActiveTabByIdentity() throws {
        let monitor = NiriGatherFixture.monitor(displayId: 9132)
        let fixture = try NiriGatherFixture(
            prefix: "SurvivingTabIdentity",
            monitors: [monitor],
            workspaces: [
                .init(name: "1", layoutType: .niri),
                .init(name: "2", layoutType: .niri)
            ]
        )
        defer { fixture.controller.layoutRefreshController.resetState() }

        let ws1 = fixture.workspace("1")
        let ws2 = fixture.workspace("2")
        XCTAssertTrue(fixture.manager.setActiveWorkspace(ws1, on: monitor.id))
        fixture.add([1, 2], to: ws1)
        fixture.add([3, 4, 5], to: ws2)
        fixture.stack(4, onto: 3, in: ws2)
        fixture.stack(5, onto: 3, in: ws2)
        fixture.manager.withEngineMutationScope(in: ws2) {
            guard let sourceCol = fixture.engine.columns(in: ws2).first else {
                return XCTFail("Missing source column")
            }
            sourceCol.displayMode = .tabbed
            sourceCol.setActiveTileIdx(2)
            fixture.engine.updateTabbedColumnVisibility(column: sourceCol)
        }
        let initialCol = try XCTUnwrap(fixture.engine.columns(in: ws2).first)
        XCTAssertEqual(initialCol.activeWindow?.token, fixture.token(5))
        XCTAssertFalse(try XCTUnwrap(fixture.node(5, in: ws2)).isHiddenInTabbedMode)

        fixture.select(1, in: ws1)
        _ = fixture.manager.setManagedFocus(fixture.token(1), in: ws1, onMonitor: monitor.id)
        let handle3 = try XCTUnwrap(fixture.manager.handle(for: fixture.token(3)))
        XCTAssertEqual(
            fixture.controller.windowActionHandler.summonAndJoinSideColumnOutcome(
                handle: handle3, side: .right, anchorToken: fixture.token(1), anchorWorkspaceId: ws1
            ),
            .summoned
        )
        XCTAssertEqual(fixture.layout(ws2), [[4, 5]])
        let survivingCol = try XCTUnwrap(fixture.engine.columns(in: ws2).first)
        XCTAssertEqual(survivingCol.activeTileIdx, 1)
        XCTAssertEqual(survivingCol.activeWindow?.token, fixture.token(5))

        XCTAssertTrue(fixture.handler.stepLayoutHistory(.undo, in: ws1))
        XCTAssertEqual(fixture.layout(ws2), [[3, 4, 5]])
        let restoredCol = try XCTUnwrap(fixture.engine.columns(in: ws2).first)
        XCTAssertEqual(restoredCol.activeTileIdx, 2)
        XCTAssertEqual(restoredCol.activeWindow?.token, fixture.token(5))
        XCTAssertFalse(try XCTUnwrap(fixture.node(5, in: ws2)).isHiddenInTabbedMode)
        XCTAssertTrue(try XCTUnwrap(fixture.node(3, in: ws2)).isHiddenInTabbedMode)
        XCTAssertTrue(try XCTUnwrap(fixture.node(4, in: ws2)).isHiddenInTabbedMode)
    }

    func testDwindleInitiatedMixedRedoRefusesWhenNiriTargetHasLivePlaceholder() throws {
        let monitor = NiriGatherFixture.monitor(displayId: 9136)
        let fixture = try NiriGatherFixture(
            prefix: "DwindleMixedRedoPlaceholder",
            monitors: [monitor],
            workspaces: [
                .init(name: "1", layoutType: .niri),
                .init(name: "2", layoutType: .dwindle)
            ]
        )
        defer { fixture.controller.layoutRefreshController.resetState() }

        let ws1 = fixture.workspace("1")
        let ws2 = fixture.workspace("2")
        XCTAssertTrue(fixture.manager.setActiveWorkspace(ws1, on: monitor.id))
        fixture.add([1, 2], to: ws1)
        fixture.add([3, 4], to: ws2)
        fixture.select(1, in: ws1)
        _ = fixture.manager.setManagedFocus(fixture.token(1), in: ws1, onMonitor: monitor.id)

        let handle3 = try XCTUnwrap(fixture.manager.handle(for: fixture.token(3)))
        XCTAssertEqual(
            fixture.controller.windowActionHandler.summonAndJoinSideColumnOutcome(
                handle: handle3, side: .right, anchorToken: fixture.token(1), anchorWorkspaceId: ws1
            ),
            .summoned
        )
        XCTAssertEqual(fixture.manager.workspace(for: fixture.token(3)), ws1)

        XCTAssertTrue(fixture.controller.dwindleLayoutHandler.stepLayoutHistory(.undo, in: ws2))
        XCTAssertEqual(fixture.manager.workspace(for: fixture.token(3)), ws2)

        let dropSpace = NiriContainer()
        dropSpace.isLiveDropSpace = true
        fixture.manager.withEngineMutationScope(in: ws1) {
            fixture.engine.root(for: ws1)?.appendChild(dropSpace)
        }
        XCTAssertFalse(fixture.controller.dwindleLayoutHandler.stepLayoutHistory(.redo, in: ws2))
        XCTAssertEqual(fixture.manager.workspace(for: fixture.token(3)), ws2)
        XCTAssertTrue(fixture.engine.hasLiveDragPlaceholders(in: ws1))
        fixture.manager.withEngineMutationScope(in: ws1) {
            dropSpace.remove()
        }

        XCTAssertTrue(fixture.controller.dwindleLayoutHandler.stepLayoutHistory(.redo, in: ws2))
        XCTAssertEqual(fixture.manager.workspace(for: fixture.token(3)), ws1)
    }

    func testPartialGatherUndoDoesNotRestoreExcludedWorkspaceOrTouchItsPlaceholder() throws {
        let monitor = NiriGatherFixture.monitor(displayId: 9137)
        let fixture = try NiriGatherFixture(
            prefix: "PartialGatherUndoExclusion",
            monitors: [monitor],
            workspaces: [
                .init(name: "1", layoutType: .niri),
                .init(name: "2", layoutType: .niri),
                .init(name: "3", layoutType: .niri)
            ]
        )
        defer { fixture.controller.layoutRefreshController.resetState() }

        let wsA = fixture.workspace("1")
        let wsB = fixture.workspace("2")
        let wsC = fixture.workspace("3")
        XCTAssertTrue(fixture.manager.setActiveWorkspace(wsC, on: monitor.id))
        fixture.add([1], to: wsA)
        fixture.add([2], to: wsB)

        let bundleId = "com.example.partial-gather-undo"
        registerApp(fixture.controller, token: fixture.token(1), name: "GatherApp", bundleId: bundleId)
        registerApp(fixture.controller, token: fixture.token(2), name: "GatherApp", bundleId: bundleId)
        XCTAssertEqual(fixture.controller.gatherAppWindows(bundleId: bundleId), .executed)
        XCTAssertEqual(fixture.layout(wsC), [[1, 2]])

        XCTAssertTrue(fixture.handler.stepLayoutHistory(.undo, in: wsA))
        XCTAssertEqual(fixture.layout(wsA), [[1]])
        XCTAssertEqual(fixture.layout(wsC), [[2]])

        let placeholder = NiriContainer()
        placeholder.isLiveDropSpace = true
        fixture.manager.withEngineMutationScope(in: wsA) {
            fixture.engine.columns(in: wsA).first?.width = .fixed(640)
            fixture.engine.root(for: wsA)?.appendChild(placeholder)
        }

        XCTAssertTrue(fixture.handler.stepLayoutHistory(.undo, in: wsC))
        XCTAssertTrue(fixture.layout(wsC).isEmpty)
        XCTAssertEqual(fixture.layout(wsB), [[2]])
        XCTAssertEqual(fixture.engine.columns(in: wsA).first?.width, .fixed(640))
        XCTAssertTrue(fixture.engine.hasLiveDragPlaceholders(in: wsA))
    }

    func testLocalNiriUndoPreservesEntryWhenStandaloneLivePlaceholderExists() throws {
        let monitor = NiriGatherFixture.monitor(displayId: 9138)
        let fixture = try NiriGatherFixture(
            prefix: "LocalPlaceholderUndoGuard",
            monitors: [monitor],
            workspaces: [
                .init(name: "1", layoutType: .niri)
            ]
        )
        defer { fixture.controller.layoutRefreshController.resetState() }

        let ws1 = fixture.workspace("1")
        XCTAssertTrue(fixture.manager.setActiveWorkspace(ws1, on: monitor.id))
        fixture.add([1, 2, 3], to: ws1)
        fixture.select(1, in: ws1)
        _ = fixture.manager.setManagedFocus(fixture.token(1), in: ws1, onMonitor: monitor.id)

        let handle3 = try XCTUnwrap(fixture.manager.handle(for: fixture.token(3)))
        XCTAssertEqual(
            fixture.controller.windowActionHandler.summonAndJoinSideColumnOutcome(
                handle: handle3, side: .right, anchorToken: fixture.token(1), anchorWorkspaceId: ws1
            ),
            .summoned
        )
        XCTAssertEqual(fixture.layout(ws1), [[1], [2, 3]])
        XCTAssertEqual(fixture.engine.layoutHistoryCounts(in: ws1).undo, 1)

        let placeholder = NiriContainer()
        placeholder.isLiveDropSpace = true
        fixture.manager.withEngineMutationScope(in: ws1) {
            fixture.engine.root(for: ws1)?.appendChild(placeholder)
        }
        XCTAssertFalse(fixture.handler.stepLayoutHistory(.undo, in: ws1))
        XCTAssertNil(fixture.engine.stepLayoutHistory(.undo, in: ws1, focused: fixture.token(1)))
        XCTAssertEqual(fixture.engine.layoutHistoryCounts(in: ws1).undo, 1)
        XCTAssertEqual(fixture.layout(ws1).filter { !$0.isEmpty }, [[1], [2, 3]])
        XCTAssertTrue(fixture.engine.hasLiveDragPlaceholders(in: ws1))
        fixture.manager.withEngineMutationScope(in: ws1) {
            placeholder.remove()
        }

        XCTAssertTrue(fixture.handler.stepLayoutHistory(.undo, in: ws1))
        XCTAssertEqual(fixture.layout(ws1), [[1], [2], [3]])
    }

    func testSourceInitiatedUndoRestoresDestinationNormalStackAndSizingForNiriAndDwindle() throws {
        try verifySourceInitiatedUndoRestoresDestination(sourceIsDwindle: false, displayId: 9139)
        try verifySourceInitiatedUndoRestoresDestination(sourceIsDwindle: true, displayId: 9140)
    }

    func testAwayRestorationPreservesIndependentSurvivorTabReordering() throws {
        let monitor = NiriGatherFixture.monitor(displayId: 9141)
        let fixture = try NiriGatherFixture(
            prefix: "AwayReorderPreservation",
            monitors: [monitor],
            workspaces: [
                .init(name: "1", layoutType: .niri),
                .init(name: "2", layoutType: .niri)
            ]
        )
        defer { fixture.controller.layoutRefreshController.resetState() }

        let ws1 = fixture.workspace("1")
        let ws2 = fixture.workspace("2")
        XCTAssertTrue(fixture.manager.setActiveWorkspace(ws1, on: monitor.id))
        fixture.add([1, 2], to: ws1)
        fixture.add([3, 4, 5], to: ws2)
        fixture.stack(4, onto: 3, in: ws2)
        fixture.stack(5, onto: 3, in: ws2)
        fixture.manager.withEngineMutationScope(in: ws2) {
            guard let sourceCol = fixture.engine.columns(in: ws2).first else {
                return XCTFail("Missing source column")
            }
            sourceCol.displayMode = .tabbed
            sourceCol.setActiveTileIdx(2)
            fixture.engine.updateTabbedColumnVisibility(column: sourceCol)
        }

        fixture.select(1, in: ws1)
        _ = fixture.manager.setManagedFocus(fixture.token(1), in: ws1, onMonitor: monitor.id)
        let handle3 = try XCTUnwrap(fixture.manager.handle(for: fixture.token(3)))
        XCTAssertEqual(
            fixture.controller.windowActionHandler.summonAndJoinSideColumnOutcome(
                handle: handle3, side: .right, anchorToken: fixture.token(1), anchorWorkspaceId: ws1
            ),
            .summoned
        )
        XCTAssertEqual(fixture.layout(ws2), [[4, 5]])

        fixture.manager.withEngineMutationScope(in: ws2) {
            guard let col = fixture.engine.columns(in: ws2).first,
                  let node5 = fixture.node(5, in: ws2)
            else {
                return XCTFail("Missing surviving tab column")
            }
            col.insertChild(node5, at: 0)
            col.setActiveTileIdx(0)
            fixture.engine.updateTabbedColumnVisibility(column: col)
        }
        XCTAssertEqual(fixture.layout(ws2), [[5, 4]])

        XCTAssertTrue(fixture.handler.stepLayoutHistory(.undo, in: ws1))
        XCTAssertEqual(fixture.layout(ws2), [[5, 3, 4]])
        let restoredCol = try XCTUnwrap(fixture.engine.columns(in: ws2).first)
        XCTAssertEqual(restoredCol.activeWindow?.token, fixture.token(5))
        XCTAssertEqual(restoredCol.activeTileIdx, 0)
        XCTAssertFalse(try XCTUnwrap(fixture.node(5, in: ws2)).isHiddenInTabbedMode)
        XCTAssertTrue(try XCTUnwrap(fixture.node(3, in: ws2)).isHiddenInTabbedMode)
        XCTAssertTrue(try XCTUnwrap(fixture.node(4, in: ws2)).isHiddenInTabbedMode)
    }

    func testOrdinaryChromeTabSelectionRejectsConflictingFocusedChromeWindowAssociation() async throws {
        let recorder = ChromeTabRecorder()
        var navigatedTokens: [WindowToken] = []
        var summonedRightTokens: [WindowToken] = []
        let fixture = CommandPaletteFocusFixture { environment in
            environment.shiftSideState = { _ in recorder.shiftSide }
            environment.fetchChromeTabs = { _, _ in recorder.tabsToReturn }
            environment.selectChromeTab = { _, tabId in
                recorder.selectedTabIds.append(tabId)
                return ChromeTabSelectionResult(chromeWindowId: "502", tabId: tabId)
            }
            environment.summonWindowRight = { _, handle, _, _ in
                summonedRightTokens.append(handle.id)
            }
            environment.navigateToWindow = { _, handle in
                navigatedTokens.append(handle.id)
            }
            environment.stopFileSearch = {}
            environment.stopApplicationSearch = {}
        }
        defer { fixture.cleanup() }

        let controller = fixture.controller
        let ws1 = try XCTUnwrap(controller.workspaceManager.workspaceId(for: "1", createIfMissing: true))
        let ws2 = try XCTUnwrap(controller.workspaceManager.workspaceId(for: "2", createIfMissing: true))
        let anchor = WindowToken(pid: 91_421, windowId: 91_421)
        let chromeA = WindowToken(pid: 91_422, windowId: 91_422)
        for (token, ws) in [(anchor, ws1), (chromeA, ws2)] {
            _ = controller.workspaceManager.addWindow(
                WindowAdmissionTestSupport.axRef(for: token),
                pid: token.pid,
                windowId: token.windowId,
                to: ws
            )
        }
        registerApp(
            controller,
            token: chromeA,
            name: "Google Chrome",
            bundleId: ChromeAppleScriptBridge.googleChromeBundleId
        )
        controller.chromeTabRegistry.recordAssociation(token: chromeA, chromeWindowId: "501")
        _ = controller.workspaceManager.setManagedFocus(chromeA, in: ws2, onMonitor: nil)
        XCTAssertEqual(controller.workspaceManager.nativeManagedFocusToken, chromeA)

        recorder.tabsToReturn = [
            ChromeTabEntry(
                tabId: "tab-502",
                chromeWindowId: "502",
                title: "Moved Unindexed Window Tab",
                url: "https://example.com/unindexed-502",
                profileName: nil,
                windowToken: nil,
                workspaceName: nil
            )
        ]

        _ = try fixture.show(mode: .windows)
        fixture.palette.searchText = "unindexed-502"
        await waitUntil { fixture.palette.filteredBrowserTabs.map(\.id) == ["tab-502"] }
        fixture.palette.selectedItemID = .browserTab("tab-502")
        fixture.palette.selectCurrent(trigger: .alternate)
        await waitUntil { recorder.selectedTabIds.count == 1 }
        for _ in 0 ..< 5 {
            await Task.yield()
        }

        _ = try fixture.show(mode: .windows)
        fixture.palette.searchText = "unindexed-502"
        await waitUntil { fixture.palette.filteredBrowserTabs.map(\.id) == ["tab-502"] }
        fixture.palette.selectedItemID = .browserTab("tab-502")
        fixture.palette.selectCurrent(trigger: .primary)
        await waitUntil { recorder.selectedTabIds.count == 2 }
        for _ in 0 ..< 5 {
            await Task.yield()
        }

        XCTAssertEqual(recorder.selectedTabIds, ["tab-502", "tab-502"])
        XCTAssertTrue(summonedRightTokens.isEmpty)
        XCTAssertTrue(navigatedTokens.isEmpty)
        XCTAssertEqual(controller.chromeTabRegistry.associatedChromeWindowId(for: chromeA), "501")
    }

    private func verifySourceInitiatedUndoRestoresDestination(
        sourceIsDwindle: Bool,
        displayId: UInt32
    ) throws {
        let monitor = NiriGatherFixture.monitor(displayId: displayId)
        let fixture = try NiriGatherFixture(
            prefix: sourceIsDwindle ? "DwindleSourceUndoDest" : "NiriSourceUndoDest",
            monitors: [monitor],
            workspaces: [
                .init(name: "1", layoutType: .niri),
                .init(name: "2", layoutType: sourceIsDwindle ? .dwindle : .niri)
            ]
        )
        defer { fixture.controller.layoutRefreshController.resetState() }

        let wsDest = fixture.workspace("1")
        let wsSource = fixture.workspace("2")
        XCTAssertTrue(fixture.manager.setActiveWorkspace(wsDest, on: monitor.id))
        fixture.add([1, 2, 3], to: wsDest)
        fixture.stack(3, onto: 2, in: wsDest)
        fixture.add(sourceIsDwindle ? [4, 5] : [4], to: wsSource)
        fixture.manager.withEngineMutationScope(in: wsDest) {
            let cols = fixture.engine.columns(in: wsDest)
            guard cols.count == 2,
                  let node2 = fixture.node(2, in: wsDest),
                  let node3 = fixture.node(3, in: wsDest)
            else {
                return XCTFail("Missing destination columns")
            }
            cols[1].displayMode = .normal
            cols[1].width = .fixed(520)
            node2.height = .auto(weight: 0.7)
            node3.height = .auto(weight: 0.3)
        }

        let performUndo: @MainActor () -> Bool = {
            sourceIsDwindle
                ? fixture.controller.dwindleLayoutHandler.stepLayoutHistory(.undo, in: wsSource)
                : fixture.handler.stepLayoutHistory(.undo, in: wsSource)
        }
        let performRedo: @MainActor () -> Bool = {
            sourceIsDwindle
                ? fixture.controller.dwindleLayoutHandler.stepLayoutHistory(.redo, in: wsSource)
                : fixture.handler.stepLayoutHistory(.redo, in: wsSource)
        }

        fixture.select(1, in: wsDest)
        _ = fixture.manager.setManagedFocus(fixture.token(1), in: wsDest, onMonitor: monitor.id)
        let handle4 = try XCTUnwrap(fixture.manager.handle(for: fixture.token(4)))
        XCTAssertEqual(
            fixture.controller.windowActionHandler.summonAndJoinSideColumnOutcome(
                handle: handle4, side: .right, anchorToken: fixture.token(1), anchorWorkspaceId: wsDest
            ),
            .summoned
        )
        XCTAssertEqual(fixture.layout(wsDest), [[1], [2, 3, 4]])
        XCTAssertEqual(fixture.engine.columns(in: wsDest)[1].displayMode, .tabbed)
        XCTAssertTrue(try XCTUnwrap(fixture.node(2, in: wsDest)).isHiddenInTabbedMode)
        XCTAssertTrue(try XCTUnwrap(fixture.node(3, in: wsDest)).isHiddenInTabbedMode)

        XCTAssertTrue(performUndo())
        XCTAssertEqual(fixture.manager.workspace(for: fixture.token(4)), wsSource)
        XCTAssertEqual(fixture.layout(wsDest), [[1], [2, 3]])
        let restoredCol = try XCTUnwrap(fixture.engine.columns(in: wsDest).last)
        XCTAssertEqual(restoredCol.displayMode, .normal)
        XCTAssertEqual(restoredCol.width, .fixed(520))
        let restored2 = try XCTUnwrap(fixture.node(2, in: wsDest))
        let restored3 = try XCTUnwrap(fixture.node(3, in: wsDest))
        XCTAssertFalse(restored2.isHiddenInTabbedMode)
        XCTAssertFalse(restored3.isHiddenInTabbedMode)
        XCTAssertEqual(restored2.height, .auto(weight: 0.7))
        XCTAssertEqual(restored3.height, .auto(weight: 0.3))

        XCTAssertTrue(performRedo())
        XCTAssertEqual(fixture.layout(wsDest), [[1], [2, 3, 4]])
        let redoneCol = try XCTUnwrap(fixture.engine.columns(in: wsDest).last)
        XCTAssertEqual(redoneCol.displayMode, .tabbed)
        XCTAssertTrue(try XCTUnwrap(fixture.node(2, in: wsDest)).isHiddenInTabbedMode)
        XCTAssertTrue(try XCTUnwrap(fixture.node(3, in: wsDest)).isHiddenInTabbedMode)

        XCTAssertTrue(performUndo())
        XCTAssertEqual(fixture.manager.workspace(for: fixture.token(4)), wsSource)
        XCTAssertEqual(fixture.layout(wsDest), [[1], [2, 3]])
        let secondUndoCol = try XCTUnwrap(fixture.engine.columns(in: wsDest).last)
        XCTAssertEqual(secondUndoCol.displayMode, .normal)
        XCTAssertEqual(secondUndoCol.width, .fixed(520))
        XCTAssertFalse(try XCTUnwrap(fixture.node(2, in: wsDest)).isHiddenInTabbedMode)
        XCTAssertFalse(try XCTUnwrap(fixture.node(3, in: wsDest)).isHiddenInTabbedMode)
        XCTAssertEqual(try XCTUnwrap(fixture.node(2, in: wsDest)).height, .auto(weight: 0.7))
        XCTAssertEqual(try XCTUnwrap(fixture.node(3, in: wsDest)).height, .auto(weight: 0.3))

        fixture.select(1, in: wsDest)
        _ = fixture.manager.setManagedFocus(fixture.token(1), in: wsDest, onMonitor: monitor.id)
        XCTAssertEqual(
            fixture.controller.windowActionHandler.summonAndJoinSideColumnOutcome(
                handle: handle4, side: .right, anchorToken: fixture.token(1), anchorWorkspaceId: wsDest
            ),
            .summoned
        )
        fixture.manager.withEngineMutationScope(in: wsDest) {
            fixture.engine.columns(in: wsDest)[1].width = .fixed(640)
        }
        XCTAssertTrue(performUndo())
        XCTAssertEqual(fixture.manager.workspace(for: fixture.token(4)), wsSource)
        XCTAssertEqual(fixture.layout(wsDest), [[1], [2, 3]])
        let editedCol = try XCTUnwrap(fixture.engine.columns(in: wsDest).last)
        XCTAssertEqual(editedCol.width, .fixed(640))
        XCTAssertEqual(editedCol.displayMode, .tabbed)

        fixture.manager.withEngineMutationScope(in: wsDest) {
            let cols = fixture.engine.columns(in: wsDest)
            guard cols.count == 2,
                  let node2 = fixture.node(2, in: wsDest),
                  let node3 = fixture.node(3, in: wsDest)
            else { return }
            cols[1].displayMode = .normal
            cols[1].width = .fixed(520)
            node2.height = .auto(weight: 0.7)
            node3.height = .auto(weight: 0.3)
            fixture.engine.updateTabbedColumnVisibility(column: cols[1])
        }
        fixture.select(1, in: wsDest)
        _ = fixture.manager.setManagedFocus(fixture.token(1), in: wsDest, onMonitor: monitor.id)
        XCTAssertEqual(
            fixture.controller.windowActionHandler.summonAndJoinSideColumnOutcome(
                handle: handle4, side: .right, anchorToken: fixture.token(1), anchorWorkspaceId: wsDest
            ),
            .summoned
        )
        XCTAssertTrue(performUndo())
        fixture.manager.withEngineMutationScope(in: wsDest) {
            fixture.engine.columns(in: wsDest)[1].width = .fixed(610)
        }
        XCTAssertTrue(performRedo())
        XCTAssertEqual(fixture.layout(wsDest), [[1], [2, 3, 4]])
        let preservedRedoCol = try XCTUnwrap(fixture.engine.columns(in: wsDest).last)
        XCTAssertEqual(preservedRedoCol.width, .fixed(610))
        XCTAssertEqual(preservedRedoCol.displayMode, .normal)
    }

    func testSourceInitiatedUndoRestoresPreviouslyActiveDestinationTabAndPreservesIndependentTabSwitch() throws {
        let monitor = NiriGatherFixture.monitor(displayId: 9103)
        let fixture = try NiriGatherFixture(
            prefix: "SourceUndoTabbedIdentity",
            monitors: [monitor],
            workspaces: [
                .init(name: "1", layoutType: .niri),
                .init(name: "2", layoutType: .niri)
            ]
        )
        defer { fixture.controller.layoutRefreshController.resetState() }

        let wsDest = fixture.workspace("1")
        let wsSource = fixture.workspace("2")
        XCTAssertTrue(fixture.manager.setActiveWorkspace(wsDest, on: monitor.id))
        fixture.add([1, 2, 3], to: wsDest)
        fixture.stack(3, onto: 2, in: wsDest)
        fixture.add([4, 5], to: wsSource)

        fixture.manager.withEngineMutationScope(in: wsDest) {
            let cols = fixture.engine.columns(in: wsDest)
            guard cols.count == 2 else { return XCTFail("Missing destination columns") }
            cols[1].displayMode = .tabbed
            cols[1].setActiveTileIdx(0)
            fixture.engine.updateTabbedColumnVisibility(column: cols[1])
        }
        XCTAssertFalse(try XCTUnwrap(fixture.node(2, in: wsDest)).isHiddenInTabbedMode)
        XCTAssertTrue(try XCTUnwrap(fixture.node(3, in: wsDest)).isHiddenInTabbedMode)

        fixture.select(1, in: wsDest)
        _ = fixture.manager.setManagedFocus(fixture.token(1), in: wsDest, onMonitor: monitor.id)
        let handle4 = try XCTUnwrap(fixture.manager.handle(for: fixture.token(4)))
        XCTAssertEqual(
            fixture.controller.windowActionHandler.summonAndJoinSideColumnOutcome(
                handle: handle4, side: .right, anchorToken: fixture.token(1), anchorWorkspaceId: wsDest
            ),
            .summoned
        )
        XCTAssertEqual(fixture.layout(wsDest), [[1], [2, 3, 4]])
        XCTAssertFalse(try XCTUnwrap(fixture.node(4, in: wsDest)).isHiddenInTabbedMode)
        XCTAssertTrue(try XCTUnwrap(fixture.node(2, in: wsDest)).isHiddenInTabbedMode)

        XCTAssertTrue(fixture.handler.stepLayoutHistory(.undo, in: wsSource))
        XCTAssertEqual(fixture.layout(wsDest), [[1], [2, 3]])
        XCTAssertEqual(try XCTUnwrap(fixture.engine.columns(in: wsDest).last).activeTileIdx, 0)
        XCTAssertFalse(try XCTUnwrap(fixture.node(2, in: wsDest)).isHiddenInTabbedMode)
        XCTAssertTrue(try XCTUnwrap(fixture.node(3, in: wsDest)).isHiddenInTabbedMode)

        XCTAssertTrue(fixture.handler.stepLayoutHistory(.redo, in: wsSource))
        XCTAssertEqual(fixture.layout(wsDest), [[1], [2, 3, 4]])
        XCTAssertFalse(try XCTUnwrap(fixture.node(4, in: wsDest)).isHiddenInTabbedMode)
        XCTAssertTrue(try XCTUnwrap(fixture.node(2, in: wsDest)).isHiddenInTabbedMode)

        fixture.manager.withEngineMutationScope(in: wsDest) {
            let col = fixture.engine.columns(in: wsDest)[1]
            col.setActiveTileIdx(1)
            fixture.engine.updateTabbedColumnVisibility(column: col)
        }
        XCTAssertTrue(fixture.handler.stepLayoutHistory(.undo, in: wsSource))
        XCTAssertEqual(fixture.layout(wsDest), [[1], [2, 3]])
        XCTAssertFalse(try XCTUnwrap(fixture.node(3, in: wsDest)).isHiddenInTabbedMode)
        XCTAssertTrue(try XCTUnwrap(fixture.node(2, in: wsDest)).isHiddenInTabbedMode)

        fixture.manager.withEngineMutationScope(in: wsDest) {
            let col = fixture.engine.columns(in: wsDest)[1]
            col.setActiveTileIdx(0)
            fixture.engine.updateTabbedColumnVisibility(column: col)
        }
        fixture.select(1, in: wsDest)
        _ = fixture.manager.setManagedFocus(fixture.token(1), in: wsDest, onMonitor: monitor.id)
        let handle5 = try XCTUnwrap(fixture.manager.handle(for: fixture.token(5)))
        XCTAssertEqual(
            fixture.controller.windowActionHandler.summonAndJoinSideColumnOutcome(
                handle: handle5, side: .right, anchorToken: fixture.token(1), anchorWorkspaceId: wsDest
            ),
            .summoned
        )
        XCTAssertTrue(fixture.handler.stepLayoutHistory(.undo, in: wsSource))
        XCTAssertEqual(try XCTUnwrap(fixture.engine.columns(in: wsDest).last).activeTileIdx, 0)

        fixture.manager.withEngineMutationScope(in: wsDest) {
            let col = fixture.engine.columns(in: wsDest)[1]
            col.setActiveTileIdx(1)
            fixture.engine.updateTabbedColumnVisibility(column: col)
        }
        XCTAssertTrue(fixture.handler.stepLayoutHistory(.redo, in: wsSource))
        XCTAssertEqual(fixture.layout(wsDest), [[1], [2, 3, 5]])
        XCTAssertFalse(try XCTUnwrap(fixture.node(3, in: wsDest)).isHiddenInTabbedMode)
        XCTAssertTrue(try XCTUnwrap(fixture.node(2, in: wsDest)).isHiddenInTabbedMode)
        XCTAssertTrue(try XCTUnwrap(fixture.node(5, in: wsDest)).isHiddenInTabbedMode)
    }

    func testSourceInitiatedUndoPreservesInterveningDestinationFittedSpanInBothOrientations() throws {
        try verifySourceInitiatedUndoPreservesFittedSpan(orientation: .horizontal, displayId: 9104)
        try verifySourceInitiatedUndoPreservesFittedSpan(orientation: .vertical, displayId: 9105)
    }

    private func verifySourceInitiatedUndoPreservesFittedSpan(
        orientation: Monitor.Orientation,
        displayId: UInt32
    ) throws {
        let (undoFix, undoMon) = try makeFittedSizingFixture(
            prefix: "FittedDestUndo-\(orientation)",
            displayId: displayId,
            orientation: orientation,
            visibleCount: 4
        )
        defer { undoFix.controller.layoutRefreshController.resetState() }

        let undoDest = undoFix.workspace("1")
        let undoSource = undoFix.workspace("2")
        XCTAssertTrue(undoFix.manager.setActiveWorkspace(undoDest, on: undoMon.id))
        undoFix.add([1, 2, 3], to: undoDest)
        undoFix.stack(3, onto: 2, in: undoDest)
        undoFix.add([4], to: undoSource)
        undoFix.select(1, in: undoDest)
        _ = undoFix.manager.setManagedFocus(undoFix.token(1), in: undoDest, onMonitor: undoMon.id)
        runFittedLayout(undoFix, monitor: undoMon, orientation: orientation, in: undoDest)
        XCTAssertEqual(
            try XCTUnwrap(columnFitSpan(undoFix.engine.columns(in: undoDest)[1], orientation: orientation)),
            600,
            accuracy: 0.5
        )

        let handle4 = try XCTUnwrap(undoFix.manager.handle(for: undoFix.token(4)))
        XCTAssertEqual(
            undoFix.controller.windowActionHandler.summonAndJoinSideColumnOutcome(
                handle: handle4, side: .right, anchorToken: undoFix.token(1), anchorWorkspaceId: undoDest
            ),
            .summoned
        )
        undoFix.add([6], to: undoDest)
        runFittedLayout(undoFix, monitor: undoMon, orientation: orientation, in: undoDest)
        XCTAssertEqual(
            try XCTUnwrap(columnFitSpan(undoFix.engine.columns(in: undoDest)[1], orientation: orientation)),
            400,
            accuracy: 0.5
        )

        XCTAssertTrue(undoFix.handler.stepLayoutHistory(.undo, in: undoSource))
        XCTAssertEqual(undoFix.layout(undoDest), [[1], [2, 3], [6]])
        XCTAssertEqual(
            try XCTUnwrap(columnFitSpan(undoFix.engine.columns(in: undoDest)[1], orientation: orientation)),
            400,
            accuracy: 0.5
        )
        XCTAssertEqual(undoFix.engine.columns(in: undoDest)[1].displayMode, .tabbed)

        let (redoFix, redoMon) = try makeFittedSizingFixture(
            prefix: "FittedDestRedo-\(orientation)",
            displayId: displayId + 10,
            orientation: orientation,
            visibleCount: 4
        )
        defer { redoFix.controller.layoutRefreshController.resetState() }

        let redoDest = redoFix.workspace("1")
        let redoSource = redoFix.workspace("2")
        XCTAssertTrue(redoFix.manager.setActiveWorkspace(redoDest, on: redoMon.id))
        redoFix.add([1, 2, 3], to: redoDest)
        redoFix.stack(3, onto: 2, in: redoDest)
        redoFix.add([5], to: redoSource)
        redoFix.select(1, in: redoDest)
        _ = redoFix.manager.setManagedFocus(redoFix.token(1), in: redoDest, onMonitor: redoMon.id)
        runFittedLayout(redoFix, monitor: redoMon, orientation: orientation, in: redoDest)

        let handle5 = try XCTUnwrap(redoFix.manager.handle(for: redoFix.token(5)))
        XCTAssertEqual(
            redoFix.controller.windowActionHandler.summonAndJoinSideColumnOutcome(
                handle: handle5, side: .right, anchorToken: redoFix.token(1), anchorWorkspaceId: redoDest
            ),
            .summoned
        )
        XCTAssertTrue(redoFix.handler.stepLayoutHistory(.undo, in: redoSource))
        XCTAssertEqual(redoFix.engine.columns(in: redoDest)[1].displayMode, .normal)

        redoFix.add([7], to: redoDest)
        runFittedLayout(redoFix, monitor: redoMon, orientation: orientation, in: redoDest)
        XCTAssertEqual(
            try XCTUnwrap(columnFitSpan(redoFix.engine.columns(in: redoDest)[1], orientation: orientation)),
            400,
            accuracy: 0.5
        )

        XCTAssertTrue(redoFix.handler.stepLayoutHistory(.redo, in: redoSource))
        XCTAssertEqual(redoFix.layout(redoDest), [[1], [2, 3, 5], [7]])
        XCTAssertEqual(
            try XCTUnwrap(columnFitSpan(redoFix.engine.columns(in: redoDest)[1], orientation: orientation)),
            400,
            accuracy: 0.5
        )
        XCTAssertEqual(redoFix.engine.columns(in: redoDest)[1].displayMode, .normal)
    }

    func testSourceInitiatedRedoWithVisibleWorkspacesFocusesVisibleTabAfterIndependentTabSwitch() async throws {
        try await verifySourceInitiatedRedoWithVisibleWorkspacesFocusesVisibleTab(
            sourceIsDwindle: false,
            displayBase: 9108
        )
        try await verifySourceInitiatedRedoWithVisibleWorkspacesFocusesVisibleTab(
            sourceIsDwindle: true,
            displayBase: 9110
        )
    }

    private func verifySourceInitiatedRedoWithVisibleWorkspacesFocusesVisibleTab(
        sourceIsDwindle: Bool,
        displayBase: UInt32
    ) async throws {
        let monitorA = NiriGatherFixture.monitor(displayId: displayBase, x: 0, width: 1_200, height: 800)
        let monitorB = NiriGatherFixture.monitor(displayId: displayBase + 1, x: 1_200, width: 1_200, height: 800)
        let fixture = try NiriGatherFixture(
            prefix: sourceIsDwindle ? "DwindleVisibleRedoTab" : "NiriVisibleRedoTab",
            monitors: [monitorA, monitorB],
            workspaces: [
                .init(name: "1", layoutType: .niri, monitor: monitorA),
                .init(name: "2", layoutType: sourceIsDwindle ? .dwindle : .niri, monitor: monitorB)
            ]
        )
        defer { fixture.controller.layoutRefreshController.resetState() }

        let wsDest = fixture.workspace("1")
        let wsSource = fixture.workspace("2")
        XCTAssertTrue(fixture.manager.setActiveWorkspace(wsDest, on: monitorA.id))
        XCTAssertTrue(fixture.manager.setActiveWorkspace(wsSource, on: monitorB.id))
        fixture.add([1, 2, 3], to: wsDest)
        fixture.stack(3, onto: 2, in: wsDest)
        fixture.add(sourceIsDwindle ? [4, 5] : [4], to: wsSource)

        fixture.manager.withEngineMutationScope(in: wsDest) {
            let cols = fixture.engine.columns(in: wsDest)
            guard cols.count == 2 else { return XCTFail("Missing destination columns") }
            cols[1].displayMode = .tabbed
            cols[1].setActiveTileIdx(0)
            fixture.engine.updateTabbedColumnVisibility(column: cols[1])
        }

        let performUndo: @MainActor () -> Bool = {
            sourceIsDwindle
                ? fixture.controller.dwindleLayoutHandler.stepLayoutHistory(.undo, in: wsSource)
                : fixture.handler.stepLayoutHistory(.undo, in: wsSource)
        }
        let performRedo: @MainActor () -> Bool = {
            sourceIsDwindle
                ? fixture.controller.dwindleLayoutHandler.stepLayoutHistory(.redo, in: wsSource)
                : fixture.handler.stepLayoutHistory(.redo, in: wsSource)
        }

        fixture.select(1, in: wsDest)
        _ = fixture.manager.setManagedFocus(fixture.token(1), in: wsDest, onMonitor: monitorA.id)
        let handle4 = try XCTUnwrap(fixture.manager.handle(for: fixture.token(4)))
        XCTAssertEqual(
            fixture.controller.windowActionHandler.summonAndJoinSideColumnOutcome(
                handle: handle4, side: .right, anchorToken: fixture.token(1), anchorWorkspaceId: wsDest
            ),
            .summoned
        )
        await WindowAdmissionTestSupport.drainLayoutRefreshes(fixture.controller)
        XCTAssertEqual(fixture.layout(wsDest), [[1], [2, 3, 4]])

        XCTAssertTrue(performUndo())
        await WindowAdmissionTestSupport.drainLayoutRefreshes(fixture.controller)
        XCTAssertEqual(fixture.layout(wsDest), [[1], [2, 3]])

        fixture.manager.withEngineMutationScope(in: wsDest) {
            let col = fixture.engine.columns(in: wsDest)[1]
            col.setActiveTileIdx(1)
            fixture.engine.updateTabbedColumnVisibility(column: col)
        }
        fixture.select(1, in: wsDest)
        _ = fixture.manager.setManagedFocus(fixture.token(1), in: wsDest, onMonitor: monitorA.id)
        await WindowAdmissionTestSupport.drainLayoutRefreshes(fixture.controller)
        XCTAssertEqual(fixture.manager.niriViewportState(for: wsDest).selectedNodeId, fixture.node(1, in: wsDest)?.id)
        fixture.focusRecorder.operations.removeAll()

        XCTAssertTrue(performRedo())
        await WindowAdmissionTestSupport.drainLayoutRefreshes(fixture.controller)

        XCTAssertEqual(fixture.layout(wsDest), [[1], [2, 3, 4]])
        XCTAssertTrue(try XCTUnwrap(fixture.node(4, in: wsDest)).isHiddenInTabbedMode)
        XCTAssertTrue(try XCTUnwrap(fixture.node(2, in: wsDest)).isHiddenInTabbedMode)
        XCTAssertFalse(try XCTUnwrap(fixture.node(3, in: wsDest)).isHiddenInTabbedMode)
        XCTAssertEqual(fixture.engine.columns(in: wsDest)[1].activeWindow?.token, fixture.token(3))
        XCTAssertEqual(fixture.manager.niriViewportState(for: wsDest).selectedNodeId, fixture.node(3, in: wsDest)?.id)
        XCTAssertEqual(fixture.manager.lastFocusedToken(in: wsDest), fixture.token(3))
        XCTAssertEqual(fixture.handler.selectedWindowHandleInActiveWorkspace()?.token, fixture.token(3))
        XCTAssertTrue(fixture.focusRecorder.operations.contains { $0.contains("\(fixture.token(3).windowId)") })
        XCTAssertFalse(fixture.focusRecorder.operations.contains { $0.contains("\(fixture.token(4).windowId)") })
    }

    func testDestinationInitiatedUndoRestoresOriginalSourceActiveTabUnlessIndependentlySwitched() throws {
        try verifyDestinationInitiatedUndoRestoresSourceActiveTab(destinationIsDwindle: false, displayId: 9112)
        try verifyDestinationInitiatedUndoRestoresSourceActiveTab(destinationIsDwindle: true, displayId: 9113)
    }

    private func verifyDestinationInitiatedUndoRestoresSourceActiveTab(
        destinationIsDwindle: Bool,
        displayId: UInt32
    ) throws {
        let monitor = NiriGatherFixture.monitor(displayId: displayId)
        let fixture = try NiriGatherFixture(
            prefix: destinationIsDwindle ? "DwindleDestUndoSourceTab" : "NiriDestUndoSourceTab",
            monitors: [monitor],
            workspaces: [
                .init(name: "1", layoutType: destinationIsDwindle ? .dwindle : .niri),
                .init(name: "2", layoutType: .niri)
            ]
        )
        defer { fixture.controller.layoutRefreshController.resetState() }

        let wsDest = fixture.workspace("1")
        let wsSource = fixture.workspace("2")
        XCTAssertTrue(fixture.manager.setActiveWorkspace(wsDest, on: monitor.id))
        fixture.add([1], to: wsDest)
        fixture.add([3, 4, 5], to: wsSource)
        fixture.stack(4, onto: 3, in: wsSource)
        fixture.stack(5, onto: 3, in: wsSource)

        fixture.manager.withEngineMutationScope(in: wsSource) {
            guard let sourceCol = fixture.engine.columns(in: wsSource).first else {
                return XCTFail("Missing source column")
            }
            sourceCol.displayMode = .tabbed
            sourceCol.setActiveTileIdx(0)
            fixture.engine.updateTabbedColumnVisibility(column: sourceCol)
        }
        XCTAssertFalse(try XCTUnwrap(fixture.node(3, in: wsSource)).isHiddenInTabbedMode)

        let performDestUndo: @MainActor () -> Bool = {
            destinationIsDwindle
                ? fixture.controller.dwindleLayoutHandler.stepLayoutHistory(.undo, in: wsDest)
                : fixture.handler.stepLayoutHistory(.undo, in: wsDest)
        }
        let performDestRedo: @MainActor () -> Bool = {
            destinationIsDwindle
                ? fixture.controller.dwindleLayoutHandler.stepLayoutHistory(.redo, in: wsDest)
                : fixture.handler.stepLayoutHistory(.redo, in: wsDest)
        }

        let handle3 = try XCTUnwrap(fixture.manager.handle(for: fixture.token(3)))
        if destinationIsDwindle {
            XCTAssertNotNil(
                fixture.controller.workspaceNavigationHandler.moveWindow(handle: handle3, toWorkspaceId: wsDest)
                    .mutation
            )
        } else {
            fixture.select(1, in: wsDest)
            _ = fixture.manager.setManagedFocus(fixture.token(1), in: wsDest, onMonitor: monitor.id)
            XCTAssertEqual(
                fixture.controller.windowActionHandler.summonAndJoinSideColumnOutcome(
                    handle: handle3, side: .right, anchorToken: fixture.token(1), anchorWorkspaceId: wsDest
                ),
                .summoned
            )
        }

        XCTAssertEqual(fixture.layout(wsSource), [[4, 5]])
        let postDepartureCol = try XCTUnwrap(fixture.engine.columns(in: wsSource).first)
        XCTAssertEqual(postDepartureCol.activeWindow?.token, fixture.token(4))

        XCTAssertTrue(performDestUndo())
        XCTAssertEqual(fixture.layout(wsSource), [[3, 4, 5]])
        let restoredCol = try XCTUnwrap(fixture.engine.columns(in: wsSource).first)
        XCTAssertEqual(restoredCol.activeWindow?.token, fixture.token(3))
        XCTAssertFalse(try XCTUnwrap(fixture.node(3, in: wsSource)).isHiddenInTabbedMode)
        XCTAssertTrue(try XCTUnwrap(fixture.node(4, in: wsSource)).isHiddenInTabbedMode)
        XCTAssertTrue(try XCTUnwrap(fixture.node(5, in: wsSource)).isHiddenInTabbedMode)

        XCTAssertTrue(performDestRedo())
        XCTAssertEqual(fixture.layout(wsSource), [[4, 5]])

        fixture.manager.withEngineMutationScope(in: wsSource) {
            guard let col = fixture.engine.columns(in: wsSource).first else { return XCTFail("Missing source col") }
            col.setActiveTileIdx(1)
            fixture.engine.updateTabbedColumnVisibility(column: col)
        }
        XCTAssertEqual(try XCTUnwrap(fixture.engine.columns(in: wsSource).first).activeWindow?.token, fixture.token(5))

        XCTAssertTrue(performDestUndo())
        XCTAssertEqual(fixture.layout(wsSource), [[3, 4, 5]])
        let preservedCol = try XCTUnwrap(fixture.engine.columns(in: wsSource).first)
        XCTAssertEqual(preservedCol.activeWindow?.token, fixture.token(5))
        XCTAssertFalse(try XCTUnwrap(fixture.node(5, in: wsSource)).isHiddenInTabbedMode)
        XCTAssertTrue(try XCTUnwrap(fixture.node(3, in: wsSource)).isHiddenInTabbedMode)
        XCTAssertTrue(try XCTUnwrap(fixture.node(4, in: wsSource)).isHiddenInTabbedMode)
    }

    func testSourceInitiatedRedoPreservesAutomaticRefitAfterInterveningColumnAddRemoveInBothOrientations() throws {
        try verifySourceInitiatedRedoPreservesAutomaticRefit(orientation: .horizontal, displayId: 9114)
        try verifySourceInitiatedRedoPreservesAutomaticRefit(orientation: .vertical, displayId: 9115)
    }

    private func verifySourceInitiatedRedoPreservesAutomaticRefit(
        orientation: Monitor.Orientation,
        displayId: UInt32
    ) throws {
        let (fixture, monitor) = try makeFittedSizingFixture(
            prefix: "FittedRedoRefit-\(orientation)",
            displayId: displayId,
            orientation: orientation,
            visibleCount: 4,
            extraWorkspaceNames: ["3"]
        )
        defer { fixture.controller.layoutRefreshController.resetState() }

        let wsDest = fixture.workspace("1")
        let wsSource = fixture.workspace("2")
        let wsSpare = fixture.workspace("3")
        XCTAssertTrue(fixture.manager.setActiveWorkspace(wsDest, on: monitor.id))
        fixture.add([1, 2, 3], to: wsDest)
        fixture.stack(3, onto: 2, in: wsDest)
        fixture.add([4], to: wsSource)

        fixture.manager.withEngineMutationScope(in: wsDest) {
            let cols = fixture.engine.columns(in: wsDest)
            guard cols.count == 2 else { return XCTFail("Missing destination columns") }
            cols[1].displayMode = .tabbed
            cols[1].setActiveTileIdx(0)
            fixture.engine.updateTabbedColumnVisibility(column: cols[1])
        }
        runFittedLayout(fixture, monitor: monitor, orientation: orientation, in: wsDest)
        try applyManualPrimarySpan(
            840,
            columnIndex: 0,
            fixture: fixture,
            monitor: monitor,
            orientation: orientation,
            in: wsDest
        )

        let initialSnap = try XCTUnwrap(fixture.engine.layoutSnapshot(in: wsDest, focused: nil))
        XCTAssertEqual(axisManualCount(initialSnap, orientation: orientation), 2)
        XCTAssertEqual(
            try XCTUnwrap(columnFitSpan(fixture.engine.columns(in: wsDest)[1], orientation: orientation)),
            600,
            accuracy: 0.5
        )

        fixture.select(1, in: wsDest)
        _ = fixture.manager.setManagedFocus(fixture.token(1), in: wsDest, onMonitor: monitor.id)
        let handle4 = try XCTUnwrap(fixture.manager.handle(for: fixture.token(4)))
        XCTAssertEqual(
            fixture.controller.windowActionHandler.summonAndJoinSideColumnOutcome(
                handle: handle4, side: .right, anchorToken: fixture.token(1), anchorWorkspaceId: wsDest
            ),
            .summoned
        )
        XCTAssertEqual(fixture.layout(wsDest), [[1], [2, 3, 4]])

        XCTAssertTrue(fixture.handler.stepLayoutHistory(.undo, in: wsSource))
        XCTAssertEqual(fixture.layout(wsDest), [[1], [2, 3]])
        XCTAssertEqual(fixture.engine.columns(in: wsDest)[1].displayMode, .tabbed)

        fixture.add([6], to: wsDest)
        runFittedLayout(fixture, monitor: monitor, orientation: orientation, in: wsDest)
        let handle6 = try XCTUnwrap(fixture.manager.handle(for: fixture.token(6)))
        XCTAssertNotNil(
            fixture.controller.workspaceNavigationHandler.moveWindow(
                handle: handle6,
                toWorkspaceId: wsSpare,
                recordsLayoutHistory: false
            ).mutation
        )
        runFittedLayout(fixture, monitor: monitor, orientation: orientation, in: wsDest)

        let refittedSnap = try XCTUnwrap(fixture.engine.layoutSnapshot(in: wsDest, focused: nil))
        XCTAssertNil(axisManualCount(refittedSnap, orientation: orientation))
        let refittedSpan = try XCTUnwrap(columnFitSpan(fixture.engine.columns(in: wsDest)[1], orientation: orientation))
        XCTAssertLessThan(refittedSpan, 500)

        XCTAssertTrue(fixture.handler.stepLayoutHistory(.redo, in: wsSource))
        XCTAssertEqual(fixture.layout(wsDest), [[1], [2, 3, 4]])
        let afterRedoSnap = try XCTUnwrap(fixture.engine.layoutSnapshot(in: wsDest, focused: nil))
        XCTAssertNil(axisManualCount(afterRedoSnap, orientation: orientation))
        XCTAssertEqual(
            try XCTUnwrap(columnFitSpan(fixture.engine.columns(in: wsDest)[1], orientation: orientation)),
            refittedSpan,
            accuracy: 0.5
        )

        runFittedLayout(fixture, monitor: monitor, orientation: orientation, in: wsDest)
        let postLayoutSnap = try XCTUnwrap(fixture.engine.layoutSnapshot(in: wsDest, focused: nil))
        XCTAssertNil(axisManualCount(postLayoutSnap, orientation: orientation))
        XCTAssertEqual(
            try XCTUnwrap(columnFitSpan(fixture.engine.columns(in: wsDest)[1], orientation: orientation)),
            refittedSpan,
            accuracy: 0.5
        )
    }

    func testSourceInitiatedRedoWithMinimizedActiveTabSelectsProjectedVisibleTabAndHandlesFullyMinimizedColumn()
        async throws
    {
        try await verifySourceInitiatedRedoWithMinimizedActiveTab(sourceIsDwindle: false, displayBase: 9116)
        try await verifySourceInitiatedRedoWithMinimizedActiveTab(sourceIsDwindle: true, displayBase: 9118)
    }

    private func verifySourceInitiatedRedoWithMinimizedActiveTab(
        sourceIsDwindle: Bool,
        displayBase: UInt32
    ) async throws {
        let monitorA = NiriGatherFixture.monitor(displayId: displayBase, x: 0, width: 1_200, height: 800)
        let monitorB = NiriGatherFixture.monitor(displayId: displayBase + 1, x: 1_200, width: 1_200, height: 800)
        let fixture = try NiriGatherFixture(
            prefix: sourceIsDwindle ? "DwindleMinimizedRedoTab" : "NiriMinimizedRedoTab",
            monitors: [monitorA, monitorB],
            workspaces: [
                .init(name: "1", layoutType: .niri, monitor: monitorA),
                .init(name: "2", layoutType: sourceIsDwindle ? .dwindle : .niri, monitor: monitorB)
            ]
        )
        defer { fixture.controller.layoutRefreshController.resetState() }

        let wsDest = fixture.workspace("1")
        let wsSource = fixture.workspace("2")
        XCTAssertTrue(fixture.manager.setActiveWorkspace(wsDest, on: monitorA.id))
        XCTAssertTrue(fixture.manager.setActiveWorkspace(wsSource, on: monitorB.id))
        fixture.add([1, 2, 3], to: wsDest)
        fixture.stack(3, onto: 2, in: wsDest)
        fixture.add(sourceIsDwindle ? [4, 5] : [4], to: wsSource)

        fixture.manager.withEngineMutationScope(in: wsDest) {
            let cols = fixture.engine.columns(in: wsDest)
            guard cols.count == 2 else { return XCTFail("Missing destination columns") }
            cols[1].displayMode = .tabbed
            cols[1].setActiveTileIdx(0)
            fixture.engine.updateTabbedColumnVisibility(column: cols[1])
        }

        let performUndo: @MainActor () -> Bool = {
            sourceIsDwindle
                ? fixture.controller.dwindleLayoutHandler.stepLayoutHistory(.undo, in: wsSource)
                : fixture.handler.stepLayoutHistory(.undo, in: wsSource)
        }
        let performRedo: @MainActor () -> Bool = {
            sourceIsDwindle
                ? fixture.controller.dwindleLayoutHandler.stepLayoutHistory(.redo, in: wsSource)
                : fixture.handler.stepLayoutHistory(.redo, in: wsSource)
        }

        fixture.select(1, in: wsDest)
        _ = fixture.manager.setManagedFocus(fixture.token(1), in: wsDest, onMonitor: monitorA.id)
        let handle4 = try XCTUnwrap(fixture.manager.handle(for: fixture.token(4)))
        XCTAssertEqual(
            fixture.controller.windowActionHandler.summonAndJoinSideColumnOutcome(
                handle: handle4, side: .right, anchorToken: fixture.token(1), anchorWorkspaceId: wsDest
            ),
            .summoned
        )
        await WindowAdmissionTestSupport.drainLayoutRefreshes(fixture.controller)

        XCTAssertTrue(performUndo())
        await WindowAdmissionTestSupport.drainLayoutRefreshes(fixture.controller)

        fixture.manager.withEngineMutationScope(in: wsDest) {
            let col = fixture.engine.columns(in: wsDest)[1]
            col.setActiveTileIdx(1)
            fixture.engine.updateTabbedColumnVisibility(column: col)
        }
        XCTAssertTrue(fixture.manager.setWindowMinimized(true, token: fixture.token(3)))
        await WindowAdmissionTestSupport.drainLayoutRefreshes(fixture.controller)
        let projectedBeforeRedo = fixture.manager.withEngineMutationScope(in: wsDest) {
            fixture.engine.projectedActiveWindow(
                in: fixture.engine.columns(in: wsDest)[1],
                workspaceId: wsDest
            )?.token
        }
        XCTAssertEqual(projectedBeforeRedo, fixture.token(2))

        fixture.select(1, in: wsDest)
        _ = fixture.manager.setManagedFocus(fixture.token(1), in: wsDest, onMonitor: monitorA.id)
        await WindowAdmissionTestSupport.drainLayoutRefreshes(fixture.controller)
        fixture.focusRecorder.operations.removeAll()

        XCTAssertTrue(performRedo())
        await WindowAdmissionTestSupport.drainLayoutRefreshes(fixture.controller)

        XCTAssertEqual(fixture.layout(wsDest), [[1], [2, 3, 4]])
        XCTAssertEqual(fixture.manager.niriViewportState(for: wsDest).selectedNodeId, fixture.node(2, in: wsDest)?.id)
        XCTAssertEqual(fixture.manager.lastFocusedToken(in: wsDest), fixture.token(2))
        XCTAssertEqual(fixture.handler.selectedWindowHandleInActiveWorkspace()?.token, fixture.token(2))
        XCTAssertTrue(fixture.focusRecorder.operations.contains { $0.contains("\(fixture.token(2).windowId)") })
        XCTAssertFalse(fixture.focusRecorder.operations.contains { $0.contains("\(fixture.token(3).windowId)") })
        XCTAssertFalse(fixture.focusRecorder.operations.contains { $0.contains("\(fixture.token(4).windowId)") })

        XCTAssertTrue(fixture.manager.setWindowMinimized(true, token: fixture.token(2)))
        XCTAssertTrue(fixture.manager.setWindowMinimized(true, token: fixture.token(4)))
        await WindowAdmissionTestSupport.drainLayoutRefreshes(fixture.controller)
        let col1Node4 = try XCTUnwrap(fixture.node(4, in: wsDest))
        let col1WindowCount = fixture.manager.withEngineMutationScope(in: wsDest) {
            let col1 = fixture.engine.columns(in: wsDest)[1]
            let isExcluded: (WindowToken) -> Bool = { fixture.manager.isWindowSuppressedByMacOS($0) }
            XCTAssertNil(fixture.engine.visibleRestoredWindow(for: col1Node4, in: wsDest, isExcluded: isExcluded))
            let fallbackId = fixture.engine.validateVisibleSelection(
                col1Node4.id,
                in: wsDest,
                isExcluded: isExcluded
            )
            XCTAssertEqual(fallbackId, fixture.node(1, in: wsDest)?.id)
            return col1.windowNodes.count
        }
        XCTAssertEqual(col1WindowCount, 3)

        XCTAssertTrue(fixture.manager.setWindowMinimized(false, token: fixture.token(4)))
        _ = fixture.manager.setManagedFocus(fixture.token(1), in: wsDest, onMonitor: monitorA.id)
        await WindowAdmissionTestSupport.drainLayoutRefreshes(fixture.controller)
        let col1Node2 = try XCTUnwrap(fixture.node(2, in: wsDest))
        fixture.manager.withEngineMutationScope(in: wsDest) {
            fixture.manager.withNiriViewportState(for: wsDest) { $0.selectedNodeId = col1Node2.id }
        }
        fixture.focusRecorder.operations.removeAll()

        XCTAssertTrue(performUndo())
        await WindowAdmissionTestSupport.drainLayoutRefreshes(fixture.controller)
        XCTAssertEqual(fixture.manager.niriViewportState(for: wsDest).selectedNodeId, fixture.node(1, in: wsDest)?.id)
        XCTAssertFalse(fixture.focusRecorder.operations.contains { $0.contains("\(fixture.token(2).windowId)") })
        XCTAssertFalse(fixture.focusRecorder.operations.contains { $0.contains("\(fixture.token(3).windowId)") })
    }

    func testPartialGatherUndoRestoresSavedActiveTabByIdentityAfterEarlierTabCloses() throws {
        let monitor = NiriGatherFixture.monitor(displayId: 9120)
        let fixture = try NiriGatherFixture(
            prefix: "PartialGatherActiveTabIdentity",
            monitors: [monitor],
            workspaces: [
                .init(name: "1", layoutType: .niri),
                .init(name: "2", layoutType: .niri),
                .init(name: "3", layoutType: .niri)
            ]
        )
        defer { fixture.controller.layoutRefreshController.resetState() }

        let wsDest = fixture.workspace("1")
        let wsSource = fixture.workspace("2")
        let wsFallbackSource = fixture.workspace("3")
        XCTAssertTrue(fixture.manager.setActiveWorkspace(wsDest, on: monitor.id))
        fixture.add([10], to: wsDest)
        fixture.add([1, 2, 3], to: wsSource)
        fixture.stack(2, onto: 1, in: wsSource)
        fixture.stack(3, onto: 1, in: wsSource)
        fixture.add([11, 12, 13], to: wsFallbackSource)
        fixture.stack(12, onto: 11, in: wsFallbackSource)
        fixture.stack(13, onto: 11, in: wsFallbackSource)

        registerApp(fixture.controller, token: fixture.token(10), name: "Terminal", bundleId: "com.apple.Terminal")
        for id in [1, 2, 3, 11, 12, 13] {
            registerApp(
                fixture.controller,
                token: fixture.token(id),
                name: "Finder",
                bundleId: WMController.finderBundleID
            )
        }

        fixture.manager.withEngineMutationScope {
            guard let col = fixture.engine.columns(in: wsSource).first,
                  let fallbackCol = fixture.engine.columns(in: wsFallbackSource).first
            else {
                return XCTFail("Missing tabbed source columns")
            }
            col.displayMode = .tabbed
            col.setActiveTileIdx(1)
            fixture.engine.updateTabbedColumnVisibility(column: col)
            fallbackCol.displayMode = .tabbed
            fallbackCol.setActiveTileIdx(1)
            fixture.engine.updateTabbedColumnVisibility(column: fallbackCol)
        }

        fixture.select(10, in: wsDest)
        _ = fixture.manager.setManagedFocus(fixture.token(10), in: wsDest, onMonitor: monitor.id)
        XCTAssertEqual(
            fixture.controller.commandHandler.performCommand(.windowQuickAction(.gatherFinderWindows)),
            .executed
        )

        fixture.manager.withEngineMutationScope(in: wsDest) {
            fixture.engine.removeWindow(token: fixture.token(1), in: wsDest)
            fixture.engine.removeWindow(token: fixture.token(12), in: wsDest)
        }
        _ = fixture.manager.removeWindow(pid: fixture.token(1).pid, windowId: fixture.token(1).windowId)
        _ = fixture.manager.removeWindow(pid: fixture.token(12).pid, windowId: fixture.token(12).windowId)

        XCTAssertTrue(fixture.handler.stepLayoutHistory(.undo, in: wsDest))

        XCTAssertEqual(fixture.layout(wsSource), [[2, 3]])
        let restoredCol = try XCTUnwrap(fixture.engine.columns(in: wsSource).first)
        XCTAssertEqual(restoredCol.displayMode, .tabbed)
        XCTAssertEqual(restoredCol.activeTileIdx, 0)
        XCTAssertEqual(restoredCol.activeWindow?.token, fixture.token(2))
        XCTAssertFalse(try XCTUnwrap(fixture.node(2, in: wsSource)).isHiddenInTabbedMode)
        XCTAssertTrue(try XCTUnwrap(fixture.node(3, in: wsSource)).isHiddenInTabbedMode)

        XCTAssertEqual(fixture.layout(wsFallbackSource), [[11, 13]])
        let fallbackCol = try XCTUnwrap(fixture.engine.columns(in: wsFallbackSource).first)
        XCTAssertEqual(fallbackCol.displayMode, .tabbed)
        XCTAssertEqual(fallbackCol.activeTileIdx, 1)
        XCTAssertEqual(fallbackCol.activeWindow?.token, fixture.token(13))
        XCTAssertFalse(try XCTUnwrap(fixture.node(13, in: wsFallbackSource)).isHiddenInTabbedMode)
        XCTAssertTrue(try XCTUnwrap(fixture.node(11, in: wsFallbackSource)).isHiddenInTabbedMode)
    }

    func testInactiveWorkspaceActivationAfterUndoFocusesVisibleRestoredTabAndPreservesValidFocus() async throws {
        try await verifyInactiveNiriSourceActivationAfterDestinationUndo(destinationIsDwindle: false, displayId: 9145)
        try await verifyInactiveNiriSourceActivationAfterDestinationUndo(destinationIsDwindle: true, displayId: 9146)
        try await verifyInactiveNiriDestinationActivationAfterSourceUndo(sourceIsDwindle: false, displayId: 9147)
        try await verifyInactiveNiriDestinationActivationAfterSourceUndo(sourceIsDwindle: true, displayId: 9148)
        try await verifyUndoPreservesIndependentValidTiledFocusOnInactiveNiriSource()
        try await verifyUndoPreservesFloatingFocusAndRepairsStaleTiledFallback()
        try await verifySourceInitiatedNiriUndoPreservesValidFloatingFocusOnInactiveDestination()
        try await verifyImmediateSwitchAfterUndoWithParkedReturningWindowFocusesRestoredTab()
        try await verifyUndoReconcilesMinimizedFloatingFallbackAlongsideValidTiledFocus()
        try await verifyUndoPreservesDistinctValidTiledPrimaryAndFallbackAcrossRelayout()
    }

    func testCrossWorkspaceSummonResolvesVisibleSourceTabFocus() async throws {
        try await verifyCrossWorkspaceSummonResolvesVisibleSourceTab(destinationIsDwindle: false, displayId: 9155)
        try await verifyCrossWorkspaceSummonResolvesVisibleSourceTab(destinationIsDwindle: true, displayId: 9156)
        try await verifyCrossWorkspaceSummonWithFloatingPrimaryResolvesVisibleTiledFallback()
        try await verifyCrossWorkspaceSummonActiveTabFromSingleTabbedColumnFocusesRemainingTab()
        try await verifyCrossWorkspaceSummonWithClearedSourceHistoryFocusesVisibleTabBeforeRelayout()
        try await verifyCrossWorkspaceSummonActiveTabWithClearedSourceHistoryAndParkedTab()
        try verifyClearedHistoryHiddenTabSelectionResolvesVisibleActiveTab()
        try verifyRememberedHiddenTabResolvesVisibleSiblingWhilePreservingPendingAndFloatingMRU()
    }

    func testGatherFinderWindowsResolvesVisibleSourceTabFocus() async throws {
        try await verifyGatherFinderWindowsResolvesVisibleSourceTab()
        try await verifyGatherFinderWindowsActiveTabFromSingleTabbedColumnFocusesRemainingTab()
        try await verifyGatherFinderWindowsWithFloatingPrimaryResolvesVisibleTiledFallback()
        try await verifyGatherFinderWindowsKeepsVisibleDestinationTabWhenDurableActiveTabMinimized()
        try await verifyGatherPlanAndPublicationSkipFullyMinimizedSourceColumn()
    }

    private func verifyInactiveNiriSourceActivationAfterDestinationUndo(
        destinationIsDwindle: Bool,
        displayId: UInt32
    ) async throws {
        let monitor = NiriGatherFixture.monitor(displayId: displayId)
        let fixture = try NiriGatherFixture(
            prefix: destinationIsDwindle ? "DwindleDestUndoSwitch" : "NiriDestUndoSwitch",
            monitors: [monitor],
            workspaces: [
                .init(name: "1", layoutType: destinationIsDwindle ? .dwindle : .niri),
                .init(name: "2", layoutType: .niri)
            ]
        )
        defer { fixture.controller.layoutRefreshController.resetState() }

        let wsDest = fixture.workspace("1")
        let wsSource = fixture.workspace("2")
        XCTAssertTrue(fixture.manager.setActiveWorkspace(wsDest, on: monitor.id))
        fixture.add([1], to: wsDest)
        fixture.add([3, 4, 5], to: wsSource)
        fixture.stack(4, onto: 3, in: wsSource)
        fixture.stack(5, onto: 3, in: wsSource)
        fixture.manager.withEngineMutationScope(in: wsSource) {
            guard let sourceCol = fixture.engine.columns(in: wsSource).first else {
                return XCTFail("Missing source column")
            }
            sourceCol.displayMode = .tabbed
            sourceCol.setActiveTileIdx(0)
            fixture.engine.updateTabbedColumnVisibility(column: sourceCol)
        }
        fixture.select(3, in: wsSource)
        _ = fixture.manager.rememberFocus(fixture.token(3), in: wsSource)

        let handle3 = try XCTUnwrap(fixture.manager.handle(for: fixture.token(3)))
        if destinationIsDwindle {
            XCTAssertNotNil(
                fixture.controller.workspaceNavigationHandler.moveWindow(handle: handle3, toWorkspaceId: wsDest)
                    .mutation
            )
        } else {
            fixture.select(1, in: wsDest)
            _ = fixture.manager.setManagedFocus(fixture.token(1), in: wsDest, onMonitor: monitor.id)
            XCTAssertEqual(
                fixture.controller.windowActionHandler.summonAndJoinSideColumnOutcome(
                    handle: handle3, side: .right, anchorToken: fixture.token(1), anchorWorkspaceId: wsDest
                ),
                .summoned
            )
        }
        XCTAssertEqual(fixture.manager.focusSessionSnapshot.lastFocusedByWorkspace[wsSource], fixture.token(4))

        let undone = destinationIsDwindle
            ? fixture.controller.dwindleLayoutHandler.stepLayoutHistory(.undo, in: wsDest)
            : fixture.handler.stepLayoutHistory(.undo, in: wsDest)
        XCTAssertTrue(undone)
        XCTAssertEqual(fixture.layout(wsSource), [[3, 4, 5]])
        let expectedNode3 = fixture.node(3, in: wsSource)?.id
        XCTAssertNotNil(expectedNode3)
        XCTAssertEqual(fixture.manager.niriViewportState(for: wsSource).selectedNodeId, expectedNode3)
        XCTAssertEqual(fixture.manager.focusSessionSnapshot.lastFocusedByWorkspace[wsSource], fixture.token(3))
        XCTAssertEqual(fixture.manager.focusSessionSnapshot.lastTiledFocusedByWorkspace[wsSource], fixture.token(3))
        XCTAssertNil(fixture.manager.focusSessionSnapshot.lastFloatingFocusedByWorkspace[wsSource])

        await WindowAdmissionTestSupport.drainLayoutRefreshes(fixture.controller)
        XCTAssertEqual(fixture.manager.niriViewportState(for: wsSource).selectedNodeId, expectedNode3)
        XCTAssertEqual(fixture.manager.focusSessionSnapshot.lastFocusedByWorkspace[wsSource], fixture.token(3))
        XCTAssertEqual(fixture.manager.focusSessionSnapshot.lastTiledFocusedByWorkspace[wsSource], fixture.token(3))
        XCTAssertNil(fixture.manager.focusSessionSnapshot.lastFloatingFocusedByWorkspace[wsSource])

        fixture.focusRecorder.operations.removeAll()
        XCTAssertTrue(fixture.controller.workspaceNavigationHandler.switchWorkspace(rawWorkspaceID: "2"))
        await WindowAdmissionTestSupport.drainLayoutRefreshes(fixture.controller)
        XCTAssertTrue(fixture.focusRecorder.operations.contains("focusSpecificWindow \(fixture.token(3).windowId)"))
        XCTAssertFalse(fixture.focusRecorder.operations.contains("focusSpecificWindow \(fixture.token(4).windowId)"))
    }

    private func verifyInactiveNiriDestinationActivationAfterSourceUndo(
        sourceIsDwindle: Bool,
        displayId: UInt32
    ) async throws {
        let monitor = NiriGatherFixture.monitor(displayId: displayId)
        let fixture = try NiriGatherFixture(
            prefix: sourceIsDwindle ? "DwindleSrcUndoDestSwitch" : "NiriSrcUndoDestSwitch",
            monitors: [monitor],
            workspaces: [
                .init(name: "1", layoutType: .niri),
                .init(name: "2", layoutType: sourceIsDwindle ? .dwindle : .niri)
            ]
        )
        defer { fixture.controller.layoutRefreshController.resetState() }

        let wsDest = fixture.workspace("1")
        let wsSource = fixture.workspace("2")
        XCTAssertTrue(fixture.manager.setActiveWorkspace(wsDest, on: monitor.id))
        fixture.add([1, 2, 3], to: wsDest)
        fixture.stack(3, onto: 2, in: wsDest)
        fixture.manager.withEngineMutationScope(in: wsDest) {
            let cols = fixture.engine.columns(in: wsDest)
            guard cols.count == 2 else { return XCTFail("Expected 2 columns on destination") }
            cols[1].displayMode = .tabbed
            cols[1].setActiveTileIdx(0)
            fixture.engine.updateTabbedColumnVisibility(column: cols[1])
        }
        fixture.add([4], to: wsSource)
        fixture.select(1, in: wsDest)
        _ = fixture.manager.setManagedFocus(fixture.token(1), in: wsDest, onMonitor: monitor.id)

        let handle4 = try XCTUnwrap(fixture.manager.handle(for: fixture.token(4)))
        XCTAssertEqual(
            fixture.controller.windowActionHandler.summonAndJoinSideColumnOutcome(
                handle: handle4, side: .right, anchorToken: fixture.token(1), anchorWorkspaceId: wsDest
            ),
            .summoned
        )
        await WindowAdmissionTestSupport.drainLayoutRefreshes(fixture.controller)
        _ = fixture.manager.setManagedFocus(fixture.token(4), in: wsDest, onMonitor: monitor.id)
        XCTAssertEqual(fixture.manager.focusSessionSnapshot.lastFocusedByWorkspace[wsDest], fixture.token(4))
        XCTAssertEqual(fixture.manager.focusSessionSnapshot.lastTiledFocusedByWorkspace[wsDest], fixture.token(4))

        XCTAssertTrue(fixture.controller.workspaceNavigationHandler.switchWorkspace(rawWorkspaceID: "2"))
        await WindowAdmissionTestSupport.drainLayoutRefreshes(fixture.controller)

        let undone = sourceIsDwindle
            ? fixture.controller.dwindleLayoutHandler.stepLayoutHistory(.undo, in: wsSource)
            : fixture.handler.stepLayoutHistory(.undo, in: wsSource)
        XCTAssertTrue(undone)
        XCTAssertEqual(fixture.layout(wsDest), [[1], [2, 3]])
        let expectedNode2 = fixture.node(2, in: wsDest)?.id
        XCTAssertNotNil(expectedNode2)
        XCTAssertEqual(fixture.manager.niriViewportState(for: wsDest).selectedNodeId, expectedNode2)
        XCTAssertNil(fixture.manager.focusSessionSnapshot.lastFocusedByWorkspace[wsDest])
        XCTAssertEqual(fixture.manager.focusSessionSnapshot.lastTiledFocusedByWorkspace[wsDest], fixture.token(2))
        XCTAssertNil(fixture.manager.focusSessionSnapshot.lastFloatingFocusedByWorkspace[wsDest])

        await WindowAdmissionTestSupport.drainLayoutRefreshes(fixture.controller)
        XCTAssertEqual(fixture.manager.niriViewportState(for: wsDest).selectedNodeId, expectedNode2)
        XCTAssertNil(fixture.manager.focusSessionSnapshot.lastFocusedByWorkspace[wsDest])
        XCTAssertEqual(fixture.manager.focusSessionSnapshot.lastTiledFocusedByWorkspace[wsDest], fixture.token(2))
        XCTAssertNil(fixture.manager.focusSessionSnapshot.lastFloatingFocusedByWorkspace[wsDest])

        fixture.focusRecorder.operations.removeAll()
        XCTAssertTrue(fixture.controller.workspaceNavigationHandler.switchWorkspace(rawWorkspaceID: "1"))
        await WindowAdmissionTestSupport.drainLayoutRefreshes(fixture.controller)
        XCTAssertTrue(fixture.focusRecorder.operations.contains("focusSpecificWindow \(fixture.token(2).windowId)"))
        XCTAssertFalse(fixture.focusRecorder.operations.contains("focusSpecificWindow \(fixture.token(1).windowId)"))
        XCTAssertFalse(fixture.focusRecorder.operations.contains("focusSpecificWindow \(fixture.token(3).windowId)"))
        XCTAssertFalse(fixture.focusRecorder.operations.contains("focusSpecificWindow \(fixture.token(4).windowId)"))
    }

    private func verifyUndoPreservesIndependentValidTiledFocusOnInactiveNiriSource() async throws {
        let monitor = NiriGatherFixture.monitor(displayId: 9149)
        let fixture = try NiriGatherFixture(
            prefix: "UndoPreservesValidTiledFocus",
            monitors: [monitor],
            workspaces: [
                .init(name: "1", layoutType: .niri),
                .init(name: "2", layoutType: .niri)
            ]
        )
        defer { fixture.controller.layoutRefreshController.resetState() }

        let wsDest = fixture.workspace("1")
        let wsSource = fixture.workspace("2")
        XCTAssertTrue(fixture.manager.setActiveWorkspace(wsDest, on: monitor.id))
        fixture.add([1], to: wsDest)
        fixture.add([10, 3, 4, 5], to: wsSource)
        fixture.stack(4, onto: 3, in: wsSource)
        fixture.stack(5, onto: 3, in: wsSource)
        fixture.manager.withEngineMutationScope(in: wsSource) {
            let cols = fixture.engine.columns(in: wsSource)
            guard cols.count == 2 else { return XCTFail("Expected 2 columns on source") }
            cols[1].displayMode = .tabbed
            cols[1].setActiveTileIdx(0)
            fixture.engine.updateTabbedColumnVisibility(column: cols[1])
        }
        fixture.select(3, in: wsSource)
        _ = fixture.manager.rememberFocus(fixture.token(3), in: wsSource)
        fixture.select(1, in: wsDest)
        _ = fixture.manager.setManagedFocus(fixture.token(1), in: wsDest, onMonitor: monitor.id)

        let handle3 = try XCTUnwrap(fixture.manager.handle(for: fixture.token(3)))
        XCTAssertEqual(
            fixture.controller.windowActionHandler.summonAndJoinSideColumnOutcome(
                handle: handle3, side: .right, anchorToken: fixture.token(1), anchorWorkspaceId: wsDest
            ),
            .summoned
        )
        fixture.select(10, in: wsSource)
        _ = fixture.manager.rememberFocus(fixture.token(10), in: wsSource)
        let floatSrc = WindowToken(pid: 73_945, windowId: 73_945)
        _ = fixture.manager.addWindow(
            WindowAdmissionTestSupport.axRef(for: floatSrc),
            pid: floatSrc.pid, windowId: floatSrc.windowId, to: wsSource, mode: .floating
        )
        _ = fixture.manager.applySessionPatch(.init(
            workspaceId: wsSource, viewportState: nil, rememberedFocusToken: floatSrc,
            plannedSeq: fixture.manager.worldSeq
        ))
        XCTAssertEqual(fixture.manager.focusSessionSnapshot.lastFocusedByWorkspace[wsSource], fixture.token(10))
        XCTAssertEqual(fixture.manager.focusSessionSnapshot.lastTiledFocusedByWorkspace[wsSource], fixture.token(10))
        XCTAssertEqual(fixture.manager.focusSessionSnapshot.lastFloatingFocusedByWorkspace[wsSource], floatSrc)

        XCTAssertTrue(fixture.handler.stepLayoutHistory(.undo, in: wsDest))
        XCTAssertEqual(fixture.layout(wsSource), [[10], [3, 4, 5]])
        let expectedNode10 = fixture.node(10, in: wsSource)?.id
        XCTAssertEqual(fixture.manager.niriViewportState(for: wsSource).selectedNodeId, expectedNode10)
        XCTAssertEqual(fixture.manager.focusSessionSnapshot.lastFocusedByWorkspace[wsSource], fixture.token(10))
        XCTAssertEqual(fixture.manager.focusSessionSnapshot.lastTiledFocusedByWorkspace[wsSource], fixture.token(10))
        XCTAssertEqual(fixture.manager.focusSessionSnapshot.lastFloatingFocusedByWorkspace[wsSource], floatSrc)

        await WindowAdmissionTestSupport.drainLayoutRefreshes(fixture.controller)
        XCTAssertEqual(fixture.manager.niriViewportState(for: wsSource).selectedNodeId, expectedNode10)
        XCTAssertEqual(fixture.manager.focusSessionSnapshot.lastFocusedByWorkspace[wsSource], fixture.token(10))
        XCTAssertEqual(fixture.manager.focusSessionSnapshot.lastTiledFocusedByWorkspace[wsSource], fixture.token(10))
        XCTAssertEqual(fixture.manager.focusSessionSnapshot.lastFloatingFocusedByWorkspace[wsSource], floatSrc)

        fixture.focusRecorder.operations.removeAll()
        XCTAssertTrue(fixture.controller.workspaceNavigationHandler.switchWorkspace(rawWorkspaceID: "2"))
        await WindowAdmissionTestSupport.drainLayoutRefreshes(fixture.controller)
        XCTAssertTrue(fixture.focusRecorder.operations.contains("focusSpecificWindow \(fixture.token(10).windowId)"))
        XCTAssertFalse(fixture.focusRecorder.operations.contains("focusSpecificWindow \(fixture.token(3).windowId)"))
        XCTAssertFalse(fixture.focusRecorder.operations.contains("focusSpecificWindow \(fixture.token(4).windowId)"))

        XCTAssertTrue(fixture.controller.workspaceNavigationHandler.switchWorkspace(rawWorkspaceID: "1"))
        await WindowAdmissionTestSupport.drainLayoutRefreshes(fixture.controller)
        XCTAssertTrue(fixture.handler.stepLayoutHistory(.redo, in: wsDest))
        fixture.select(10, in: wsSource)
        _ = fixture.manager.rememberFocus(fixture.token(10), in: wsSource)
        _ = fixture.manager.rememberFocus(floatSrc, in: wsSource)
        XCTAssertTrue(fixture.handler.stepLayoutHistory(.undo, in: wsDest))
        await WindowAdmissionTestSupport.drainLayoutRefreshes(fixture.controller)
        XCTAssertEqual(fixture.manager.niriViewportState(for: wsSource).selectedNodeId, expectedNode10)
        XCTAssertEqual(fixture.manager.focusSessionSnapshot.lastFocusedByWorkspace[wsSource], floatSrc)
        XCTAssertEqual(fixture.manager.focusSessionSnapshot.lastTiledFocusedByWorkspace[wsSource], fixture.token(10))
        XCTAssertEqual(fixture.manager.focusSessionSnapshot.lastFloatingFocusedByWorkspace[wsSource], floatSrc)

        fixture.focusRecorder.operations.removeAll()
        XCTAssertTrue(fixture.controller.workspaceNavigationHandler.switchWorkspace(rawWorkspaceID: "2"))
        await WindowAdmissionTestSupport.drainLayoutRefreshes(fixture.controller)
        XCTAssertTrue(fixture.focusRecorder.operations.contains("focusSpecificWindow \(floatSrc.windowId)"))
        for id in [3, 4, 10] {
            XCTAssertFalse(
                fixture.focusRecorder.operations
                    .contains("focusSpecificWindow \(fixture.token(id).windowId)")
            )
        }
    }

    private func verifyUndoPreservesFloatingFocusAndRepairsStaleTiledFallback() async throws {
        let monitor = NiriGatherFixture.monitor(displayId: 9150)
        let fixture = try NiriGatherFixture(
            prefix: "UndoPreservesFloatingRepairsTiled",
            monitors: [monitor],
            workspaces: [
                .init(name: "1", layoutType: .niri),
                .init(name: "2", layoutType: .niri)
            ]
        )
        defer { fixture.controller.layoutRefreshController.resetState() }

        let wsDest = fixture.workspace("1")
        let wsSource = fixture.workspace("2")
        XCTAssertTrue(fixture.manager.setActiveWorkspace(wsDest, on: monitor.id))
        fixture.add([1], to: wsDest)
        fixture.add([3, 4, 5], to: wsSource)
        fixture.stack(4, onto: 3, in: wsSource)
        fixture.stack(5, onto: 3, in: wsSource)
        fixture.manager.withEngineMutationScope(in: wsSource) {
            guard let sourceCol = fixture.engine.columns(in: wsSource).first else {
                return XCTFail("Missing source column")
            }
            sourceCol.displayMode = .tabbed
            sourceCol.setActiveTileIdx(0)
            fixture.engine.updateTabbedColumnVisibility(column: sourceCol)
        }
        let floatToken = WindowToken(pid: 73_940, windowId: 73_940)
        _ = fixture.manager.addWindow(
            WindowAdmissionTestSupport.axRef(for: floatToken),
            pid: floatToken.pid,
            windowId: floatToken.windowId,
            to: wsSource,
            mode: .floating
        )
        fixture.select(3, in: wsSource)
        _ = fixture.manager.rememberFocus(fixture.token(3), in: wsSource)
        fixture.select(1, in: wsDest)
        _ = fixture.manager.setManagedFocus(fixture.token(1), in: wsDest, onMonitor: monitor.id)

        let handle3 = try XCTUnwrap(fixture.manager.handle(for: fixture.token(3)))
        XCTAssertEqual(
            fixture.controller.windowActionHandler.summonAndJoinSideColumnOutcome(
                handle: handle3, side: .right, anchorToken: fixture.token(1), anchorWorkspaceId: wsDest
            ),
            .summoned
        )
        _ = fixture.manager.rememberFocus(floatToken, in: wsSource)
        XCTAssertEqual(fixture.manager.lastFocusedToken(in: wsSource), fixture.token(4))
        XCTAssertEqual(fixture.manager.focusSessionSnapshot.lastFocusedByWorkspace[wsSource], floatToken)

        XCTAssertTrue(fixture.handler.stepLayoutHistory(.undo, in: wsDest))
        XCTAssertEqual(fixture.layout(wsSource), [[3, 4, 5]])
        let expectedNode3 = fixture.node(3, in: wsSource)?.id
        XCTAssertNotNil(expectedNode3)
        XCTAssertEqual(fixture.manager.niriViewportState(for: wsSource).selectedNodeId, expectedNode3)
        await WindowAdmissionTestSupport.drainLayoutRefreshes(fixture.controller)
        XCTAssertEqual(fixture.manager.niriViewportState(for: wsSource).selectedNodeId, expectedNode3)
        XCTAssertEqual(fixture.manager.focusSessionSnapshot.lastFocusedByWorkspace[wsSource], floatToken)
        XCTAssertEqual(fixture.manager.focusSessionSnapshot.lastFloatingFocusedByWorkspace[wsSource], floatToken)
        XCTAssertEqual(fixture.manager.focusSessionSnapshot.lastTiledFocusedByWorkspace[wsSource], fixture.token(3))

        fixture.focusRecorder.operations.removeAll()
        XCTAssertTrue(fixture.controller.workspaceNavigationHandler.switchWorkspace(rawWorkspaceID: "2"))
        await WindowAdmissionTestSupport.drainLayoutRefreshes(fixture.controller)
        XCTAssertTrue(fixture.focusRecorder.operations.contains("focusSpecificWindow \(floatToken.windowId)"))
        XCTAssertFalse(fixture.focusRecorder.operations.contains("focusSpecificWindow \(fixture.token(3).windowId)"))
        XCTAssertFalse(fixture.focusRecorder.operations.contains("focusSpecificWindow \(fixture.token(4).windowId)"))
    }

    private func verifySourceInitiatedNiriUndoPreservesValidFloatingFocusOnInactiveDestination() async throws {
        let monitor = NiriGatherFixture.monitor(displayId: 9151)
        let fixture = try NiriGatherFixture(
            prefix: "SrcUndoPreservesDestFloat",
            monitors: [monitor],
            workspaces: [
                .init(name: "1", layoutType: .niri),
                .init(name: "2", layoutType: .niri)
            ]
        )
        defer { fixture.controller.layoutRefreshController.resetState() }

        let wsDest = fixture.workspace("1")
        let wsSource = fixture.workspace("2")
        XCTAssertTrue(fixture.manager.setActiveWorkspace(wsDest, on: monitor.id))
        fixture.add([1, 2, 3], to: wsDest)
        fixture.stack(3, onto: 2, in: wsDest)
        fixture.manager.withEngineMutationScope(in: wsDest) {
            let cols = fixture.engine.columns(in: wsDest)
            guard cols.count == 2 else { return XCTFail("Expected 2 columns on destination") }
            cols[1].displayMode = .tabbed
            cols[1].setActiveTileIdx(0)
            fixture.engine.updateTabbedColumnVisibility(column: cols[1])
        }
        let floatDest = WindowToken(pid: 73_946, windowId: 73_946)
        _ = fixture.manager.addWindow(
            WindowAdmissionTestSupport.axRef(for: floatDest),
            pid: floatDest.pid, windowId: floatDest.windowId, to: wsDest, mode: .floating
        )
        fixture.add([4], to: wsSource)
        fixture.select(1, in: wsDest)
        _ = fixture.manager.setManagedFocus(fixture.token(1), in: wsDest, onMonitor: monitor.id)

        let handle4 = try XCTUnwrap(fixture.manager.handle(for: fixture.token(4)))
        XCTAssertEqual(
            fixture.controller.windowActionHandler.summonAndJoinSideColumnOutcome(
                handle: handle4, side: .right, anchorToken: fixture.token(1), anchorWorkspaceId: wsDest
            ),
            .summoned
        )
        await WindowAdmissionTestSupport.drainLayoutRefreshes(fixture.controller)
        fixture.select(4, in: wsDest)
        _ = fixture.manager.setManagedFocus(fixture.token(4), in: wsDest, onMonitor: monitor.id)
        _ = fixture.manager.setManagedFocus(floatDest, in: wsDest, onMonitor: monitor.id)
        XCTAssertEqual(fixture.manager.focusSessionSnapshot.lastFocusedByWorkspace[wsDest], floatDest)
        XCTAssertEqual(fixture.manager.focusSessionSnapshot.lastFloatingFocusedByWorkspace[wsDest], floatDest)
        XCTAssertEqual(fixture.manager.focusSessionSnapshot.lastTiledFocusedByWorkspace[wsDest], fixture.token(4))

        XCTAssertTrue(fixture.controller.workspaceNavigationHandler.switchWorkspace(rawWorkspaceID: "2"))
        await WindowAdmissionTestSupport.drainLayoutRefreshes(fixture.controller)
        XCTAssertTrue(fixture.handler.stepLayoutHistory(.undo, in: wsSource))
        XCTAssertEqual(fixture.layout(wsDest), [[1], [2, 3]])
        let expectedNode2 = fixture.node(2, in: wsDest)?.id
        XCTAssertNotNil(expectedNode2)
        XCTAssertEqual(fixture.manager.niriViewportState(for: wsDest).selectedNodeId, expectedNode2)
        await WindowAdmissionTestSupport.drainLayoutRefreshes(fixture.controller)
        XCTAssertEqual(fixture.manager.niriViewportState(for: wsDest).selectedNodeId, expectedNode2)
        XCTAssertEqual(fixture.manager.focusSessionSnapshot.lastFocusedByWorkspace[wsDest], floatDest)
        XCTAssertEqual(fixture.manager.focusSessionSnapshot.lastFloatingFocusedByWorkspace[wsDest], floatDest)
        XCTAssertEqual(fixture.manager.focusSessionSnapshot.lastTiledFocusedByWorkspace[wsDest], fixture.token(2))

        fixture.focusRecorder.operations.removeAll()
        XCTAssertTrue(fixture.controller.workspaceNavigationHandler.switchWorkspace(rawWorkspaceID: "1"))
        await WindowAdmissionTestSupport.drainLayoutRefreshes(fixture.controller)
        XCTAssertTrue(fixture.focusRecorder.operations.contains("focusSpecificWindow \(floatDest.windowId)"))
        for id in [1, 2, 3, 4] {
            XCTAssertFalse(
                fixture.focusRecorder.operations
                    .contains("focusSpecificWindow \(fixture.token(id).windowId)")
            )
        }
    }

    private func verifyImmediateSwitchAfterUndoWithParkedReturningWindowFocusesRestoredTab() async throws {
        let monitor = NiriGatherFixture.monitor(displayId: 9152)
        let fixture = try NiriGatherFixture(
            prefix: "ImmediateSwitchParkedReturn",
            monitors: [monitor],
            workspaces: [
                .init(name: "1", layoutType: .niri),
                .init(name: "2", layoutType: .niri)
            ]
        )
        defer { fixture.controller.layoutRefreshController.resetState() }

        let wsDest = fixture.workspace("1")
        let wsSource = fixture.workspace("2")
        XCTAssertTrue(fixture.manager.setActiveWorkspace(wsDest, on: monitor.id))
        fixture.add([1], to: wsDest)
        fixture.add([3, 4, 5], to: wsSource)
        fixture.stack(4, onto: 3, in: wsSource)
        fixture.stack(5, onto: 3, in: wsSource)
        fixture.manager.withEngineMutationScope(in: wsSource) {
            guard let sourceCol = fixture.engine.columns(in: wsSource).first else {
                return XCTFail("Missing source column")
            }
            sourceCol.displayMode = .tabbed
            sourceCol.setActiveTileIdx(0)
            fixture.engine.updateTabbedColumnVisibility(column: sourceCol)
        }
        fixture.select(3, in: wsSource)
        _ = fixture.manager.rememberFocus(fixture.token(3), in: wsSource)
        fixture.select(1, in: wsDest)
        _ = fixture.manager.setManagedFocus(fixture.token(1), in: wsDest, onMonitor: monitor.id)

        let handle3 = try XCTUnwrap(fixture.manager.handle(for: fixture.token(3)))
        XCTAssertEqual(
            fixture.controller.windowActionHandler.summonAndJoinSideColumnOutcome(
                handle: handle3, side: .right, anchorToken: fixture.token(1), anchorWorkspaceId: wsDest
            ),
            .summoned
        )
        await WindowAdmissionTestSupport.drainLayoutRefreshes(fixture.controller)

        fixture.manager.setHiddenState(
            HiddenState(proportionalPosition: .zero, referenceMonitorId: monitor.id, reason: .workspaceInactive),
            for: fixture.token(4)
        )
        fixture.manager.setHiddenState(
            HiddenState(proportionalPosition: .zero, referenceMonitorId: monitor.id, reason: .workspaceInactive),
            for: fixture.token(5)
        )
        fixture.manager.setHiddenState(
            HiddenState(proportionalPosition: .zero, referenceMonitorId: monitor.id, reason: .layoutTransient(.right)),
            for: fixture.token(3)
        )

        XCTAssertTrue(fixture.handler.stepLayoutHistory(.undo, in: wsDest))
        XCTAssertEqual(fixture.manager.hiddenState(for: fixture.token(3))?.workspaceInactive, true)
        XCTAssertEqual(fixture.manager.focusSessionSnapshot.lastFocusedByWorkspace[wsSource], fixture.token(3))

        fixture.focusRecorder.operations.removeAll()
        XCTAssertTrue(fixture.controller.workspaceNavigationHandler.switchWorkspace(rawWorkspaceID: "2"))
        await WindowAdmissionTestSupport.drainLayoutRefreshes(fixture.controller)
        XCTAssertTrue(fixture.focusRecorder.operations.contains("focusSpecificWindow \(fixture.token(3).windowId)"))
        XCTAssertFalse(fixture.focusRecorder.operations.contains("focusSpecificWindow \(fixture.token(4).windowId)"))
        XCTAssertFalse(fixture.focusRecorder.operations.contains("focusSpecificWindow \(fixture.token(5).windowId)"))
    }

    private func verifyUndoReconcilesMinimizedFloatingFallbackAlongsideValidTiledFocus() async throws {
        let monitor = NiriGatherFixture.monitor(displayId: 9153)
        let fixture = try NiriGatherFixture(
            prefix: "UndoMinimizedFloatFallback",
            monitors: [monitor],
            workspaces: [
                .init(name: "1", layoutType: .niri),
                .init(name: "2", layoutType: .niri)
            ]
        )
        defer { fixture.controller.layoutRefreshController.resetState() }

        let wsDest = fixture.workspace("1")
        let wsSource = fixture.workspace("2")
        XCTAssertTrue(fixture.manager.setActiveWorkspace(wsDest, on: monitor.id))
        fixture.add([1], to: wsDest)
        fixture.add([10, 3, 4, 5], to: wsSource)
        fixture.stack(4, onto: 3, in: wsSource)
        fixture.stack(5, onto: 3, in: wsSource)
        fixture.manager.withEngineMutationScope(in: wsSource) {
            let cols = fixture.engine.columns(in: wsSource)
            guard cols.count == 2 else { return XCTFail("Expected 2 columns on source") }
            cols[1].displayMode = .tabbed
            cols[1].setActiveTileIdx(0)
            fixture.engine.updateTabbedColumnVisibility(column: cols[1])
        }
        let floatMin = WindowToken(pid: 73_947, windowId: 73_947)
        _ = fixture.manager.addWindow(
            WindowAdmissionTestSupport.axRef(for: floatMin),
            pid: floatMin.pid, windowId: floatMin.windowId, to: wsSource, mode: .floating
        )
        fixture.select(3, in: wsSource)
        _ = fixture.manager.rememberFocus(fixture.token(3), in: wsSource)
        fixture.select(1, in: wsDest)
        _ = fixture.manager.setManagedFocus(fixture.token(1), in: wsDest, onMonitor: monitor.id)

        let handle3 = try XCTUnwrap(fixture.manager.handle(for: fixture.token(3)))
        XCTAssertEqual(
            fixture.controller.windowActionHandler.summonAndJoinSideColumnOutcome(
                handle: handle3, side: .right, anchorToken: fixture.token(1), anchorWorkspaceId: wsDest
            ),
            .summoned
        )
        _ = fixture.manager.applySessionPatch(.init(
            workspaceId: wsSource, viewportState: nil, rememberedFocusToken: floatMin,
            plannedSeq: fixture.manager.worldSeq
        ))
        _ = fixture.manager.rememberFocus(fixture.token(10), in: wsSource)
        XCTAssertTrue(fixture.manager.setWindowMinimized(true, token: floatMin))
        XCTAssertEqual(fixture.manager.focusSessionSnapshot.lastFloatingFocusedByWorkspace[wsSource], floatMin)

        XCTAssertTrue(fixture.handler.stepLayoutHistory(.undo, in: wsDest))
        XCTAssertEqual(fixture.manager.focusSessionSnapshot.lastFocusedByWorkspace[wsSource], fixture.token(10))
        XCTAssertEqual(fixture.manager.focusSessionSnapshot.lastTiledFocusedByWorkspace[wsSource], fixture.token(10))
        XCTAssertNil(fixture.manager.focusSessionSnapshot.lastFloatingFocusedByWorkspace[wsSource])

        let floatOther = WindowToken(pid: 73_948, windowId: 73_948)
        _ = fixture.manager.addWindow(
            WindowAdmissionTestSupport.axRef(for: floatOther),
            pid: floatOther.pid, windowId: floatOther.windowId, to: wsSource, mode: .floating
        )
        XCTAssertTrue(fixture.handler.stepLayoutHistory(.redo, in: wsDest))
        _ = fixture.manager.applySessionPatch(.init(
            workspaceId: wsSource, viewportState: nil, rememberedFocusToken: floatMin,
            plannedSeq: fixture.manager.worldSeq
        ))
        _ = fixture.manager.rememberFocus(fixture.token(10), in: wsSource)
        XCTAssertEqual(fixture.manager.focusSessionSnapshot.lastFloatingFocusedByWorkspace[wsSource], floatMin)

        XCTAssertTrue(fixture.handler.stepLayoutHistory(.undo, in: wsDest))
        XCTAssertEqual(fixture.manager.focusSessionSnapshot.lastFocusedByWorkspace[wsSource], fixture.token(10))
        XCTAssertEqual(fixture.manager.focusSessionSnapshot.lastTiledFocusedByWorkspace[wsSource], fixture.token(10))
        XCTAssertEqual(fixture.manager.focusSessionSnapshot.lastFloatingFocusedByWorkspace[wsSource], floatOther)
    }

    private func verifyUndoPreservesDistinctValidTiledPrimaryAndFallbackAcrossRelayout() async throws {
        let monitor = NiriGatherFixture.monitor(displayId: 9154)
        let fixture = try NiriGatherFixture(
            prefix: "UndoDistinctValidTiledFocus",
            monitors: [monitor],
            workspaces: [
                .init(name: "1", layoutType: .niri),
                .init(name: "2", layoutType: .niri)
            ]
        )
        defer { fixture.controller.layoutRefreshController.resetState() }

        let wsDest = fixture.workspace("1")
        let wsSource = fixture.workspace("2")
        XCTAssertTrue(fixture.manager.setActiveWorkspace(wsDest, on: monitor.id))
        fixture.add([1], to: wsDest)
        fixture.add([10, 11, 3, 4, 5], to: wsSource)
        fixture.stack(4, onto: 3, in: wsSource)
        fixture.stack(5, onto: 3, in: wsSource)
        fixture.manager.withEngineMutationScope(in: wsSource) {
            let cols = fixture.engine.columns(in: wsSource)
            guard cols.count == 3 else { return XCTFail("Expected 3 columns on source") }
            cols[2].displayMode = .tabbed
            cols[2].setActiveTileIdx(0)
            fixture.engine.updateTabbedColumnVisibility(column: cols[2])
        }
        fixture.select(3, in: wsSource)
        _ = fixture.manager.rememberFocus(fixture.token(3), in: wsSource)
        fixture.select(1, in: wsDest)
        _ = fixture.manager.setManagedFocus(fixture.token(1), in: wsDest, onMonitor: monitor.id)

        let handle3 = try XCTUnwrap(fixture.manager.handle(for: fixture.token(3)))
        XCTAssertEqual(
            fixture.controller.windowActionHandler.summonAndJoinSideColumnOutcome(
                handle: handle3, side: .right, anchorToken: fixture.token(1), anchorWorkspaceId: wsDest
            ),
            .summoned
        )
        _ = fixture.manager.rememberFocus(fixture.token(10), in: wsSource)
        _ = fixture.manager.applySessionPatch(.init(
            workspaceId: wsSource, viewportState: nil, rememberedFocusToken: fixture.token(11),
            plannedSeq: fixture.manager.worldSeq
        ))
        fixture.select(11, in: wsSource)
        fixture.manager.withNiriViewportState(for: wsSource) { $0.activeColumnIndex = 2 }
        XCTAssertEqual(fixture.manager.niriViewportState(for: wsSource).activeColumnIndex, 2)
        XCTAssertEqual(fixture.manager.focusSessionSnapshot.lastFocusedByWorkspace[wsSource], fixture.token(10))
        XCTAssertEqual(fixture.manager.focusSessionSnapshot.lastTiledFocusedByWorkspace[wsSource], fixture.token(11))

        XCTAssertTrue(fixture.handler.stepLayoutHistory(.undo, in: wsDest))
        XCTAssertEqual(fixture.layout(wsSource), [[10], [11], [3, 4, 5]])
        let expectedNode11 = fixture.node(11, in: wsSource)?.id
        XCTAssertNotNil(expectedNode11)
        XCTAssertEqual(fixture.manager.niriViewportState(for: wsSource).selectedNodeId, expectedNode11)
        XCTAssertEqual(fixture.manager.niriViewportState(for: wsSource).activeColumnIndex, 2)
        XCTAssertEqual(fixture.manager.focusSessionSnapshot.lastFocusedByWorkspace[wsSource], fixture.token(10))
        XCTAssertEqual(fixture.manager.focusSessionSnapshot.lastTiledFocusedByWorkspace[wsSource], fixture.token(11))
        XCTAssertNil(fixture.manager.focusSessionSnapshot.lastFloatingFocusedByWorkspace[wsSource])

        await WindowAdmissionTestSupport.drainLayoutRefreshes(fixture.controller)
        XCTAssertEqual(fixture.manager.niriViewportState(for: wsSource).selectedNodeId, expectedNode11)
        XCTAssertEqual(fixture.manager.niriViewportState(for: wsSource).activeColumnIndex, 2)
        XCTAssertEqual(fixture.manager.focusSessionSnapshot.lastFocusedByWorkspace[wsSource], fixture.token(10))
        XCTAssertEqual(fixture.manager.focusSessionSnapshot.lastTiledFocusedByWorkspace[wsSource], fixture.token(11))
        XCTAssertNil(fixture.manager.focusSessionSnapshot.lastFloatingFocusedByWorkspace[wsSource])

        fixture.focusRecorder.operations.removeAll()
        XCTAssertTrue(fixture.controller.workspaceNavigationHandler.switchWorkspace(rawWorkspaceID: "2"))
        await WindowAdmissionTestSupport.drainLayoutRefreshes(fixture.controller)
        XCTAssertTrue(fixture.focusRecorder.operations.contains("focusSpecificWindow \(fixture.token(10).windowId)"))
        for id in [3, 4, 11] {
            XCTAssertFalse(
                fixture.focusRecorder.operations
                    .contains("focusSpecificWindow \(fixture.token(id).windowId)")
            )
        }
    }

    private func verifyCrossWorkspaceSummonResolvesVisibleSourceTab(
        destinationIsDwindle: Bool,
        displayId: UInt32
    ) async throws {
        let monitor = NiriGatherFixture.monitor(displayId: displayId)
        let fixture = try NiriGatherFixture(
            prefix: destinationIsDwindle ? "SummonDwindleSourceTab" : "SummonNiriSourceTab",
            monitors: [monitor],
            workspaces: [
                .init(name: "1", layoutType: destinationIsDwindle ? .dwindle : .niri),
                .init(name: "2", layoutType: .niri)
            ]
        )
        defer { fixture.controller.layoutRefreshController.resetState() }

        let wsDest = fixture.workspace("1")
        let wsSource = fixture.workspace("2")
        XCTAssertTrue(fixture.manager.setActiveWorkspace(wsDest, on: monitor.id))
        fixture.add([1], to: wsDest)
        fixture.add([3, 4, 5], to: wsSource)
        fixture.stack(4, onto: 3, in: wsSource)
        fixture.manager.withEngineMutationScope(in: wsSource) {
            let cols = fixture.engine.columns(in: wsSource)
            guard cols.count == 2 else { return XCTFail("Expected 2 columns on source") }
            cols[0].displayMode = .tabbed
            cols[0].setActiveTileIdx(1)
            fixture.engine.updateTabbedColumnVisibility(column: cols[0])
        }
        fixture.select(5, in: wsSource)
        _ = fixture.manager.rememberFocus(fixture.token(5), in: wsSource)
        if !destinationIsDwindle {
            fixture.select(1, in: wsDest)
        }
        _ = fixture.manager.setManagedFocus(fixture.token(1), in: wsDest, onMonitor: monitor.id)

        let handle5 = try XCTUnwrap(fixture.manager.handle(for: fixture.token(5)))
        if destinationIsDwindle {
            XCTAssertTrue(
                fixture.controller.windowActionHandler.summonWindow(
                    handle: handle5,
                    side: .right,
                    anchorToken: fixture.token(1),
                    anchorWorkspaceId: wsDest
                )
            )
        } else {
            XCTAssertEqual(
                fixture.controller.windowActionHandler.summonAndJoinSideColumnOutcome(
                    handle: handle5,
                    side: .right,
                    anchorToken: fixture.token(1),
                    anchorWorkspaceId: wsDest
                ),
                .summoned
            )
        }

        XCTAssertEqual(fixture.layout(wsSource), [[3, 4]])
        let expectedNode4 = fixture.node(4, in: wsSource)?.id
        XCTAssertNotNil(expectedNode4)
        XCTAssertEqual(fixture.manager.niriViewportState(for: wsSource).selectedNodeId, expectedNode4)
        XCTAssertEqual(fixture.manager.focusSessionSnapshot.lastFocusedByWorkspace[wsSource], fixture.token(4))
        XCTAssertEqual(fixture.manager.focusSessionSnapshot.lastTiledFocusedByWorkspace[wsSource], fixture.token(4))
        XCTAssertNil(fixture.manager.focusSessionSnapshot.lastFloatingFocusedByWorkspace[wsSource])

        await WindowAdmissionTestSupport.drainLayoutRefreshes(fixture.controller)
        XCTAssertEqual(fixture.manager.niriViewportState(for: wsSource).selectedNodeId, expectedNode4)
        XCTAssertEqual(fixture.manager.focusSessionSnapshot.lastFocusedByWorkspace[wsSource], fixture.token(4))
        XCTAssertEqual(fixture.manager.focusSessionSnapshot.lastTiledFocusedByWorkspace[wsSource], fixture.token(4))
        XCTAssertNil(fixture.manager.focusSessionSnapshot.lastFloatingFocusedByWorkspace[wsSource])

        fixture.focusRecorder.operations.removeAll()
        XCTAssertTrue(fixture.controller.workspaceNavigationHandler.switchWorkspace(rawWorkspaceID: "2"))
        await WindowAdmissionTestSupport.drainLayoutRefreshes(fixture.controller)
        XCTAssertTrue(fixture.focusRecorder.operations.contains("focusSpecificWindow \(fixture.token(4).windowId)"))
        XCTAssertFalse(fixture.focusRecorder.operations.contains("focusSpecificWindow \(fixture.token(3).windowId)"))
    }

    private func verifyCrossWorkspaceSummonWithFloatingPrimaryResolvesVisibleTiledFallback() async throws {
        let monitor = NiriGatherFixture.monitor(displayId: 9157)
        let fixture = try NiriGatherFixture(
            prefix: "SummonFloatingPrimarySourceTab",
            monitors: [monitor],
            workspaces: [
                .init(name: "1", layoutType: .niri),
                .init(name: "2", layoutType: .niri)
            ]
        )
        defer { fixture.controller.layoutRefreshController.resetState() }

        let wsDest = fixture.workspace("1")
        let wsSource = fixture.workspace("2")
        XCTAssertTrue(fixture.manager.setActiveWorkspace(wsDest, on: monitor.id))
        fixture.add([1], to: wsDest)
        fixture.add([3, 4, 5], to: wsSource)
        fixture.stack(4, onto: 3, in: wsSource)
        fixture.manager.withEngineMutationScope(in: wsSource) {
            let cols = fixture.engine.columns(in: wsSource)
            guard cols.count == 2 else { return XCTFail("Expected 2 columns on source") }
            cols[0].displayMode = .tabbed
            cols[0].setActiveTileIdx(1)
            fixture.engine.updateTabbedColumnVisibility(column: cols[0])
        }
        let floatSource = WindowToken(pid: 73_950, windowId: 73_950)
        _ = fixture.manager.addWindow(
            WindowAdmissionTestSupport.axRef(for: floatSource),
            pid: floatSource.pid,
            windowId: floatSource.windowId,
            to: wsSource,
            mode: .floating
        )
        fixture.select(5, in: wsSource)
        _ = fixture.manager.rememberFocus(fixture.token(5), in: wsSource)
        _ = fixture.manager.rememberFocus(floatSource, in: wsSource)
        XCTAssertEqual(fixture.manager.focusSessionSnapshot.lastFocusedByWorkspace[wsSource], floatSource)
        XCTAssertEqual(fixture.manager.focusSessionSnapshot.lastTiledFocusedByWorkspace[wsSource], fixture.token(5))
        XCTAssertEqual(fixture.manager.focusSessionSnapshot.lastFloatingFocusedByWorkspace[wsSource], floatSource)

        fixture.select(1, in: wsDest)
        _ = fixture.manager.setManagedFocus(fixture.token(1), in: wsDest, onMonitor: monitor.id)

        let handle5 = try XCTUnwrap(fixture.manager.handle(for: fixture.token(5)))
        XCTAssertEqual(
            fixture.controller.windowActionHandler.summonAndJoinSideColumnOutcome(
                handle: handle5,
                side: .right,
                anchorToken: fixture.token(1),
                anchorWorkspaceId: wsDest
            ),
            .summoned
        )

        XCTAssertEqual(fixture.layout(wsSource), [[3, 4]])
        let expectedNode4 = fixture.node(4, in: wsSource)?.id
        XCTAssertNotNil(expectedNode4)
        XCTAssertEqual(fixture.manager.niriViewportState(for: wsSource).selectedNodeId, expectedNode4)
        XCTAssertEqual(fixture.manager.focusSessionSnapshot.lastFocusedByWorkspace[wsSource], floatSource)
        XCTAssertEqual(fixture.manager.focusSessionSnapshot.lastTiledFocusedByWorkspace[wsSource], fixture.token(4))
        XCTAssertEqual(fixture.manager.focusSessionSnapshot.lastFloatingFocusedByWorkspace[wsSource], floatSource)

        await WindowAdmissionTestSupport.drainLayoutRefreshes(fixture.controller)
        XCTAssertEqual(fixture.manager.niriViewportState(for: wsSource).selectedNodeId, expectedNode4)
        XCTAssertEqual(fixture.manager.focusSessionSnapshot.lastFocusedByWorkspace[wsSource], floatSource)
        XCTAssertEqual(fixture.manager.focusSessionSnapshot.lastTiledFocusedByWorkspace[wsSource], fixture.token(4))
        XCTAssertEqual(fixture.manager.focusSessionSnapshot.lastFloatingFocusedByWorkspace[wsSource], floatSource)

        fixture.focusRecorder.operations.removeAll()
        XCTAssertTrue(fixture.controller.workspaceNavigationHandler.switchWorkspace(rawWorkspaceID: "2"))
        await WindowAdmissionTestSupport.drainLayoutRefreshes(fixture.controller)
        XCTAssertTrue(fixture.focusRecorder.operations.contains("focusSpecificWindow \(floatSource.windowId)"))
        XCTAssertFalse(fixture.focusRecorder.operations.contains("focusSpecificWindow \(fixture.token(3).windowId)"))
        XCTAssertFalse(fixture.focusRecorder.operations.contains("focusSpecificWindow \(fixture.token(4).windowId)"))
    }

    private func verifyCrossWorkspaceSummonActiveTabFromSingleTabbedColumnFocusesRemainingTab() async throws {
        let monitor = NiriGatherFixture.monitor(displayId: 9158)
        let fixture = try NiriGatherFixture(
            prefix: "SummonSingleTabbedColActive",
            monitors: [monitor],
            workspaces: [
                .init(name: "1", layoutType: .niri),
                .init(name: "2", layoutType: .niri)
            ]
        )
        defer { fixture.controller.layoutRefreshController.resetState() }

        let wsDest = fixture.workspace("1")
        let wsSource = fixture.workspace("2")
        XCTAssertTrue(fixture.manager.setActiveWorkspace(wsDest, on: monitor.id))
        fixture.add([1], to: wsDest)
        fixture.add([3, 4], to: wsSource)
        fixture.stack(4, onto: 3, in: wsSource)
        fixture.manager.withEngineMutationScope(in: wsSource) {
            guard let sourceCol = fixture.engine.columns(in: wsSource).first else {
                return XCTFail("Expected 1 column on source")
            }
            sourceCol.displayMode = .tabbed
            sourceCol.setActiveTileIdx(1)
            fixture.engine.updateTabbedColumnVisibility(column: sourceCol)
        }
        fixture.select(4, in: wsSource)
        _ = fixture.manager.rememberFocus(fixture.token(4), in: wsSource)
        fixture.manager.setHiddenState(
            HiddenState(proportionalPosition: .zero, referenceMonitorId: monitor.id, reason: .layoutTransient(.right)),
            for: fixture.token(3)
        )
        fixture.manager.setHiddenState(
            HiddenState(proportionalPosition: .zero, referenceMonitorId: monitor.id, reason: .workspaceInactive),
            for: fixture.token(4)
        )
        fixture.select(1, in: wsDest)
        _ = fixture.manager.setManagedFocus(fixture.token(1), in: wsDest, onMonitor: monitor.id)

        let handle4 = try XCTUnwrap(fixture.manager.handle(for: fixture.token(4)))
        XCTAssertEqual(
            fixture.controller.windowActionHandler.summonAndJoinSideColumnOutcome(
                handle: handle4,
                side: .right,
                anchorToken: fixture.token(1),
                anchorWorkspaceId: wsDest
            ),
            .summoned
        )

        XCTAssertEqual(fixture.layout(wsSource), [[3]])
        let expectedNode3 = fixture.node(3, in: wsSource)?.id
        XCTAssertNotNil(expectedNode3)
        XCTAssertEqual(fixture.manager.niriViewportState(for: wsSource).selectedNodeId, expectedNode3)
        XCTAssertEqual(fixture.manager.focusSessionSnapshot.lastFocusedByWorkspace[wsSource], fixture.token(3))
        XCTAssertEqual(fixture.manager.focusSessionSnapshot.lastTiledFocusedByWorkspace[wsSource], fixture.token(3))
        XCTAssertEqual(
            fixture.manager.entry(for: fixture.token(3))?.hiddenState?.reason,
            .workspaceInactive
        )

        fixture.focusRecorder.operations.removeAll()
        XCTAssertTrue(fixture.controller.workspaceNavigationHandler.switchWorkspace(rawWorkspaceID: "2"))
        await WindowAdmissionTestSupport.drainLayoutRefreshes(fixture.controller)
        XCTAssertTrue(fixture.focusRecorder.operations.contains("focusSpecificWindow \(fixture.token(3).windowId)"))
    }

    private func verifyCrossWorkspaceSummonWithClearedSourceHistoryFocusesVisibleTabBeforeRelayout() async throws {
        let monitor = NiriGatherFixture.monitor(displayId: 9159)
        let fixture = try NiriGatherFixture(
            prefix: "SummonClearedHistoryVisibleTab",
            monitors: [monitor],
            workspaces: [
                .init(name: "1", layoutType: .niri),
                .init(name: "2", layoutType: .niri)
            ]
        )
        defer { fixture.controller.layoutRefreshController.resetState() }

        let wsDest = fixture.workspace("1")
        let wsSource = fixture.workspace("2")
        XCTAssertTrue(fixture.manager.setActiveWorkspace(wsDest, on: monitor.id))
        fixture.add([1], to: wsDest)
        fixture.add([3, 4, 5], to: wsSource)
        fixture.stack(4, onto: 3, in: wsSource)
        fixture.manager.withEngineMutationScope(in: wsSource) {
            let cols = fixture.engine.columns(in: wsSource)
            guard cols.count == 2 else { return XCTFail("Expected 2 columns on source") }
            cols[0].displayMode = .tabbed
            cols[0].setActiveTileIdx(1)
            fixture.engine.updateTabbedColumnVisibility(column: cols[0])
        }
        fixture.select(5, in: wsSource)
        fixture.manager.forgetRememberedFocus(in: wsSource)
        XCTAssertNil(fixture.manager.focusSessionSnapshot.lastFocusedByWorkspace[wsSource])
        XCTAssertNil(fixture.manager.focusSessionSnapshot.lastTiledFocusedByWorkspace[wsSource])
        XCTAssertNil(fixture.manager.focusSessionSnapshot.lastFloatingFocusedByWorkspace[wsSource])
        fixture.select(1, in: wsDest)
        _ = fixture.manager.setManagedFocus(fixture.token(1), in: wsDest, onMonitor: monitor.id)

        let handle5 = try XCTUnwrap(fixture.manager.handle(for: fixture.token(5)))
        XCTAssertEqual(
            fixture.controller.windowActionHandler.summonAndJoinSideColumnOutcome(
                handle: handle5,
                side: .right,
                anchorToken: fixture.token(1),
                anchorWorkspaceId: wsDest
            ),
            .summoned
        )

        XCTAssertEqual(fixture.layout(wsSource), [[3, 4]])
        let expectedNode4 = fixture.node(4, in: wsSource)?.id
        XCTAssertNotNil(expectedNode4)
        XCTAssertEqual(fixture.manager.niriViewportState(for: wsSource).selectedNodeId, expectedNode4)
        XCTAssertNil(fixture.manager.focusSessionSnapshot.lastFocusedByWorkspace[wsSource])
        XCTAssertNil(fixture.manager.focusSessionSnapshot.lastTiledFocusedByWorkspace[wsSource])
        XCTAssertNil(fixture.manager.focusSessionSnapshot.lastFloatingFocusedByWorkspace[wsSource])

        fixture.focusRecorder.operations.removeAll()
        XCTAssertTrue(fixture.controller.workspaceNavigationHandler.switchWorkspace(rawWorkspaceID: "2"))
        await WindowAdmissionTestSupport.drainLayoutRefreshes(fixture.controller)
        XCTAssertTrue(fixture.focusRecorder.operations.contains("focusSpecificWindow \(fixture.token(4).windowId)"))
        XCTAssertFalse(fixture.focusRecorder.operations.contains("focusSpecificWindow \(fixture.token(3).windowId)"))
    }

    private func verifyCrossWorkspaceSummonActiveTabWithClearedSourceHistoryAndParkedTab() async throws {
        let monitor = NiriGatherFixture.monitor(displayId: 9160)
        let fixture = try NiriGatherFixture(
            prefix: "SummonClearedHistoryParkedTab",
            monitors: [monitor],
            workspaces: [
                .init(name: "1", layoutType: .niri),
                .init(name: "2", layoutType: .niri)
            ]
        )
        defer { fixture.controller.layoutRefreshController.resetState() }

        let wsDest = fixture.workspace("1")
        let wsSource = fixture.workspace("2")
        XCTAssertTrue(fixture.manager.setActiveWorkspace(wsDest, on: monitor.id))
        fixture.add([1], to: wsDest)
        fixture.add([3, 4], to: wsSource)
        fixture.stack(4, onto: 3, in: wsSource)
        fixture.manager.withEngineMutationScope(in: wsSource) {
            guard let sourceCol = fixture.engine.columns(in: wsSource).first else {
                return XCTFail("Expected 1 column on source")
            }
            sourceCol.displayMode = .tabbed
            sourceCol.setActiveTileIdx(1)
            fixture.engine.updateTabbedColumnVisibility(column: sourceCol)
        }
        fixture.select(4, in: wsSource)
        fixture.manager.setHiddenState(
            HiddenState(proportionalPosition: .zero, referenceMonitorId: monitor.id, reason: .layoutTransient(.right)),
            for: fixture.token(3)
        )
        fixture.manager.setHiddenState(
            HiddenState(proportionalPosition: .zero, referenceMonitorId: monitor.id, reason: .workspaceInactive),
            for: fixture.token(4)
        )
        fixture.manager.forgetRememberedFocus(in: wsSource)
        XCTAssertNil(fixture.manager.focusSessionSnapshot.lastFocusedByWorkspace[wsSource])
        XCTAssertNil(fixture.manager.focusSessionSnapshot.lastTiledFocusedByWorkspace[wsSource])
        XCTAssertNil(fixture.manager.focusSessionSnapshot.lastFloatingFocusedByWorkspace[wsSource])
        fixture.select(1, in: wsDest)
        _ = fixture.manager.setManagedFocus(fixture.token(1), in: wsDest, onMonitor: monitor.id)

        let handle4 = try XCTUnwrap(fixture.manager.handle(for: fixture.token(4)))
        XCTAssertEqual(
            fixture.controller.windowActionHandler.summonAndJoinSideColumnOutcome(
                handle: handle4,
                side: .right,
                anchorToken: fixture.token(1),
                anchorWorkspaceId: wsDest
            ),
            .summoned
        )

        XCTAssertEqual(fixture.layout(wsSource), [[3]])
        let expectedNode3 = fixture.node(3, in: wsSource)?.id
        XCTAssertNotNil(expectedNode3)
        XCTAssertEqual(fixture.manager.niriViewportState(for: wsSource).selectedNodeId, expectedNode3)
        XCTAssertNil(fixture.manager.focusSessionSnapshot.lastFocusedByWorkspace[wsSource])
        XCTAssertNil(fixture.manager.focusSessionSnapshot.lastTiledFocusedByWorkspace[wsSource])
        XCTAssertNil(fixture.manager.focusSessionSnapshot.lastFloatingFocusedByWorkspace[wsSource])
        XCTAssertEqual(
            fixture.manager.entry(for: fixture.token(3))?.hiddenState?.reason,
            .workspaceInactive
        )

        fixture.focusRecorder.operations.removeAll()
        XCTAssertTrue(fixture.controller.workspaceNavigationHandler.switchWorkspace(rawWorkspaceID: "2"))
        await WindowAdmissionTestSupport.drainLayoutRefreshes(fixture.controller)
        XCTAssertTrue(fixture.focusRecorder.operations.contains("focusSpecificWindow \(fixture.token(3).windowId)"))
    }

    private func verifyClearedHistoryHiddenTabSelectionResolvesVisibleActiveTab() throws {
        let monitor = NiriGatherFixture.monitor(displayId: 9167)
        let fixture = try NiriGatherFixture(
            prefix: "ClearedHistoryHiddenTabSelection",
            monitors: [monitor],
            workspaces: [
                .init(name: "1", layoutType: .niri)
            ]
        )
        defer { fixture.controller.layoutRefreshController.resetState() }

        let workspaceId = fixture.workspace("1")
        XCTAssertTrue(fixture.manager.setActiveWorkspace(workspaceId, on: monitor.id))
        fixture.add([2, 3, 4], to: workspaceId)
        fixture.stack(4, onto: 3, in: workspaceId)
        fixture.manager.withEngineMutationScope(in: workspaceId) {
            let cols = fixture.engine.columns(in: workspaceId)
            guard cols.count == 2 else {
                return XCTFail("Expected 2 columns")
            }
            cols[1].displayMode = .tabbed
            cols[1].setActiveTileIdx(1)
            fixture.engine.updateTabbedColumnVisibility(column: cols[1])
        }
        XCTAssertEqual(fixture.layout(workspaceId), [[2], [3, 4]])
        XCTAssertEqual(fixture.node(3, in: workspaceId)?.isHiddenInTabbedMode, true)
        XCTAssertEqual(fixture.node(4, in: workspaceId)?.isHiddenInTabbedMode, false)

        fixture.select(3, in: workspaceId)
        fixture.manager.forgetRememberedFocus(in: workspaceId)
        XCTAssertNil(fixture.manager.focusSessionSnapshot.lastFocusedByWorkspace[workspaceId])
        XCTAssertNil(fixture.manager.focusSessionSnapshot.lastTiledFocusedByWorkspace[workspaceId])
        XCTAssertNil(fixture.manager.focusSessionSnapshot.lastFloatingFocusedByWorkspace[workspaceId])

        XCTAssertEqual(fixture.manager.preferredVisibleTiledFocusToken(in: workspaceId), fixture.token(4))
        XCTAssertEqual(fixture.manager.resolveWorkspaceFocusToken(in: workspaceId), fixture.token(4))
    }

    private func verifyRememberedHiddenTabResolvesVisibleSiblingWhilePreservingPendingAndFloatingMRU() throws {
        let monitor = NiriGatherFixture.monitor(displayId: 9170)
        let fixture = try NiriGatherFixture(
            prefix: "RememberedHiddenTabVisibility",
            monitors: [monitor],
            workspaces: [
                .init(name: "1", layoutType: .niri)
            ]
        )
        defer { fixture.controller.layoutRefreshController.resetState() }

        let workspaceId = fixture.workspace("1")
        XCTAssertTrue(fixture.manager.setActiveWorkspace(workspaceId, on: monitor.id))
        fixture.add([2, 3, 4], to: workspaceId)
        fixture.stack(4, onto: 3, in: workspaceId)
        fixture.manager.withEngineMutationScope(in: workspaceId) {
            let cols = fixture.engine.columns(in: workspaceId)
            guard cols.count == 2 else {
                return XCTFail("Expected 2 columns")
            }
            cols[1].displayMode = .tabbed
            cols[1].setActiveTileIdx(1)
            fixture.engine.updateTabbedColumnVisibility(column: cols[1])
        }
        XCTAssertEqual(fixture.layout(workspaceId), [[2], [3, 4]])
        XCTAssertEqual(fixture.node(3, in: workspaceId)?.isHiddenInTabbedMode, true)
        XCTAssertEqual(fixture.node(4, in: workspaceId)?.isHiddenInTabbedMode, false)

        let floatTok = WindowToken(pid: 73_970, windowId: 73_970)
        _ = fixture.manager.addWindow(
            WindowAdmissionTestSupport.axRef(for: floatTok),
            pid: floatTok.pid,
            windowId: floatTok.windowId,
            to: workspaceId,
            mode: .floating
        )

        _ = fixture.manager.rememberFocus(fixture.token(3), in: workspaceId)
        XCTAssertEqual(fixture.manager.preferredVisibleTiledFocusToken(in: workspaceId), fixture.token(4))
        XCTAssertEqual(fixture.manager.resolveWorkspaceFocusToken(in: workspaceId), fixture.token(4))

        _ = fixture.manager.rememberFocus(floatTok, in: workspaceId)
        XCTAssertEqual(fixture.manager.resolveWorkspaceFocusToken(in: workspaceId), floatTok)
        XCTAssertEqual(fixture.manager.preferredVisibleTiledFocusToken(in: workspaceId), fixture.token(4))

        _ = fixture.manager.beginManagedFocusRequest(
            fixture.token(3),
            in: workspaceId,
            onMonitor: monitor.id,
            requestId: 999
        )
        XCTAssertEqual(fixture.manager.preferredVisibleTiledFocusToken(in: workspaceId), fixture.token(3))

        _ = fixture.manager.rememberFocus(fixture.token(3), in: workspaceId)
        XCTAssertEqual(fixture.manager.resolveWorkspaceFocusToken(in: workspaceId), fixture.token(3))
    }

    private func verifyGatherFinderWindowsResolvesVisibleSourceTab() async throws {
        let monitor = NiriGatherFixture.monitor(displayId: 9161)
        let fixture = try NiriGatherFixture(
            prefix: "GatherFinderVisibleSourceTab",
            monitors: [monitor],
            workspaces: [
                .init(name: "1", layoutType: .niri),
                .init(name: "2", layoutType: .niri)
            ]
        )
        defer { fixture.controller.layoutRefreshController.resetState() }

        let wsDest = fixture.workspace("1")
        let wsSource = fixture.workspace("2")
        XCTAssertTrue(fixture.manager.setActiveWorkspace(wsDest, on: monitor.id))
        fixture.add([1], to: wsDest)
        fixture.add([3, 4, 5], to: wsSource)
        fixture.stack(4, onto: 3, in: wsSource)
        registerApp(fixture.controller, token: fixture.token(5), name: "Finder", bundleId: WMController.finderBundleID)
        fixture.manager.withEngineMutationScope(in: wsSource) {
            let cols = fixture.engine.columns(in: wsSource)
            guard cols.count == 2 else { return XCTFail("Expected 2 columns on source") }
            cols[0].displayMode = .tabbed
            cols[0].setActiveTileIdx(1)
            fixture.engine.updateTabbedColumnVisibility(column: cols[0])
        }
        fixture.select(5, in: wsSource)
        _ = fixture.manager.rememberFocus(fixture.token(5), in: wsSource)
        fixture.select(1, in: wsDest)
        _ = fixture.manager.setManagedFocus(fixture.token(1), in: wsDest, onMonitor: monitor.id)

        XCTAssertEqual(
            fixture.controller.commandHandler.performCommand(.windowQuickAction(.gatherFinderWindows)),
            .executed
        )

        XCTAssertEqual(fixture.layout(wsSource), [[3, 4]])
        let sourceCol = try XCTUnwrap(fixture.engine.columns(in: wsSource).first)
        XCTAssertEqual(sourceCol.activeTileIdx, 1)
        let expectedNode4 = fixture.node(4, in: wsSource)?.id
        XCTAssertNotNil(expectedNode4)
        XCTAssertEqual(fixture.manager.niriViewportState(for: wsSource).selectedNodeId, expectedNode4)
        XCTAssertEqual(fixture.manager.focusSessionSnapshot.lastTiledFocusedByWorkspace[wsSource], fixture.token(4))
        XCTAssertNil(fixture.manager.focusSessionSnapshot.lastFloatingFocusedByWorkspace[wsSource])

        await WindowAdmissionTestSupport.drainLayoutRefreshes(fixture.controller)
        XCTAssertEqual(fixture.manager.niriViewportState(for: wsSource).selectedNodeId, expectedNode4)
        XCTAssertEqual(fixture.manager.focusSessionSnapshot.lastTiledFocusedByWorkspace[wsSource], fixture.token(4))
        XCTAssertNil(fixture.manager.focusSessionSnapshot.lastFloatingFocusedByWorkspace[wsSource])

        fixture.focusRecorder.operations.removeAll()
        XCTAssertTrue(fixture.controller.workspaceNavigationHandler.switchWorkspace(rawWorkspaceID: "2"))
        await WindowAdmissionTestSupport.drainLayoutRefreshes(fixture.controller)
        XCTAssertTrue(fixture.focusRecorder.operations.contains("focusSpecificWindow \(fixture.token(4).windowId)"))
        XCTAssertFalse(fixture.focusRecorder.operations.contains("focusSpecificWindow \(fixture.token(3).windowId)"))
    }

    private func verifyGatherFinderWindowsActiveTabFromSingleTabbedColumnFocusesRemainingTab() async throws {
        let monitor = NiriGatherFixture.monitor(displayId: 9162)
        let fixture = try NiriGatherFixture(
            prefix: "GatherFinderSingleTabbedActive",
            monitors: [monitor],
            workspaces: [
                .init(name: "1", layoutType: .niri),
                .init(name: "2", layoutType: .niri)
            ]
        )
        defer { fixture.controller.layoutRefreshController.resetState() }

        let wsDest = fixture.workspace("1")
        let wsSource = fixture.workspace("2")
        XCTAssertTrue(fixture.manager.setActiveWorkspace(wsDest, on: monitor.id))
        fixture.add([1], to: wsDest)
        fixture.add([3, 4], to: wsSource)
        fixture.stack(4, onto: 3, in: wsSource)
        registerApp(fixture.controller, token: fixture.token(4), name: "Finder", bundleId: WMController.finderBundleID)
        fixture.manager.withEngineMutationScope(in: wsSource) {
            guard let sourceCol = fixture.engine.columns(in: wsSource).first else {
                return XCTFail("Expected 1 column on source")
            }
            sourceCol.displayMode = .tabbed
            sourceCol.setActiveTileIdx(1)
            fixture.engine.updateTabbedColumnVisibility(column: sourceCol)
        }
        fixture.select(4, in: wsSource)
        _ = fixture.manager.rememberFocus(fixture.token(4), in: wsSource)
        fixture.manager.setHiddenState(
            HiddenState(proportionalPosition: .zero, referenceMonitorId: monitor.id, reason: .layoutTransient(.right)),
            for: fixture.token(3)
        )
        fixture.manager.setHiddenState(
            HiddenState(proportionalPosition: .zero, referenceMonitorId: monitor.id, reason: .workspaceInactive),
            for: fixture.token(4)
        )
        fixture.select(1, in: wsDest)
        _ = fixture.manager.setManagedFocus(fixture.token(1), in: wsDest, onMonitor: monitor.id)

        XCTAssertEqual(
            fixture.controller.commandHandler.performCommand(.windowQuickAction(.gatherFinderWindows)),
            .executed
        )

        XCTAssertEqual(fixture.layout(wsSource), [[3]])
        let expectedNode3 = fixture.node(3, in: wsSource)?.id
        XCTAssertNotNil(expectedNode3)
        XCTAssertEqual(fixture.manager.niriViewportState(for: wsSource).selectedNodeId, expectedNode3)
        XCTAssertEqual(fixture.manager.focusSessionSnapshot.lastTiledFocusedByWorkspace[wsSource], fixture.token(3))
        XCTAssertEqual(
            fixture.manager.entry(for: fixture.token(3))?.hiddenState?.reason,
            .workspaceInactive
        )

        fixture.focusRecorder.operations.removeAll()
        XCTAssertTrue(fixture.controller.workspaceNavigationHandler.switchWorkspace(rawWorkspaceID: "2"))
        await WindowAdmissionTestSupport.drainLayoutRefreshes(fixture.controller)
        XCTAssertTrue(fixture.focusRecorder.operations.contains("focusSpecificWindow \(fixture.token(3).windowId)"))
    }

    private func verifyGatherFinderWindowsWithFloatingPrimaryResolvesVisibleTiledFallback() async throws {
        let monitor = NiriGatherFixture.monitor(displayId: 9163)
        let fixture = try NiriGatherFixture(
            prefix: "GatherFinderFloatingPrimarySourceTab",
            monitors: [monitor],
            workspaces: [
                .init(name: "1", layoutType: .niri),
                .init(name: "2", layoutType: .niri)
            ]
        )
        defer { fixture.controller.layoutRefreshController.resetState() }

        let wsDest = fixture.workspace("1")
        let wsSource = fixture.workspace("2")
        XCTAssertTrue(fixture.manager.setActiveWorkspace(wsDest, on: monitor.id))
        fixture.add([1], to: wsDest)
        fixture.add([3, 4, 5], to: wsSource)
        fixture.stack(4, onto: 3, in: wsSource)
        registerApp(fixture.controller, token: fixture.token(5), name: "Finder", bundleId: WMController.finderBundleID)
        fixture.manager.withEngineMutationScope(in: wsSource) {
            let cols = fixture.engine.columns(in: wsSource)
            guard cols.count == 2 else { return XCTFail("Expected 2 columns on source") }
            cols[0].displayMode = .tabbed
            cols[0].setActiveTileIdx(1)
            fixture.engine.updateTabbedColumnVisibility(column: cols[0])
        }
        let floatSource = WindowToken(pid: 73_951, windowId: 73_951)
        _ = fixture.manager.addWindow(
            WindowAdmissionTestSupport.axRef(for: floatSource),
            pid: floatSource.pid,
            windowId: floatSource.windowId,
            to: wsSource,
            mode: .floating
        )
        fixture.select(5, in: wsSource)
        _ = fixture.manager.rememberFocus(fixture.token(5), in: wsSource)
        _ = fixture.manager.rememberFocus(floatSource, in: wsSource)
        XCTAssertEqual(fixture.manager.focusSessionSnapshot.lastFocusedByWorkspace[wsSource], floatSource)
        XCTAssertEqual(fixture.manager.focusSessionSnapshot.lastTiledFocusedByWorkspace[wsSource], fixture.token(5))
        XCTAssertEqual(fixture.manager.focusSessionSnapshot.lastFloatingFocusedByWorkspace[wsSource], floatSource)

        fixture.select(1, in: wsDest)
        _ = fixture.manager.setManagedFocus(fixture.token(1), in: wsDest, onMonitor: monitor.id)

        XCTAssertEqual(
            fixture.controller.commandHandler.performCommand(.windowQuickAction(.gatherFinderWindows)),
            .executed
        )

        XCTAssertEqual(fixture.layout(wsSource), [[3, 4]])
        let expectedNode4 = fixture.node(4, in: wsSource)?.id
        XCTAssertNotNil(expectedNode4)
        XCTAssertEqual(fixture.manager.niriViewportState(for: wsSource).selectedNodeId, expectedNode4)
        XCTAssertEqual(fixture.manager.focusSessionSnapshot.lastFocusedByWorkspace[wsSource], floatSource)
        XCTAssertEqual(fixture.manager.focusSessionSnapshot.lastTiledFocusedByWorkspace[wsSource], fixture.token(4))
        XCTAssertEqual(fixture.manager.focusSessionSnapshot.lastFloatingFocusedByWorkspace[wsSource], floatSource)

        await WindowAdmissionTestSupport.drainLayoutRefreshes(fixture.controller)
        XCTAssertEqual(fixture.manager.niriViewportState(for: wsSource).selectedNodeId, expectedNode4)
        XCTAssertEqual(fixture.manager.focusSessionSnapshot.lastFocusedByWorkspace[wsSource], floatSource)
        XCTAssertEqual(fixture.manager.focusSessionSnapshot.lastTiledFocusedByWorkspace[wsSource], fixture.token(4))
        XCTAssertEqual(fixture.manager.focusSessionSnapshot.lastFloatingFocusedByWorkspace[wsSource], floatSource)

        fixture.focusRecorder.operations.removeAll()
        XCTAssertTrue(fixture.controller.workspaceNavigationHandler.switchWorkspace(rawWorkspaceID: "2"))
        await WindowAdmissionTestSupport.drainLayoutRefreshes(fixture.controller)
        XCTAssertTrue(fixture.focusRecorder.operations.contains("focusSpecificWindow \(floatSource.windowId)"))
        XCTAssertFalse(fixture.focusRecorder.operations.contains("focusSpecificWindow \(fixture.token(3).windowId)"))
        XCTAssertFalse(fixture.focusRecorder.operations.contains("focusSpecificWindow \(fixture.token(4).windowId)"))
    }

    private func verifyGatherFinderWindowsKeepsVisibleDestinationTabWhenDurableActiveTabMinimized() async throws {
        let monitor = NiriGatherFixture.monitor(displayId: 9164)
        let fixture = try NiriGatherFixture(
            prefix: "GatherFinderMinimizedDurableTabs",
            monitors: [monitor],
            workspaces: [
                .init(name: "1", layoutType: .niri),
                .init(name: "2", layoutType: .niri)
            ]
        )
        defer { fixture.controller.layoutRefreshController.resetState() }

        let wsDest = fixture.workspace("1")
        let wsSource = fixture.workspace("2")
        XCTAssertTrue(fixture.manager.setActiveWorkspace(wsDest, on: monitor.id))
        fixture.add([1, 2], to: wsDest)
        fixture.stack(2, onto: 1, in: wsDest)
        fixture.manager.withEngineMutationScope(in: wsDest) {
            guard let destCol = fixture.engine.columns(in: wsDest).first else {
                return XCTFail("Expected 1 column on destination")
            }
            destCol.displayMode = .tabbed
            destCol.setActiveTileIdx(1)
            fixture.engine.updateTabbedColumnVisibility(column: destCol)
        }
        XCTAssertTrue(fixture.manager.setWindowMinimized(true, token: fixture.token(2)))
        fixture.select(1, in: wsDest)
        _ = fixture.manager.setManagedFocus(fixture.token(1), in: wsDest, onMonitor: monitor.id)

        fixture.add([10, 11, 3], to: wsSource)
        fixture.stack(11, onto: 10, in: wsSource)
        registerApp(fixture.controller, token: fixture.token(3), name: "Finder", bundleId: WMController.finderBundleID)
        fixture.manager.withEngineMutationScope(in: wsSource) {
            let cols = fixture.engine.columns(in: wsSource)
            guard cols.count == 2 else { return XCTFail("Expected 2 columns on source") }
            cols[0].displayMode = .tabbed
            cols[0].setActiveTileIdx(1)
            fixture.engine.updateTabbedColumnVisibility(column: cols[0])
        }
        XCTAssertTrue(fixture.manager.setWindowMinimized(true, token: fixture.token(11)))
        fixture.select(3, in: wsSource)
        _ = fixture.manager.rememberFocus(fixture.token(3), in: wsSource)

        XCTAssertEqual(
            fixture.controller.commandHandler.performCommand(.windowQuickAction(.gatherFinderWindows)),
            .executed
        )

        let expectedNode1 = fixture.node(1, in: wsDest)?.id
        let expectedNode10 = fixture.node(10, in: wsSource)?.id
        XCTAssertNotNil(expectedNode1)
        XCTAssertNotNil(expectedNode10)

        XCTAssertEqual(fixture.layout(wsDest), [[1, 2], [3]])
        XCTAssertEqual(fixture.manager.niriViewportState(for: wsDest).selectedNodeId, expectedNode1)
        XCTAssertEqual(fixture.handler.focusedToken(in: wsDest), fixture.token(1))
        XCTAssertEqual(fixture.manager.focusSessionSnapshot.lastFocusedByWorkspace[wsDest], fixture.token(1))
        XCTAssertEqual(fixture.manager.focusSessionSnapshot.lastTiledFocusedByWorkspace[wsDest], fixture.token(1))
        XCTAssertEqual(fixture.layout(wsSource), [[10, 11]])
        XCTAssertEqual(fixture.manager.niriViewportState(for: wsSource).selectedNodeId, expectedNode10)
        XCTAssertEqual(fixture.handler.focusedToken(in: wsSource), fixture.token(10))
        XCTAssertEqual(fixture.manager.focusSessionSnapshot.lastTiledFocusedByWorkspace[wsSource], fixture.token(10))

        await WindowAdmissionTestSupport.drainLayoutRefreshes(fixture.controller)
        XCTAssertEqual(fixture.manager.niriViewportState(for: wsDest).selectedNodeId, expectedNode1)
        XCTAssertEqual(fixture.handler.focusedToken(in: wsDest), fixture.token(1))
        XCTAssertEqual(fixture.manager.focusSessionSnapshot.lastFocusedByWorkspace[wsDest], fixture.token(1))
        XCTAssertEqual(fixture.manager.focusSessionSnapshot.lastTiledFocusedByWorkspace[wsDest], fixture.token(1))
        XCTAssertEqual(fixture.manager.niriViewportState(for: wsSource).selectedNodeId, expectedNode10)
        XCTAssertEqual(fixture.handler.focusedToken(in: wsSource), fixture.token(10))
        XCTAssertEqual(fixture.manager.focusSessionSnapshot.lastTiledFocusedByWorkspace[wsSource], fixture.token(10))
    }

    private func verifyGatherPlanAndPublicationSkipFullyMinimizedSourceColumn() async throws {
        try await verifyGatherPlanAndPublicationWithVisibleNeighborColumn()
        try await verifyGatherPlanAndPublicationWhenOnlyMinimizedTabRemains()
    }

    private func verifyGatherPlanAndPublicationWithVisibleNeighborColumn() async throws {
        let monitor = NiriGatherFixture.monitor(displayId: 9165)
        let fixture = try NiriGatherFixture(
            prefix: "GatherSkipMinimizedColNeighbor",
            monitors: [monitor],
            workspaces: [
                .init(name: "1", layoutType: .niri),
                .init(name: "2", layoutType: .niri)
            ]
        )
        defer { fixture.controller.layoutRefreshController.resetState() }

        let wsDest = fixture.workspace("1")
        let wsSource = fixture.workspace("2")
        XCTAssertTrue(fixture.manager.setActiveWorkspace(wsDest, on: monitor.id))
        fixture.add([1], to: wsDest)
        fixture.select(1, in: wsDest)
        _ = fixture.manager.setManagedFocus(fixture.token(1), in: wsDest, onMonitor: monitor.id)

        fixture.add([2, 3, 4], to: wsSource)
        fixture.stack(3, onto: 2, in: wsSource)
        registerApp(fixture.controller, token: fixture.token(2), name: "Finder", bundleId: WMController.finderBundleID)
        fixture.manager.withEngineMutationScope(in: wsSource) {
            let cols = fixture.engine.columns(in: wsSource)
            guard cols.count == 2 else { return XCTFail("Expected 2 columns on source") }
            cols[0].displayMode = .tabbed
            cols[0].setActiveTileIdx(0)
            fixture.engine.updateTabbedColumnVisibility(column: cols[0])
        }
        XCTAssertTrue(fixture.manager.setWindowMinimized(true, token: fixture.token(3)))
        fixture.select(2, in: wsSource)
        _ = fixture.manager.rememberFocus(fixture.token(2), in: wsSource)

        let expectedNode4 = fixture.node(4, in: wsSource)?.id
        XCTAssertNotNil(expectedNode4)
        let planning = fixture.manager.planNiriGather(fixture.request([2], into: wsDest, nativeFocus: 1))
        guard case let .ready(plan) = planning else {
            return XCTFail("Expected ready gather plan, got \(planning)")
        }
        XCTAssertEqual(plan.selection(in: wsSource), expectedNode4)

        var observedSelections: [NodeId?] = []
        let previousObserver = fixture.manager.onRuntimeInvalidation
        defer { fixture.manager.onRuntimeInvalidation = previousObserver }
        fixture.manager.onRuntimeInvalidation = { workspaceId, domains, scope in
            observedSelections.append(fixture.manager.niriViewportState(for: wsSource).selectedNodeId)
            previousObserver?(workspaceId, domains, scope)
        }

        XCTAssertEqual(
            fixture.controller.commandHandler.performCommand(.windowQuickAction(.gatherFinderWindows)),
            .executed
        )
        fixture.manager.onRuntimeInvalidation = previousObserver

        XCTAssertFalse(observedSelections.isEmpty)
        XCTAssertTrue(observedSelections.allSatisfy { $0 == expectedNode4 })
        XCTAssertEqual(fixture.layout(wsSource), [[3], [4]])
        XCTAssertEqual(fixture.manager.niriViewportState(for: wsSource).selectedNodeId, expectedNode4)
        XCTAssertEqual(fixture.handler.focusedToken(in: wsSource), fixture.token(4))
        XCTAssertEqual(fixture.manager.focusSessionSnapshot.lastTiledFocusedByWorkspace[wsSource], fixture.token(4))

        await WindowAdmissionTestSupport.drainLayoutRefreshes(fixture.controller)
        XCTAssertEqual(fixture.manager.niriViewportState(for: wsSource).selectedNodeId, expectedNode4)
        XCTAssertEqual(fixture.handler.focusedToken(in: wsSource), fixture.token(4))
        XCTAssertEqual(fixture.manager.focusSessionSnapshot.lastTiledFocusedByWorkspace[wsSource], fixture.token(4))
    }

    private func verifyGatherPlanAndPublicationWhenOnlyMinimizedTabRemains() async throws {
        let monitor = NiriGatherFixture.monitor(displayId: 9166)
        let fixture = try NiriGatherFixture(
            prefix: "GatherAllMinimizedSource",
            monitors: [monitor],
            workspaces: [
                .init(name: "1", layoutType: .niri),
                .init(name: "2", layoutType: .niri)
            ]
        )
        defer { fixture.controller.layoutRefreshController.resetState() }

        let wsDest = fixture.workspace("1")
        let wsSource = fixture.workspace("2")
        XCTAssertTrue(fixture.manager.setActiveWorkspace(wsDest, on: monitor.id))
        fixture.add([1], to: wsDest)
        fixture.select(1, in: wsDest)
        _ = fixture.manager.setManagedFocus(fixture.token(1), in: wsDest, onMonitor: monitor.id)

        fixture.add([2, 3], to: wsSource)
        fixture.stack(3, onto: 2, in: wsSource)
        registerApp(fixture.controller, token: fixture.token(2), name: "Finder", bundleId: WMController.finderBundleID)
        fixture.manager.withEngineMutationScope(in: wsSource) {
            guard let sourceCol = fixture.engine.columns(in: wsSource).first else {
                return XCTFail("Expected 1 column on source")
            }
            sourceCol.displayMode = .tabbed
            sourceCol.setActiveTileIdx(0)
            fixture.engine.updateTabbedColumnVisibility(column: sourceCol)
        }
        XCTAssertTrue(fixture.manager.setWindowMinimized(true, token: fixture.token(3)))
        fixture.select(2, in: wsSource)
        _ = fixture.manager.rememberFocus(fixture.token(2), in: wsSource)

        let planning = fixture.manager.planNiriGather(fixture.request([2], into: wsDest, nativeFocus: 1))
        guard case let .ready(plan) = planning else {
            return XCTFail("Expected ready gather plan, got \(planning)")
        }
        XCTAssertNil(plan.selection(in: wsSource))

        var observedSelections: [NodeId?] = []
        let previousObserver = fixture.manager.onRuntimeInvalidation
        defer { fixture.manager.onRuntimeInvalidation = previousObserver }
        fixture.manager.onRuntimeInvalidation = { workspaceId, domains, scope in
            observedSelections.append(fixture.manager.niriViewportState(for: wsSource).selectedNodeId)
            previousObserver?(workspaceId, domains, scope)
        }

        XCTAssertEqual(
            fixture.controller.commandHandler.performCommand(.windowQuickAction(.gatherFinderWindows)),
            .executed
        )
        fixture.manager.onRuntimeInvalidation = previousObserver

        XCTAssertFalse(observedSelections.isEmpty)
        XCTAssertTrue(observedSelections.allSatisfy { $0 == nil })
        XCTAssertEqual(fixture.layout(wsSource), [[3]])
        XCTAssertNil(fixture.manager.niriViewportState(for: wsSource).selectedNodeId)
        XCTAssertNil(fixture.handler.focusedToken(in: wsSource))
        XCTAssertNil(fixture.manager.focusSessionSnapshot.lastTiledFocusedByWorkspace[wsSource])

        await WindowAdmissionTestSupport.drainLayoutRefreshes(fixture.controller)
        XCTAssertNil(fixture.manager.niriViewportState(for: wsSource).selectedNodeId)
        XCTAssertNil(fixture.handler.focusedToken(in: wsSource))
        XCTAssertNil(fixture.manager.focusSessionSnapshot.lastTiledFocusedByWorkspace[wsSource])
    }

    private func verifyCrossWorkspaceSummonJoinFittedSizing(
        orientation: Monitor.Orientation,
        displayId: UInt32
    ) throws {
        let (fixture, monitor) = try makeFittedSizingFixture(
            prefix: "FittedColumnSummonJoin-\(orientation)",
            displayId: displayId,
            orientation: orientation,
            visibleCount: 3
        )
        defer { fixture.controller.layoutRefreshController.resetState() }

        let ws1 = fixture.workspace("1")
        let ws2 = fixture.workspace("2")
        XCTAssertTrue(fixture.manager.setActiveWorkspace(ws1, on: monitor.id))
        fixture.add([1, 2], to: ws1)
        fixture.add([4, 3], to: ws2)
        fixture.select(1, in: ws1)
        _ = fixture.manager.setManagedFocus(fixture.token(1), in: ws1, onMonitor: monitor.id)

        runFittedLayout(fixture, monitor: monitor, orientation: orientation, in: ws1)
        runFittedLayout(fixture, monitor: monitor, orientation: orientation, in: ws2)

        try applyManualPrimarySpan(
            700,
            columnIndex: 0,
            fixture: fixture,
            monitor: monitor,
            orientation: orientation,
            in: ws1
        )
        try applyManualPrimarySpan(
            700,
            columnIndex: 0,
            fixture: fixture,
            monitor: monitor,
            orientation: orientation,
            in: ws2
        )

        let expectedPeerFit = try XCTUnwrap(
            columnFitSpan(fixture.engine.columns(in: ws1)[1], orientation: orientation)
        )
        XCTAssertEqual(expectedPeerFit, 600, accuracy: 0.5)
        try assertFittedColumns(
            fixture, workspaceId: ws1, orientation: orientation, count: 2, col0Fixed: 700,
            peerFits: [1: expectedPeerFit]
        )
        try assertFittedColumns(
            fixture, workspaceId: ws2, orientation: orientation, count: 2, col0Fixed: 700,
            peerFits: [1: expectedPeerFit]
        )

        let handle3 = try XCTUnwrap(fixture.manager.handle(for: fixture.token(3)))
        fixture.controller.windowActionHandler.joinTargetIntoSideColumnOverride = { _, _ in false }
        XCTAssertEqual(
            fixture.controller.windowActionHandler.summonAndJoinSideColumnOutcome(
                handle: handle3, side: .right, anchorToken: fixture.token(1), anchorWorkspaceId: ws1
            ),
            .actionFailed
        )
        fixture.controller.windowActionHandler.joinTargetIntoSideColumnOverride = nil

        runFittedLayout(fixture, monitor: monitor, orientation: orientation, in: ws1)
        runFittedLayout(fixture, monitor: monitor, orientation: orientation, in: ws2)
        XCTAssertEqual(fixture.layout(ws1), [[1], [2]])
        XCTAssertEqual(fixture.layout(ws2), [[4], [3]])
        try assertFittedColumns(
            fixture, workspaceId: ws1, orientation: orientation, count: 2, col0Fixed: 700,
            peerFits: [1: expectedPeerFit]
        )
        try assertFittedColumns(
            fixture, workspaceId: ws2, orientation: orientation, count: 2, col0Fixed: 700,
            peerFits: [1: expectedPeerFit]
        )

        XCTAssertEqual(
            fixture.controller.windowActionHandler.summonAndJoinSideColumnOutcome(
                handle: handle3, side: .right, anchorToken: fixture.token(1), anchorWorkspaceId: ws1
            ),
            .summoned
        )
        XCTAssertEqual(fixture.layout(ws1), [[1], [2, 3]])
        runFittedLayout(fixture, monitor: monitor, orientation: orientation, in: ws1)
        try assertFittedColumns(
            fixture, workspaceId: ws1, orientation: orientation, count: 2, col0Fixed: 700,
            peerFits: [1: expectedPeerFit]
        )
    }

    private func verifyDestinationUndoRestoresOrPreservesSourceFittedSizing(
        orientation: Monitor.Orientation,
        displayId: UInt32
    ) throws {
        let (fixture, monitor) = try makeFittedSizingFixture(
            prefix: "FittedSourceUndo-\(orientation)",
            displayId: displayId,
            orientation: orientation,
            visibleCount: 4
        )
        defer { fixture.controller.layoutRefreshController.resetState() }

        let ws1 = fixture.workspace("1")
        let ws2 = fixture.workspace("2")
        XCTAssertTrue(fixture.manager.setActiveWorkspace(ws1, on: monitor.id))
        fixture.add([1, 2], to: ws1)
        fixture.add([4, 5, 3], to: ws2)
        fixture.select(1, in: ws1)
        _ = fixture.manager.setManagedFocus(fixture.token(1), in: ws1, onMonitor: monitor.id)

        runFittedLayout(fixture, monitor: monitor, orientation: orientation, in: ws1)
        runFittedLayout(fixture, monitor: monitor, orientation: orientation, in: ws2)
        try applyManualPrimarySpan(
            300,
            columnIndex: 0,
            fixture: fixture,
            monitor: monitor,
            orientation: orientation,
            in: ws2
        )

        let ws2ColsBefore = fixture.engine.columns(in: ws2)
        let savedPeerFit1 = try XCTUnwrap(columnFitSpan(ws2ColsBefore[1], orientation: orientation))
        let savedPeerFit2 = try XCTUnwrap(columnFitSpan(ws2ColsBefore[2], orientation: orientation))
        XCTAssertEqual(savedPeerFit1, 400, accuracy: 0.5)
        XCTAssertEqual(savedPeerFit2, 400, accuracy: 0.5)

        let handle3 = try XCTUnwrap(fixture.manager.handle(for: fixture.token(3)))
        XCTAssertEqual(
            fixture.controller.windowActionHandler.summonAndJoinSideColumnOutcome(
                handle: handle3, side: .right, anchorToken: fixture.token(1), anchorWorkspaceId: ws1
            ),
            .summoned
        )
        runFittedLayout(fixture, monitor: monitor, orientation: orientation, in: ws2)

        let clearedSnap = try XCTUnwrap(fixture.engine.layoutSnapshot(in: ws2, focused: nil))
        XCTAssertNil(axisManualCount(clearedSnap, orientation: orientation))
        let relayoutPeerFit = try XCTUnwrap(columnFitSpan(fixture.engine.columns(in: ws2)[1], orientation: orientation))
        XCTAssertEqual(relayoutPeerFit, 600, accuracy: 0.5)

        XCTAssertTrue(fixture.handler.stepLayoutHistory(.undo, in: ws1))
        runFittedLayout(fixture, monitor: monitor, orientation: orientation, in: ws2)
        XCTAssertEqual(fixture.layout(ws2), [[4], [5], [3]])
        try assertFittedColumns(
            fixture,
            workspaceId: ws2,
            orientation: orientation,
            count: 3,
            col0Fixed: 300,
            peerFits: [1: savedPeerFit1, 2: savedPeerFit2]
        )

        XCTAssertEqual(
            fixture.controller.windowActionHandler.summonAndJoinSideColumnOutcome(
                handle: handle3, side: .right, anchorToken: fixture.token(1), anchorWorkspaceId: ws1
            ),
            .summoned
        )
        runFittedLayout(fixture, monitor: monitor, orientation: orientation, in: ws2)
        try applyManualPrimarySpan(
            680,
            columnIndex: 1,
            fixture: fixture,
            monitor: monitor,
            orientation: orientation,
            in: ws2
        )

        XCTAssertTrue(fixture.handler.stepLayoutHistory(.undo, in: ws1))
        runFittedLayout(fixture, monitor: monitor, orientation: orientation, in: ws2)
        XCTAssertEqual(fixture.layout(ws2), [[4], [5], [3]])
        let intentionalCols = fixture.engine.columns(in: ws2)
        XCTAssertEqual(columnSpec(intentionalCols[1], orientation: orientation), .fixed(680))
        let intentionalSnap = try XCTUnwrap(fixture.engine.layoutSnapshot(in: ws2, focused: nil))
        XCTAssertNotEqual(axisManualCount(intentionalSnap, orientation: orientation), 3)
    }

    private func makeFittedSizingFixture(
        prefix: String,
        displayId: UInt32,
        orientation: Monitor.Orientation,
        visibleCount: Int,
        extraWorkspaceNames: [String] = []
    ) throws -> (NiriGatherFixture, Monitor) {
        let width: CGFloat = orientation == .horizontal ? 1_200 : 800
        let height: CGFloat = orientation == .horizontal ? 800 : 1_200
        let monitor = NiriGatherFixture.monitor(displayId: displayId, width: width, height: height)
        let fixture = try NiriGatherFixture(
            prefix: prefix,
            monitors: [monitor],
            workspaces: [
                .init(name: "1", layoutType: .niri),
                .init(name: "2", layoutType: .niri)
            ] + extraWorkspaceNames.map { .init(name: $0, layoutType: .niri) }
        )
        let controller = fixture.controller
        controller.motionPolicy.animationsEnabled = false
        controller.settings.monitors.updateOrientationSettings(
            MonitorOrientationSettings(
                monitorName: monitor.name,
                monitorDisplayId: monitor.displayId,
                orientation: orientation
            ),
            for: monitor
        )
        controller.syncMonitorsToNiriEngine()
        controller.settings.niri.visibleContainerCount = visibleCount
        controller.settings.niri.fitToVisibleContainerCount = true
        controller.settings.niri.defaultContainerPrimarySpan = nil
        controller.updateNiriConfig(visibleContainerCount: visibleCount, defaultContainerPrimarySpan: .some(nil))
        controller.applyNiriStripPolicies()
        return (fixture, monitor)
    }

    private func runFittedLayout(
        _ fixture: NiriGatherFixture,
        monitor: Monitor,
        orientation: Monitor.Orientation,
        in workspaceId: WorkspaceDescriptor.ID
    ) {
        let viewport = fixture.manager.niriViewportState(for: workspaceId)
        fixture.manager.withEngineMutationScope(in: workspaceId) {
            _ = fixture.engine.calculateLayout(
                state: viewport,
                workspaceId: workspaceId,
                monitorFrame: monitor.visibleFrame,
                gaps: (0, 0),
                orientation: orientation
            )
        }
    }

    private func applyManualPrimarySpan(
        _ span: CGFloat,
        columnIndex: Int,
        fixture: NiriGatherFixture,
        monitor: Monitor,
        orientation: Monitor.Orientation,
        in workspaceId: WorkspaceDescriptor.ID
    ) throws {
        fixture.manager.withEngineMutationScope(in: workspaceId) {
            let cols = fixture.engine.columns(in: workspaceId)
            guard cols.indices.contains(columnIndex) else {
                return XCTFail("Missing column \(columnIndex)")
            }
            let column = cols[columnIndex]
            fixture.engine.beginManualPrimarySpanResize(column, in: workspaceId, orientation: orientation)
            if orientation == .horizontal {
                column.width = .fixed(span)
                column.cachedWidth = span
            } else {
                column.height = .fixed(span)
                column.cachedHeight = span
            }
        }
        runFittedLayout(fixture, monitor: monitor, orientation: orientation, in: workspaceId)
    }

    private func assertFittedColumns(
        _ fixture: NiriGatherFixture,
        workspaceId: WorkspaceDescriptor.ID,
        orientation: Monitor.Orientation,
        count: Int,
        col0Fixed: CGFloat,
        peerFits: [Int: CGFloat]
    ) throws {
        let snap = try XCTUnwrap(fixture.engine.layoutSnapshot(in: workspaceId, focused: nil))
        XCTAssertEqual(axisManualCount(snap, orientation: orientation), count)
        let cols = fixture.engine.columns(in: workspaceId)
        XCTAssertEqual(columnSpec(cols[0], orientation: orientation), .fixed(col0Fixed))
        XCTAssertNil(columnFitSpan(cols[0], orientation: orientation))
        for (index, expectedFit) in peerFits {
            let actualFit = try XCTUnwrap(columnFitSpan(cols[index], orientation: orientation))
            XCTAssertEqual(actualFit, expectedFit, accuracy: 0.5)
        }
    }

    private func axisManualCount(
        _ snapshot: NiriLayoutSnapshot,
        orientation: Monitor.Orientation
    ) -> Int? {
        orientation == .horizontal ? snapshot.manualWidthColumnCount : snapshot.manualHeightColumnCount
    }

    private func columnSpec(_ column: NiriContainer, orientation: Monitor.Orientation) -> ProportionalSize {
        orientation == .horizontal ? column.width : column.height
    }

    private func columnFitSpan(_ column: NiriContainer, orientation: Monitor.Orientation) -> CGFloat? {
        orientation == .horizontal ? column.fittedWidth : column.fittedHeight
    }

    func testGatherAppWindowsAutoTabsOverflowingChromeWindowsAndSupportsUndoRedo() async throws {
        let (fixture, ws1, ws2) = try seedChromeGatherFixture(displayId: 9171)
        defer { fixture.controller.layoutRefreshController.resetState() }

        fixture.select(2, in: ws1)
        _ = fixture.manager.setManagedFocus(fixture.token(2), in: ws1, onMonitor: fixture.monitors[0].id)
        await WindowAdmissionTestSupport.drainLayoutRefreshes(fixture.controller)

        fixture.controller.commandHandler.chooseAppForWindowQuickAction = { _, _, choices in
            choices.first { $0.bundleId == "com.google.Chrome" }
        }
        XCTAssertEqual(
            fixture.controller.commandHandler.performCommand(.windowQuickAction(.gatherAppWindows)),
            .executed
        )
        await WindowAdmissionTestSupport.drainLayoutRefreshes(fixture.controller)
        assertOverflowingChromeTabbedState(in: fixture, ws1: ws1, ws2: ws2, activeId: 2)
        XCTAssertEqual(
            fixture.controller.commandHandler.performCommand(.windowQuickAction(.gatherAppWindows)),
            .noChange
        )

        XCTAssertTrue(fixture.handler.stepLayoutHistory(.undo, in: ws1))
        XCTAssertEqual(fixture.layout(ws1), [[1], [2], [3], [5]])
        XCTAssertEqual(fixture.layout(ws2), [[4], [6]])
        XCTAssertTrue((fixture.engine.columns(in: ws1) + fixture.engine.columns(in: ws2)).allSatisfy {
            $0.displayMode == .normal
        })
        XCTAssertTrue([1, 2, 3].allSatisfy { fixture.node($0, in: ws1)?.isHiddenInTabbedMode == false })
        XCTAssertEqual(fixture.node(4, in: ws2)?.isHiddenInTabbedMode, false)

        XCTAssertTrue(fixture.handler.stepLayoutHistory(.redo, in: ws1))
        assertOverflowingChromeTabbedState(in: fixture, ws1: ws1, ws2: ws2, activeId: 2)
    }

    func testGatherAppWindowsKeepsNormalColumnWhenWindowsFitVertically() async throws {
        let monitor = NiriGatherFixture.monitor(displayId: 9172, width: 1_200, height: 800)
        let fixture = try NiriGatherFixture(
            prefix: "GatherAppFit",
            monitors: [monitor],
            workspaces: [.init(name: "1", layoutType: .niri), .init(name: "2", layoutType: .niri)]
        )
        defer { fixture.controller.layoutRefreshController.resetState() }

        let ws1 = fixture.workspace("1")
        let ws2 = fixture.workspace("2")
        XCTAssertTrue(fixture.manager.setActiveWorkspace(ws1, on: monitor.id))
        addCachedAppWindows(
            [1],
            to: ws1,
            minHeight: 300,
            name: "Google Chrome",
            bundleId: "com.google.Chrome",
            in: fixture
        )
        addCachedAppWindows(
            [2],
            to: ws2,
            minHeight: 300,
            name: "Google Chrome",
            bundleId: "com.google.Chrome",
            in: fixture
        )
        fixture.select(1, in: ws1)
        await WindowAdmissionTestSupport.drainLayoutRefreshes(fixture.controller)

        XCTAssertEqual(fixture.controller.gatherAppWindows(bundleId: "com.google.Chrome"), .executed)
        await WindowAdmissionTestSupport.drainLayoutRefreshes(fixture.controller)
        XCTAssertEqual(fixture.layout(ws1), [[1, 2]])
        XCTAssertEqual(fixture.engine.columns(in: ws1).first?.displayMode, .normal)
        XCTAssertEqual(fixture.node(1, in: ws1)?.isHiddenInTabbedMode, false)
        XCTAssertEqual(fixture.node(2, in: ws1)?.isHiddenInTabbedMode, false)
    }

    private func seedChromeGatherFixture(
        displayId: UInt32
    ) throws -> (NiriGatherFixture, WorkspaceDescriptor.ID, WorkspaceDescriptor.ID) {
        let monitor = NiriGatherFixture.monitor(displayId: displayId, width: 1_200, height: 800)
        let fixture = try NiriGatherFixture(
            prefix: "GatherAppAutoTab",
            monitors: [monitor],
            workspaces: [.init(name: "1", layoutType: .niri), .init(name: "2", layoutType: .niri)]
        )
        let ws1 = fixture.workspace("1")
        let ws2 = fixture.workspace("2")
        XCTAssertTrue(fixture.manager.setActiveWorkspace(ws1, on: monitor.id))
        addCachedAppWindows(
            [1, 2, 3, 5],
            to: ws1,
            minHeight: 375,
            name: "Google Chrome",
            bundleId: "com.google.Chrome",
            in: fixture
        )
        addCachedAppWindows(
            [4],
            to: ws2,
            minHeight: 375,
            name: "Google Chrome",
            bundleId: "com.google.Chrome",
            in: fixture
        )
        addCachedAppWindows([6], to: ws2, minHeight: 100, name: "Notes", bundleId: "com.apple.Notes", in: fixture)
        fixture.manager.withEngineMutationScope(in: ws1) {
            fixture.node(5, in: ws1)?.sizingMode = .fullscreen
        }
        return (fixture, ws1, ws2)
    }

    private func addCachedAppWindows(
        _ ids: [Int],
        to workspaceId: WorkspaceDescriptor.ID,
        minHeight: CGFloat,
        name: String,
        bundleId: String,
        in fixture: NiriGatherFixture
    ) {
        fixture.add(ids, to: workspaceId, minHeight: minHeight)
        let constraints = WindowSizeConstraints(
            minSize: CGSize(width: 500, height: minHeight),
            maxSize: .zero,
            isFixed: false
        )
        for id in ids {
            fixture.manager.setCachedConstraints(constraints, for: fixture.token(id))
            registerApp(fixture.controller, token: fixture.token(id), name: name, bundleId: bundleId)
        }
    }

    private func assertOverflowingChromeTabbedState(
        in fixture: NiriGatherFixture,
        ws1: WorkspaceDescriptor.ID,
        ws2: WorkspaceDescriptor.ID,
        activeId: Int
    ) {
        XCTAssertEqual(fixture.layout(ws1), [[1, 2, 3, 4], [5]])
        XCTAssertEqual(fixture.layout(ws2), [[6]])
        XCTAssertEqual(fixture.engine.columns(in: ws1).first?.displayMode, .tabbed)
        XCTAssertEqual(fixture.engine.columns(in: ws1).first?.activeWindow?.token, fixture.token(activeId))
        XCTAssertEqual(fixture.node(activeId, in: ws1)?.isHiddenInTabbedMode, false)
        for id in [1, 3, 4] {
            XCTAssertEqual(fixture.node(id, in: ws1)?.isHiddenInTabbedMode, true)
        }
        XCTAssertEqual(fixture.node(5, in: ws1)?.isHiddenInTabbedMode, false)
    }

    private func registerApp(
        _ controller: WMController,
        token: WindowToken,
        name: String,
        bundleId: String
    ) {
        _ = controller.appInfoCache.info(for: token.pid) { _ in
            AppInfoCache.AppInfo(
                name: name,
                bundleId: bundleId,
                icon: nil,
                activationPolicy: .regular
            )
        }
    }

    private func waitUntil(condition: @MainActor () -> Bool) async {
        let deadline = ContinuousClock.now + .milliseconds(Int(failureBound * 1000))
        while !condition(), ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }
}
