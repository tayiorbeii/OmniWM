// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
@testable import OmniWM
import OmniWMIPC
import XCTest

@MainActor
final class WorkspaceAccordionCommandTests: XCTestCase {
    private struct Fixture {
        let controller: WMController
        let engine: NiriLayoutEngine
        let workspaceId: WorkspaceDescriptor.ID
        let monitor: Monitor
    }

    func testRelayoutSyncsWorkspaceAccordionFlagIntoEngine() throws {
        let fixture = try makeFixture(accordion: true)
        defer { fixture.controller.layoutRefreshController.resetState() }

        XCTAssertTrue(fixture.engine.isAccordion(in: fixture.workspaceId))

        fixture.controller.settings.workspaces.configurations = [
            WorkspaceConfiguration(name: "1", layoutType: .niri)
        ]
        relayout(fixture.controller, fixture.workspaceId)

        XCTAssertFalse(fixture.engine.isAccordion(in: fixture.workspaceId))
    }

    func testToggleAccordionTurnsOnOffAndOnAgain() throws {
        let fixture = try makeFixture()
        defer { fixture.controller.layoutRefreshController.resetState() }
        let handler = fixture.controller.commandHandler
        let settings = fixture.controller.settings.workspaces

        XCTAssertEqual(handler.performCommand(.workspace(.toggleAccordion)), .executed)
        XCTAssertTrue(settings.isAccordion(for: "1"))
        XCTAssertTrue(fixture.engine.isAccordion(in: fixture.workspaceId))

        XCTAssertEqual(handler.performCommand(.workspace(.toggleAccordion)), .executed)
        XCTAssertFalse(settings.isAccordion(for: "1"))
        XCTAssertFalse(fixture.engine.isAccordion(in: fixture.workspaceId))

        XCTAssertEqual(handler.performCommand(.workspace(.toggleAccordion)), .executed)
        XCTAssertTrue(settings.isAccordion(for: "1"))
        XCTAssertTrue(fixture.engine.isAccordion(in: fixture.workspaceId))
    }

    func testFocusRightMovesAccordionToNextColumn() throws {
        let fixture = try makeFixture(accordion: true)
        defer { fixture.controller.layoutRefreshController.resetState() }
        let manager = fixture.controller.workspaceManager
        let columns = fixture.engine.columns(in: fixture.workspaceId)
        let first = try XCTUnwrap(columns.first?.windowNodes.first)
        _ = manager.commitWorkspaceSelection(
            nodeId: first.id, focusedToken: first.token, in: fixture.workspaceId, onMonitor: fixture.monitor.id
        )
        manager.withNiriViewportState(for: fixture.workspaceId) { state in
            state.activeColumnIndex = 0
        }
        relayout(fixture.controller, fixture.workspaceId)

        XCTAssertEqual(fixture.controller.commandHandler.performCommand(.focus(.right)), .executed)
        relayout(fixture.controller, fixture.workspaceId)

        let state = manager.niriViewportState(for: fixture.workspaceId)
        XCTAssertEqual(state.selectedNodeId, columns[1].windowNodes.first?.id)
        XCTAssertEqual(state.activeColumnIndex, 1)
        XCTAssertEqual(fixture.engine.states[fixture.workspaceId]?.accordionActiveColumnId, columns[1].id)
    }

    func testFocusRightRaisesNewAccordionColumn() throws {
        final class Recorder {
            var raises = 0
        }
        let recorder = Recorder()
        let fixture = try makeFixture(
            accordion: true,
            windowFocusOperations: WindowFocusOperations(
                activateApp: { _ in },
                focusSpecificWindow: { _, _, _ in },
                raiseWindow: { _ in recorder.raises += 1 }
            )
        )
        defer { fixture.controller.layoutRefreshController.resetState() }
        let manager = fixture.controller.workspaceManager
        let first = try XCTUnwrap(fixture.engine.columns(in: fixture.workspaceId).first?.windowNodes.first)
        _ = manager.commitWorkspaceSelection(
            nodeId: first.id, focusedToken: first.token, in: fixture.workspaceId, onMonitor: fixture.monitor.id
        )
        manager.withNiriViewportState(for: fixture.workspaceId) { state in
            state.activeColumnIndex = 0
        }
        recorder.raises = 0

        XCTAssertEqual(fixture.controller.commandHandler.performCommand(.focus(.right)), .executed)

        XCTAssertGreaterThan(recorder.raises, 0)
    }

    func testToggleOnFrontsFocusedWindowAboveOverlappingColumns() async throws {
        final class Recorder {
            var focusedWindowIds: [UInt32] = []
            var raises = 0
        }
        let recorder = Recorder()
        let fixture = try makeFixture(
            windowFocusOperations: WindowFocusOperations(
                activateApp: { _ in },
                focusSpecificWindow: { _, windowId, _ in recorder.focusedWindowIds.append(windowId) },
                raiseWindow: { _ in recorder.raises += 1 }
            )
        )
        defer { fixture.controller.layoutRefreshController.resetState() }
        let manager = fixture.controller.workspaceManager
        let first = try XCTUnwrap(fixture.engine.columns(in: fixture.workspaceId).first?.windowNodes.first)
        _ = manager.commitWorkspaceSelection(
            nodeId: first.id, focusedToken: first.token, in: fixture.workspaceId, onMonitor: fixture.monitor.id
        )
        await WindowAdmissionTestSupport.drainLayoutRefreshes(fixture.controller)
        recorder.focusedWindowIds = []
        recorder.raises = 0

        XCTAssertEqual(fixture.controller.commandHandler.performCommand(.workspace(.toggleAccordion)), .executed)
        await WindowAdmissionTestSupport.drainLayoutRefreshes(fixture.controller)

        XCTAssertEqual(recorder.focusedWindowIds.last, UInt32(first.token.windowId))
        XCTAssertGreaterThan(recorder.raises, 0)
    }

    func testToggleOffRevealsActiveColumn() throws {
        let fixture = try makeFixture(accordion: true)
        defer { fixture.controller.layoutRefreshController.resetState() }
        let manager = fixture.controller.workspaceManager
        let window = try XCTUnwrap(fixture.engine.columns(in: fixture.workspaceId).first?.windowNodes.first)
        _ = manager.commitWorkspaceSelection(
            nodeId: window.id, focusedToken: window.token, in: fixture.workspaceId, onMonitor: fixture.monitor.id
        )
        manager.withNiriViewportState(for: fixture.workspaceId) { state in
            state.activeColumnIndex = 0
            state.viewOffset = 50_000
        }

        XCTAssertEqual(fixture.controller.commandHandler.performCommand(.workspace(.toggleAccordion)), .executed)

        XCTAssertFalse(fixture.engine.isAccordion(in: fixture.workspaceId))
        XCTAssertLessThan(
            abs(manager.niriViewportState(for: fixture.workspaceId).viewOffset),
            fixture.monitor.frame.width
        )
    }

    func testSettingsTurningAccordionOffRevealsActiveColumn() throws {
        let fixture = try makeFixture(accordion: true)
        defer { fixture.controller.layoutRefreshController.resetState() }
        let manager = fixture.controller.workspaceManager
        let window = try XCTUnwrap(fixture.engine.columns(in: fixture.workspaceId).first?.windowNodes.first)
        _ = manager.commitWorkspaceSelection(
            nodeId: window.id, focusedToken: window.token, in: fixture.workspaceId, onMonitor: fixture.monitor.id
        )
        manager.withNiriViewportState(for: fixture.workspaceId) { state in
            state.activeColumnIndex = 0
            state.viewOffset = 50_000
        }

        fixture.controller.settings.workspaces.configurations = [
            WorkspaceConfiguration(name: "1", layoutType: .niri, accordion: false)
        ]
        relayout(fixture.controller, fixture.workspaceId)

        XCTAssertFalse(fixture.engine.isAccordion(in: fixture.workspaceId))
        XCTAssertLessThan(
            abs(manager.niriViewportState(for: fixture.workspaceId).viewOffset),
            fixture.monitor.frame.width
        )
    }

    func testColumnScrollIsOffOnAccordionWorkspace() throws {
        let fixture = try makeFixture()
        defer { fixture.controller.layoutRefreshController.resetState() }
        let mouse = fixture.controller.mouseEventHandler
        let point = CGPoint(x: fixture.monitor.frame.midX, y: fixture.monitor.frame.midY)
        let workspace = try XCTUnwrap(fixture.controller.workspaceManager.descriptor(for: fixture.workspaceId))

        XCTAssertNotNil(mouse.resolveScrollContext(at: point))
        XCTAssertTrue(mouse.supportsNiriColumnScroll(in: workspace))

        XCTAssertEqual(fixture.controller.commandHandler.performCommand(.workspace(.toggleAccordion)), .executed)

        XCTAssertNil(mouse.resolveScrollContext(at: point))
        XCTAssertFalse(mouse.supportsNiriColumnScroll(in: workspace))
    }

    func testMouseFocusRaisesOnAccordionWorkspaceWithoutRaiseSetting() throws {
        let fixture = try makeFixture()
        defer { fixture.controller.layoutRefreshController.resetState() }
        let controller = fixture.controller
        controller.settings.focus.raiseOnMouseFocus = false
        let window = try XCTUnwrap(fixture.engine.columns(in: fixture.workspaceId).last?.windowNodes.first)
        let entry = try XCTUnwrap(controller.workspaceManager.entry(for: window.token))

        XCTAssertFalse(controller.shouldRaiseManagedFocus(.focusFollowsMouse, entry: entry))
        XCTAssertEqual(controller.accordionFocusRaiseOrder(for: entry), [])

        XCTAssertEqual(controller.commandHandler.performCommand(.workspace(.toggleAccordion)), .executed)

        XCTAssertTrue(controller.shouldRaiseManagedFocus(.focusFollowsMouse, entry: entry))
        let raiseOrder = controller.accordionFocusRaiseOrder(for: entry)
        XCTAssertEqual(raiseOrder.last, window.token)
        XCTAssertEqual(
            Set(raiseOrder),
            Set(fixture.engine.columns(in: fixture.workspaceId).flatMap { $0.windowNodes.map(\.token) })
        )
    }

    func testToggleAccordionIgnoresDwindleWorkspace() throws {
        let fixture = try makeFixture(layoutType: .dwindle)
        defer { fixture.controller.layoutRefreshController.resetState() }

        XCTAssertEqual(HotkeyCommand.workspace(.toggleAccordion).layoutCompatibility, .niri)
        XCTAssertEqual(
            fixture.controller.commandHandler.performCommand(.workspace(.toggleAccordion)),
            .ignoredLayoutMismatch
        )
        XCTAssertFalse(fixture.controller.settings.workspaces.isAccordion(for: "1"))
    }

    func testIPCToggleAccordionRoutesToCommand() throws {
        let fixture = try makeFixture()
        defer { fixture.controller.layoutRefreshController.resetState() }
        let router = IPCCommandRouter(controller: fixture.controller, sessionToken: "accordion-test")

        XCTAssertEqual(router.handle(IPCCommandRequest(.workspaceLayout(.toggleAccordion))), .executed)
        XCTAssertTrue(fixture.controller.settings.workspaces.isAccordion(for: "1"))
    }

    func testToggleAccordionActionSpec() throws {
        let spec = try XCTUnwrap(ActionCatalog.spec(for: "toggleAccordion"))

        XCTAssertEqual(spec.command, .workspace(.toggleAccordion))
        XCTAssertEqual(spec.title, "Toggle Accordion")
        XCTAssertEqual(spec.category, .layout)
        XCTAssertEqual(spec.defaultBinding, .unassigned)
        XCTAssertEqual(spec.layoutCompatibility, .niri)
        XCTAssertEqual(spec.ipcCommandName, .workspaceLayout(.toggleAccordion))
    }

    func testShellToggleChecksTheTargetMonitorWorkspaceAndKeepsFocus() async throws {
        final class Recorder {
            var focusedWindowIds: [UInt32] = []
        }
        let recorder = Recorder()
        let fixture = try makeFixture(
            windowFocusOperations: WindowFocusOperations(
                activateApp: { _ in },
                focusSpecificWindow: { _, windowId, _ in recorder.focusedWindowIds.append(windowId) },
                raiseWindow: { _ in }
            )
        )
        defer { fixture.controller.layoutRefreshController.resetState() }
        let controller = fixture.controller
        let other = Monitor(
            id: .init(displayId: 47_601), displayId: 47_601,
            frame: CGRect(x: 1600, y: 0, width: 1600, height: 1000),
            visibleFrame: CGRect(x: 1600, y: 0, width: 1600, height: 1000),
            hasNotch: false, name: "Accordion Side"
        )
        controller.workspaceManager.applyMonitorConfigurationChange([fixture.monitor, other])
        _ = controller.workspaceManager.focusWorkspace(named: "1")
        let side = try XCTUnwrap(controller.workspaceManager.activeWorkspaceOrFirst(on: other.id))
        XCTAssertNotEqual(side.id, fixture.workspaceId)
        _ = WindowAdmissionTestSupport.track(
            WindowToken(pid: 476_002, windowId: 476_201), in: side.id, controller: controller
        )
        controller.settings.workspaces.configurations = [
            WorkspaceConfiguration(name: "1", layoutType: .niri),
            WorkspaceConfiguration(name: side.name, layoutType: .dwindle)
        ]

        XCTAssertEqual(
            controller.commandHandler.performCommand(.workspace(.toggleAccordion), source: .shell(other.id)),
            .ignoredLayoutMismatch
        )
        XCTAssertFalse(controller.settings.workspaces.isAccordion(for: side.name))

        controller.settings.workspaces.configurations = [
            WorkspaceConfiguration(name: "1", layoutType: .dwindle),
            WorkspaceConfiguration(name: side.name, layoutType: .niri)
        ]
        await WindowAdmissionTestSupport.drainLayoutRefreshes(controller)
        recorder.focusedWindowIds = []

        XCTAssertEqual(
            controller.commandHandler.performCommand(.workspace(.toggleAccordion), source: .shell(other.id)),
            .executed
        )
        await WindowAdmissionTestSupport.drainLayoutRefreshes(controller)

        XCTAssertTrue(controller.settings.workspaces.isAccordion(for: side.name))
        XCTAssertEqual(recorder.focusedWindowIds, [])
    }

    func testExternalActivationRaisesTheWholeAccordionStack() throws {
        final class Recorder {
            var raises = 0
        }
        let recorder = Recorder()
        let fixture = try makeFixture(
            accordion: true,
            windowFocusOperations: WindowFocusOperations(
                activateApp: { _ in },
                focusSpecificWindow: { _, _, _ in },
                raiseWindow: { _ in recorder.raises += 1 }
            )
        )
        defer { fixture.controller.layoutRefreshController.resetState() }
        let columns = fixture.engine.columns(in: fixture.workspaceId)
        let target = try XCTUnwrap(columns.last?.windowNodes.first)
        let entry = try XCTUnwrap(fixture.controller.workspaceManager.entry(for: target.token))
        recorder.raises = 0

        fixture.controller.axEventHandler.handleManagedAppActivation(
            entry: entry, isWorkspaceActive: true, appFullscreen: false
        )

        XCTAssertEqual(recorder.raises, columns.flatMap(\.windowNodes).count)
    }

    func testLateEchoActivationRaisesTheWholeAccordionStack() async throws {
        final class Recorder {
            var raises = 0
        }
        let recorder = Recorder()
        let fixture = try makeFixture(
            accordion: true,
            windowFocusOperations: WindowFocusOperations(
                activateApp: { _ in },
                focusSpecificWindow: { _, _, _ in },
                raiseWindow: { _ in recorder.raises += 1 }
            )
        )
        defer { fixture.controller.layoutRefreshController.resetState() }
        let controller = fixture.controller
        let windows = fixture.engine.columns(in: fixture.workspaceId).compactMap(\.windowNodes.first)
        let first = try XCTUnwrap(windows.first)
        let last = try XCTUnwrap(windows.last)
        _ = controller.workspaceManager.commitWorkspaceSelection(
            nodeId: windows[1].id, focusedToken: windows[1].token, in: fixture.workspaceId,
            onMonitor: fixture.monitor.id
        )
        controller.workspaceManager.withNiriViewportState(for: fixture.workspaceId) { $0.activeColumnIndex = 1 }

        XCTAssertEqual(controller.commandHandler.performCommand(.focus(.left)), .executed)
        try activate(first, controller)
        await WindowAdmissionTestSupport.drainLayoutRefreshes(controller)
        for _ in 0 ..< 2 {
            XCTAssertEqual(controller.commandHandler.performCommand(.focus(.right)), .executed)
            await WindowAdmissionTestSupport.drainLayoutRefreshes(controller)
        }
        try activate(last, controller)
        await WindowAdmissionTestSupport.drainLayoutRefreshes(controller)
        guard case .lateEcho = controller.intentLedger.classifyFocusObservation(token: first.token) else {
            return XCTFail("expected a late echo for the first window")
        }
        recorder.raises = 0

        try activate(first, controller)

        XCTAssertEqual(recorder.raises, windows.count)

        recorder.raises = 0
        try activate(first, controller)

        XCTAssertEqual(recorder.raises, 0)
    }

    func testMixedAppAccordionOrdersSameAppAndFrontmostSiblingsWithoutAXRaise() throws {
        final class Recorder {
            var raisedPids: [pid_t] = []
            var orderedWindowIds: [UInt32] = []
        }
        let recorder = Recorder()
        let chromePid: pid_t = 476_900
        let wezPid: pid_t = 476_901
        let otherPid: pid_t = 476_902
        let fixture = try makeMixedAccordionFixture(
            chromePid: chromePid,
            otherPids: [wezPid, otherPid],
            windowFocusOperations: WindowFocusOperations(
                activateApp: { _ in },
                focusSpecificWindow: { _, _, _ in },
                raiseWindow: { element in
                    var pid: pid_t = 0
                    if AXUIElementGetPid(element, &pid) == .success { recorder.raisedPids.append(pid) }
                },
                orderWindow: { recorder.orderedWindowIds.append($0) }
            )
        )
        defer { fixture.controller.layoutRefreshController.resetState() }

        let controller = fixture.controller
        let chrome2 = WindowToken(pid: chromePid, windowId: 476_902)
        let chrome3 = WindowToken(pid: chromePid, windowId: 476_903)
        let wez = WindowToken(pid: wezPid, windowId: 476_910)
        controller.axEventHandler.frontmostApplicationPIDProvider = { chromePid }
        _ = controller.workspaceManager.commitWorkspaceSelection(
            nodeId: try XCTUnwrap(fixture.engine.findNode(for: wez, in: fixture.workspaceId)?.id),
            focusedToken: wez,
            in: fixture.workspaceId,
            onMonitor: fixture.monitor.id
        )

        _ = controller.focusWindow(chrome2)
        XCTAssertEqual(recorder.raisedPids.filter { $0 == chromePid }, [chromePid])
        XCTAssertEqual(Set(recorder.orderedWindowIds), [476_901, 476_903, 476_904])
        try activate(try XCTUnwrap(fixture.engine.findNode(for: chrome2, in: fixture.workspaceId)), controller)

        recorder.raisedPids = []
        recorder.orderedWindowIds = []
        let entry3 = try XCTUnwrap(controller.workspaceManager.entry(for: chrome3))
        controller.axEventHandler.handleManagedAppActivation(
            entry: entry3,
            isWorkspaceActive: true,
            appFullscreen: false
        )
        XCTAssertEqual(recorder.raisedPids.filter { $0 == chromePid }, [chromePid])
        XCTAssertEqual(Set(recorder.orderedWindowIds), [476_901, 476_902, 476_904])

        recorder.raisedPids = []
        recorder.orderedWindowIds = []
        _ = controller.focusWindow(wez)
        XCTAssertFalse(recorder.raisedPids.contains(chromePid))
        XCTAssertEqual(Set(recorder.orderedWindowIds), [476_901, 476_902, 476_903, 476_904])
        XCTAssertTrue(recorder.raisedPids.contains(wezPid))
        XCTAssertTrue(recorder.raisedPids.contains(otherPid))
    }

    private func activate(_ window: NiriWindow, _ controller: WMController) throws {
        let entry = try XCTUnwrap(controller.workspaceManager.entry(for: window.token))
        controller.axEventHandler.handleManagedAppActivation(
            entry: entry, isWorkspaceActive: true, appFullscreen: false
        )
    }

    private func relayout(_ controller: WMController, _ workspaceId: WorkspaceDescriptor.ID) {
        _ = controller.workspaceManager.withEngineMutationScope {
            controller.niriLayoutHandler.layoutWithNiriEngine(activeWorkspaces: [workspaceId])
        }
    }

    private func makeFixture(
        accordion: Bool = false,
        layoutType: LayoutType = .niri,
        windowFocusOperations: WindowFocusOperations = WindowFocusOperations(
            activateApp: { _ in },
            focusSpecificWindow: { _, _, _ in },
            raiseWindow: { _ in }
        )
    ) throws -> Fixture {
        let controller = WindowAdmissionTestSupport.controller(
            prefix: "OmniWMWorkspaceAccordionCommandTests",
            windowFocusOperations: windowFocusOperations
        )
        controller.motionPolicy.animationsEnabled = false
        let frame = CGRect(x: 0, y: 0, width: 1600, height: 1000)
        let monitor = Monitor(
            id: .init(displayId: 47_600), displayId: 47_600,
            frame: frame, visibleFrame: frame, hasNotch: false, name: "Accordion"
        )
        controller.workspaceManager.applyMonitorConfigurationChange([monitor])
        let workspaceId = try XCTUnwrap(controller.workspaceManager.workspaceId(for: "1", createIfMissing: true))
        _ = controller.workspaceManager.focusWorkspace(named: "1")
        controller.settings.workspaces.configurations = [
            WorkspaceConfiguration(name: "1", layoutType: layoutType, accordion: accordion)
        ]
        controller.niriLayoutHandler.enableNiriLayout()
        let engine = try XCTUnwrap(controller.niriEngine)
        for index in 0 ..< 3 {
            _ = WindowAdmissionTestSupport.track(
                WindowToken(pid: 476_001 + pid_t(index), windowId: 476_101 + index),
                in: workspaceId,
                controller: controller
            )
        }
        relayout(controller, workspaceId)
        return Fixture(controller: controller, engine: engine, workspaceId: workspaceId, monitor: monitor)
    }

    private func makeMixedAccordionFixture(
        chromePid: pid_t,
        otherPids: [pid_t],
        windowFocusOperations: WindowFocusOperations
    ) throws -> Fixture {
        let controller = WindowAdmissionTestSupport.controller(
            prefix: "OmniWMMixedAccordionTests",
            windowFocusOperations: windowFocusOperations
        )
        controller.motionPolicy.animationsEnabled = false
        let frame = CGRect(x: 0, y: 0, width: 1600, height: 1000)
        let monitor = Monitor(
            id: .init(displayId: 47_609), displayId: 47_609,
            frame: frame, visibleFrame: frame, hasNotch: false, name: "MixedAccordion"
        )
        controller.workspaceManager.applyMonitorConfigurationChange([monitor])
        let workspaceId = try XCTUnwrap(controller.workspaceManager.workspaceId(for: "1", createIfMissing: true))
        _ = controller.workspaceManager.focusWorkspace(named: "1")
        controller.settings.workspaces.configurations = [
            WorkspaceConfiguration(name: "1", layoutType: .niri, accordion: true)
        ]
        controller.niriLayoutHandler.enableNiriLayout()
        let engine = try XCTUnwrap(controller.niriEngine)
        for windowId in 476_901 ... 476_904 {
            _ = WindowAdmissionTestSupport.track(
                WindowToken(pid: chromePid, windowId: windowId),
                in: workspaceId,
                controller: controller
            )
        }
        for (offset, pid) in otherPids.enumerated() {
            _ = WindowAdmissionTestSupport.track(
                WindowToken(pid: pid, windowId: 476_910 + offset),
                in: workspaceId,
                controller: controller
            )
        }
        relayout(controller, workspaceId)
        return Fixture(controller: controller, engine: engine, workspaceId: workspaceId, monitor: monitor)
    }
}
