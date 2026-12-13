// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import ApplicationServices
import Carbon
@testable import OmniWM
import XCTest

@MainActor
final class CommandPaletteChromeTabsTests: XCTestCase {
    private final class Recorder {
        var fetchCalls = 0
        var tabsToReturn: [ChromeTabEntry] = []
        var selectedTabIds: [String] = []
        var navigatedTokens: [WindowToken] = []
        var summonedTargets: [(WindowToken, WindowToken)] = []
        var summonedLeftTargets: [(WindowToken, WindowToken)] = []
        var indexedCount = 0
        var shiftSide = CommandPaletteShiftSideState(left: false, right: false)
        var activationFlags: [Bool] = []
        var selectTabWindowId: ((String, Bool) -> String)?
    }

    func testWindowsModeSearchesChromeProfilesAndTabsAndNavigatesToSelectedTab() async throws {
        let (fixture, recorder) = makeFixture(unifiedSearch: false)
        defer { fixture.cleanup() }

        let (chromeToken, _) = try addChromeWindow(
            to: fixture.controller,
            pid: 96_001,
            windowId: 96_101,
            workspace: "2",
            chromeWindowId: "501"
        )
        recorder.tabsToReturn = [
            ChromeTabEntry(
                tabId: "701",
                chromeWindowId: "501",
                title: "OmniWM PR Review",
                url: "https://github.com/tayiorbeii/OmniWM/pull/7",
                profileName: "Work",
                windowToken: chromeToken,
                workspaceName: "2"
            )
        ]

        _ = try fixture.show(mode: .windows)
        XCTAssertEqual(recorder.fetchCalls, 0)

        fixture.palette.searchText = "work github"
        await waitUntil { !fixture.palette.browserTabs.isEmpty }

        XCTAssertEqual(recorder.fetchCalls, 1)
        XCTAssertEqual(fixture.palette.filteredBrowserTabs.map(\.id), ["701"])
        XCTAssertEqual(fixture.palette.selectedItemID, .browserTab("701"))

        let shellData = fixture.palette.shellData(size: CGSize(width: 640, height: 420))
        let tabRow = try XCTUnwrap(shellData.rows.first { $0.id == "chrome-tab-701" })
        XCTAssertEqual(tabRow.title, "OmniWM PR Review")
        XCTAssertEqual(tabRow.subtitle, "Work · github.com/tayiorbeii/OmniWM/pull/7")
        XCTAssertEqual(tabRow.badges.map(\.text), ["Tab", "2"])

        fixture.palette.selectCurrent(trigger: .primary)
        await waitUntil { !recorder.navigatedTokens.isEmpty }

        XCTAssertFalse(fixture.palette.isVisible)
        XCTAssertEqual(recorder.selectedTabIds, ["701"])
        XCTAssertEqual(recorder.navigatedTokens, [chromeToken])
    }

    func testUnifiedSearchIncludesChromeTabsAndSummonsAssociatedWindowRightOnAlternate() async throws {
        let (fixture, recorder) = makeFixture(unifiedSearch: true)
        defer { fixture.cleanup() }

        let workspace1 = try XCTUnwrap(fixture.controller.workspaceManager.workspaceId(for: "1", createIfMissing: true))
        let anchorToken = fixture.controller.workspaceManager.addWindow(
            AXWindowRef(element: AXUIElementCreateApplication(96_010), windowId: 96_110),
            pid: 96_010,
            windowId: 96_110,
            to: workspace1
        )
        _ = fixture.controller.workspaceManager.setManagedFocus(anchorToken, in: workspace1, onMonitor: nil)

        let (chromeToken, _) = try addChromeWindow(
            to: fixture.controller,
            pid: 96_020,
            windowId: 96_120,
            workspace: "2",
            chromeWindowId: "502"
        )
        recorder.tabsToReturn = [
            ChromeTabEntry(
                tabId: "702",
                chromeWindowId: "502",
                title: "Quarterly Roadmap",
                url: "https://docs.google.com/document/d/roadmap",
                profileName: "Work",
                windowToken: chromeToken,
                workspaceName: "2"
            )
        ]

        _ = try fixture.show()
        fixture.palette.searchText = "roadmap"
        await waitUntil { !fixture.palette.browserTabs.isEmpty }

        XCTAssertTrue(fixture.palette.unifiedSelectionList.contains(.browserTab("702")))
        fixture.palette.highlightUnifiedRow(.browserTab("702"))
        fixture.palette.selectCurrent(trigger: .alternate)
        await waitUntil { !recorder.summonedTargets.isEmpty }

        XCTAssertEqual(recorder.selectedTabIds, ["702"])
        XCTAssertEqual(recorder.summonedTargets.first?.0, chromeToken)
        XCTAssertEqual(recorder.summonedTargets.first?.1, anchorToken)
    }

    func testUnindexedChromeWindowExposesIndexActionInWindowsMode() async throws {
        let (fixture, recorder) = makeFixture(unifiedSearch: false)
        defer { fixture.cleanup() }

        _ = try addChromeWindow(
            to: fixture.controller,
            pid: 96_030,
            windowId: 96_130,
            workspace: "1",
            chromeWindowId: nil
        )

        _ = try fixture.show(mode: .windows)
        fixture.palette.expandResults()
        let data = fixture.palette.shellData(size: CGSize(width: 640, height: 420))
        XCTAssertTrue(data.actions.contains { $0.id == "chrome index" })

        fixture.palette.performShellCommand("chrome index")
        await waitUntil { recorder.indexedCount == 1 }

        XCTAssertFalse(fixture.palette.isVisible)
        XCTAssertEqual(recorder.indexedCount, 1)
    }

    func testWindowFilterMatchesChromeProfileNameAndMultiWordQueries() {
        let tokenA = WindowToken(pid: 1, windowId: 10)
        let tokenB = WindowToken(pid: 1, windowId: 11)
        let itemA = CommandPaletteWindowItem(
            id: tokenA,
            handle: WindowHandle(id: tokenA),
            title: "Inbox",
            appName: "Google Chrome",
            workspaceName: "1",
            isAppHidden: false,
            markNames: [],
            bundleIdentifier: ChromeAppleScriptBridge.googleChromeBundleId,
            profileName: "Work"
        )
        let itemB = CommandPaletteWindowItem(
            id: tokenB,
            handle: WindowHandle(id: tokenB),
            title: "Inbox",
            appName: "Google Chrome",
            workspaceName: "2",
            isAppHidden: false,
            markNames: [],
            bundleIdentifier: ChromeAppleScriptBridge.googleChromeBundleId,
            profileName: "Personal"
        )

        XCTAssertEqual(CommandPaletteSearch.filterWindowItems([itemA, itemB], query: "work").map(\.id), [tokenA])
        XCTAssertEqual(
            CommandPaletteSearch.filterWindowItems([itemA, itemB], query: "personal inbox").map(\.id),
            [tokenB]
        )
    }

    func testLeftAndRightShiftEnterSummonWindowsAndTabsToMatchingSideAndRefuseBothShifts() async throws {
        let (fixture, recorder) = makeFixture(unifiedSearch: false)
        defer { fixture.cleanup() }

        let workspace1 = try XCTUnwrap(fixture.controller.workspaceManager.workspaceId(for: "1", createIfMissing: true))
        let anchorToken = fixture.controller.workspaceManager.addWindow(
            AXWindowRef(element: AXUIElementCreateApplication(96_040), windowId: 96_140),
            pid: 96_040,
            windowId: 96_140,
            to: workspace1
        )
        _ = fixture.controller.workspaceManager.setManagedFocus(anchorToken, in: workspace1, onMonitor: nil)

        let (chromeToken, _) = try addChromeWindow(
            to: fixture.controller,
            pid: 96_041,
            windowId: 96_141,
            workspace: "2",
            chromeWindowId: "505"
        )
        recorder.tabsToReturn = [
            ChromeTabEntry(
                tabId: "705",
                chromeWindowId: "505",
                title: "Design Spec",
                url: "https://example.com/spec",
                profileName: "Work",
                windowToken: chromeToken,
                workspaceName: "2"
            )
        ]

        _ = try fixture.show(mode: .windows)
        fixture.palette.expandResults()
        fixture.palette.selectedItemID = .window(chromeToken)

        recorder.shiftSide = CommandPaletteShiftSideState(left: true, right: true)
        XCTAssertTrue(fixture.palette.handleKeyDown(shiftReturnEvent()))
        XCTAssertTrue(fixture.palette.isVisible)
        XCTAssertTrue(recorder.summonedLeftTargets.isEmpty)
        XCTAssertTrue(recorder.summonedTargets.isEmpty)
        XCTAssertEqual(
            fixture.palette.actionFeedbackText,
            "Release Shift and press just Left Shift or Right Shift, then Enter."
        )

        recorder.shiftSide = CommandPaletteShiftSideState(left: true, right: false)
        XCTAssertTrue(fixture.palette.handleKeyDown(shiftReturnEvent()))
        XCTAssertFalse(fixture.palette.isVisible)
        XCTAssertEqual(recorder.summonedLeftTargets.first?.0, chromeToken)
        XCTAssertEqual(recorder.summonedLeftTargets.first?.1, anchorToken)

        recorder.summonedLeftTargets.removeAll()
        _ = try fixture.show(mode: .windows)
        fixture.palette.searchText = "design"
        await waitUntil { !fixture.palette.browserTabs.isEmpty }
        fixture.palette.selectedItemID = .browserTab("705")

        recorder.shiftSide = CommandPaletteShiftSideState(left: true, right: false)
        XCTAssertTrue(fixture.palette.handleKeyDown(shiftReturnEvent()))
        await waitUntil { !recorder.summonedLeftTargets.isEmpty }
        XCTAssertEqual(recorder.selectedTabIds, ["705"])
        XCTAssertEqual(recorder.summonedLeftTargets.first?.0, chromeToken)
        XCTAssertEqual(recorder.summonedLeftTargets.first?.1, anchorToken)

        recorder.selectedTabIds.removeAll()
        _ = try fixture.show(mode: .windows)
        fixture.palette.searchText = "design"
        await waitUntil { !fixture.palette.browserTabs.isEmpty }
        fixture.palette.selectedItemID = .browserTab("705")

        recorder.shiftSide = CommandPaletteShiftSideState(left: false, right: true)
        XCTAssertTrue(fixture.palette.handleKeyDown(shiftReturnEvent()))
        await waitUntil { !recorder.summonedTargets.isEmpty }
        XCTAssertEqual(recorder.selectedTabIds, ["705"])
        XCTAssertEqual(recorder.summonedTargets.first?.0, chromeToken)
        XCTAssertEqual(recorder.summonedTargets.first?.1, anchorToken)
    }

    func testNiriSummonWindowLeftPlacesTargetColumnImmediatelyBeforeAnchor() throws {
        let controller = WindowAdmissionTestSupport.controller(prefix: "OmniWMSummonLeft")
        let monitor = Monitor(
            id: .init(displayId: 79_499),
            displayId: 79_499,
            frame: CGRect(x: 0, y: 0, width: 1_200, height: 800),
            visibleFrame: CGRect(x: 0, y: 0, width: 1_200, height: 800),
            hasNotch: false,
            name: "Summon Left"
        )
        let manager = controller.workspaceManager
        manager.applyMonitorConfigurationChange([monitor])
        let source = try XCTUnwrap(
            WindowAdmissionTestSupport.workspace(named: "41", layoutType: .niri, controller: controller)
        )
        let target = try XCTUnwrap(
            WindowAdmissionTestSupport.workspace(named: "2", layoutType: .niri, controller: controller)
        )
        controller.niriLayoutHandler.enableNiriLayout()
        controller.motionPolicy.animationsEnabled = false

        let first = manager.addWindow(
            AXWindowRef(element: AXUIElementCreateApplication(97_001), windowId: 97_101),
            pid: 97_001,
            windowId: 97_101,
            to: target
        )
        let anchor = manager.addWindow(
            AXWindowRef(element: AXUIElementCreateApplication(97_002), windowId: 97_102),
            pid: 97_002,
            windowId: 97_102,
            to: target
        )
        let remote = manager.addWindow(
            AXWindowRef(element: AXUIElementCreateApplication(97_003), windowId: 97_103),
            pid: 97_003,
            windowId: 97_103,
            to: source
        )
        let engine = try XCTUnwrap(controller.niriEngine)
        for ws in [source, target] {
            let tokens = manager.entries(in: ws).map(\.token)
            manager.withEngineMutationScope {
                _ = engine.syncWindows(tokens, in: ws, selectedNodeId: nil)
            }
        }
        _ = manager.focusWorkspace(id: target)
        _ = manager.setManagedFocus(anchor, in: target, onMonitor: monitor.id)

        let remoteHandle = try XCTUnwrap(manager.handle(for: remote))
        XCTAssertTrue(
            controller.windowActionHandler.summonWindow(
                handle: remoteHandle,
                side: .left,
                anchorToken: anchor,
                anchorWorkspaceId: target
            )
        )
        XCTAssertEqual(
            engine.columns(in: target).compactMap { $0.windowNodes.first?.token },
            [first, remote, anchor]
        )

        let firstHandle = try XCTUnwrap(manager.handle(for: first))
        XCTAssertTrue(
            controller.windowActionHandler.summonWindow(
                handle: firstHandle,
                side: .left,
                anchorToken: anchor,
                anchorWorkspaceId: target
            )
        )
        XCTAssertEqual(
            engine.columns(in: target).compactMap { $0.windowNodes.first?.token },
            [remote, first, anchor]
        )
    }

    func testSelectingKnownChromeTabSkipsAppleScriptWindowActivation() async throws {
        let (fixture, recorder) = makeFixture(unifiedSearch: false)
        defer { fixture.cleanup() }

        let (chromeToken, _) = try addChromeWindow(
            to: fixture.controller, pid: 96_050, windowId: 96_150, workspace: "2", chromeWindowId: "501"
        )
        recorder.tabsToReturn = [
            ChromeTabEntry(
                tabId: "750",
                chromeWindowId: "501",
                title: "Docs",
                url: "https://example.com/docs",
                profileName: "Work",
                windowToken: chromeToken,
                workspaceName: "2"
            )
        ]

        _ = try fixture.show(mode: .windows)
        fixture.palette.searchText = "docs"
        await waitUntil { !fixture.palette.browserTabs.isEmpty }
        fixture.palette.selectCurrent(trigger: .primary)
        await waitUntil { !recorder.navigatedTokens.isEmpty }

        XCTAssertEqual(recorder.activationFlags, [false])
        XCTAssertEqual(recorder.navigatedTokens, [chromeToken])
    }

    func testSelectingUnindexedChromeTabActivatesWindowInAppleScriptAndRetriesMovedTab() async throws {
        let (fixture, recorder) = makeFixture(unifiedSearch: false)
        defer { fixture.cleanup() }

        recorder.selectTabWindowId = { _, activateWindow in activateWindow ? "501" : "999" }
        let (chromeToken, _) = try addChromeWindow(
            to: fixture.controller, pid: 96_051, windowId: 96_151, workspace: "2", chromeWindowId: "501"
        )
        recorder.tabsToReturn = [
            ChromeTabEntry(
                tabId: "751",
                chromeWindowId: "998",
                title: "Unindexed",
                url: "https://example.com/unindexed",
                profileName: nil,
                windowToken: nil,
                workspaceName: nil
            ),
            ChromeTabEntry(
                tabId: "752",
                chromeWindowId: "501",
                title: "MovedTab",
                url: "https://example.com/moved",
                profileName: "Work",
                windowToken: chromeToken,
                workspaceName: "2"
            )
        ]

        _ = try fixture.show(mode: .windows)
        fixture.palette.searchText = "unindexed"
        await waitUntil { !fixture.palette.browserTabs.isEmpty }
        fixture.palette.selectCurrent(trigger: .primary)
        await waitUntil { !recorder.navigatedTokens.isEmpty }
        XCTAssertEqual(recorder.activationFlags, [true])

        recorder.activationFlags = []
        recorder.navigatedTokens = []
        _ = try fixture.show(mode: .windows)
        fixture.palette.searchText = "moved"
        await waitUntil { !fixture.palette.browserTabs.isEmpty }
        fixture.palette.selectCurrent(trigger: .primary)
        await waitUntil { !recorder.navigatedTokens.isEmpty }
        XCTAssertEqual(recorder.activationFlags, [false, true])
        XCTAssertEqual(recorder.navigatedTokens, [chromeToken])
    }

    private func shiftReturnEvent() -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: .shift,
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: "\r",
            charactersIgnoringModifiers: "\r",
            isARepeat: false,
            keyCode: UInt16(kVK_Return)
        )!
    }

    private func makeFixture(unifiedSearch: Bool) -> (CommandPaletteFocusFixture, Recorder) {
        let recorder = Recorder()
        let fixture = CommandPaletteFocusFixture { environment in
            environment.submitFileSearch = { _, _, _, _, _ in }
            environment.submitApplicationSearch = { _, _, _, _, _ in }
            environment.stopFileSearch = {}
            environment.stopApplicationSearch = {}
            environment.fetchChromeTabs = { _, _ in
                recorder.fetchCalls += 1
                return recorder.tabsToReturn
            }
            environment.selectChromeTabWithActivation = { _, tabId, activateWindow in
                recorder.selectedTabIds.append(tabId)
                recorder.activationFlags.append(activateWindow)
                let windowId = recorder.selectTabWindowId?(tabId, activateWindow)
                    ?? recorder.tabsToReturn.first { $0.tabId == tabId }?.chromeWindowId
                    ?? "500"
                return ChromeTabSelectionResult(chromeWindowId: windowId, tabId: tabId)
            }
            environment.indexChromeWindows = { _ in
                recorder.indexedCount += 1
                return ChromeWindowIndexSummary(verifiedCount: 1, totalChromeWindows: 1, unindexedCount: 0)
            }
            environment.navigateToWindow = { _, handle in
                recorder.navigatedTokens.append(handle.id)
            }
            environment.summonWindowRight = { _, handle, anchorToken, _ in
                recorder.summonedTargets.append((handle.id, anchorToken))
            }
            environment.summonWindowLeft = { _, handle, anchorToken, _ in
                recorder.summonedLeftTargets.append((handle.id, anchorToken))
            }
            environment.shiftSideState = { _ in
                recorder.shiftSide
            }
        }
        fixture.controller.settings.commandPalette.unifiedSearch = unifiedSearch
        fixture.controller.settings.commandPalette.searchedModes = [.windows]
        return (fixture, recorder)
    }

    private func addChromeWindow(
        to controller: WMController,
        pid: pid_t,
        windowId: Int,
        workspace: String,
        chromeWindowId: String?
    ) throws -> (WindowToken, WindowHandle) {
        let workspaceId = try XCTUnwrap(controller.workspaceManager.workspaceId(for: workspace, createIfMissing: true))
        let token = controller.workspaceManager.addWindow(
            AXWindowRef(element: AXUIElementCreateApplication(pid), windowId: windowId),
            pid: pid,
            windowId: windowId,
            to: workspaceId
        )
        _ = controller.appInfoCache.info(for: pid) { _ in
            AppInfoCache.AppInfo(
                name: "Google Chrome",
                bundleId: ChromeAppleScriptBridge.googleChromeBundleId,
                icon: nil,
                activationPolicy: .regular
            )
        }
        if let chromeWindowId {
            controller.chromeTabRegistry.recordAssociation(token: token, chromeWindowId: chromeWindowId)
        }
        let handle = try XCTUnwrap(controller.workspaceManager.handle(for: token))
        return (token, handle)
    }

    private func waitUntil(
        timeout: Duration = .seconds(2),
        condition: @MainActor () -> Bool
    ) async {
        let deadline = ContinuousClock.now + timeout
        while !condition(), ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }
}
