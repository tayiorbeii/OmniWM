// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation
@testable import OmniWM
import OmniWMIPC
import XCTest

@MainActor
final class LayoutRecipeRequestExecutorTests: XCTestCase {
    private let sessionToken = "layout-recipe-session"

    func testListReportsEveryRecipeWithItsIssues() throws {
        let fixture = try makeFixture()
        fixture.controller.settings.layoutRecipes = [
            SavedLayoutRecipe(name: "Research", group: "Browsers", action: .gatherColumn, columnWidth: 0.5),
            SavedLayoutRecipe(name: "Chat", group: "Missing", action: .summon, tabbed: true)
        ]

        let response = executor(fixture).response(for: .list, id: "list")

        XCTAssertTrue(response.ok)
        guard case let .windowRecipes(payload)? = response.result?.payload else { return XCTFail("expected recipes") }
        XCTAssertEqual(payload.recipes.map(\.name), ["Research", "Chat"])
        XCTAssertEqual(payload.recipes.map(\.action), [.gatherColumn, .summon])
        XCTAssertEqual(payload.recipes[0].columnWidth, 0.5)
        XCTAssertEqual(payload.recipes[0].issues, [])
        XCTAssertEqual(
            payload.recipes[1].issues,
            [.init(code: .unknownGroup), .init(code: .unsupportedOption, option: .tabbed)]
        )
    }

    func testNonfiniteWidthsStillEncodeAndReportTheirIssue() throws {
        let fixture = try makeFixture()
        fixture.controller.settings.layoutRecipes = [
            SavedLayoutRecipe(name: "Huge", group: "Browsers", action: .gatherColumn, columnWidth: .infinity),
            SavedLayoutRecipe(name: "NaN", group: "Browsers", action: .gatherColumn, columnWidth: .nan),
            SavedLayoutRecipe(name: "Research", group: "Browsers", action: .gatherColumn, columnWidth: 0.5)
        ]
        let executor = executor(fixture)

        let list = executor.response(for: .list, id: "list")
        XCTAssertNoThrow(try IPCWire.encodeResponseLine(list))
        guard case let .windowRecipes(payload)? = list.result?.payload else { return XCTFail("expected recipes") }
        XCTAssertEqual(payload.recipes.map(\.columnWidth), [nil, nil, 0.5])
        XCTAssertEqual(
            payload.recipes.map(\.issues),
            [[.init(code: .invalidColumnWidth)], [.init(code: .invalidColumnWidth)], []]
        )

        let apply = executor.response(for: .apply(name: "Huge"), id: "apply")
        XCTAssertEqual(apply.code, .invalidRecipe)
        XCTAssertNoThrow(try IPCWire.encodeResponseLine(apply))
    }

    func testApplyReportsMovedWindowsStepsAndWorkspace() async throws {
        let fixture = try makeFixture()
        let active = fixture.workspace("1")
        fixture.add([1, 11], to: active)
        fixture.add([2], to: fixture.workspace("2"))
        await WindowAdmissionTestSupport.drainLayoutRefreshes(fixture.controller)
        fixture.controller.settings.layoutRecipes = [
            SavedLayoutRecipe(name: "Research", group: "Browsers", action: .gatherColumn, tabbed: true)
        ]

        let response = executor(fixture).response(for: .apply(name: "Research"), id: "apply")

        XCTAssertTrue(response.ok, "\(String(describing: response.code))")
        XCTAssertEqual(response.status, .executed)
        guard case let .windowRecipeApply(result)? = response.result?.payload else {
            return XCTFail("expected an apply result")
        }
        XCTAssertEqual(result.outcome, .applied)
        XCTAssertEqual(result.groupStatus, .resolved)
        XCTAssertEqual(result.workspace?.rawName, "1")
        XCTAssertEqual(result.windows.map(\.windowId), [1, 2].map { opaqueID(fixture.token($0)) })
        XCTAssertEqual(result.windows.map(\.status), [.unchanged, .moved])
        XCTAssertEqual(result.steps, [.init(step: .gather, status: .applied), .init(step: .tabbed, status: .applied)])
        XCTAssertEqual(fixture.layout(active), [[1, 2], [11]])
    }

    func testApplyFailuresAreTypedAndChangeNothing() async throws {
        let fixture = try makeFixture()
        let active = fixture.workspace("1")
        fixture.add([1, 11], to: active)
        fixture.add([2], to: fixture.workspace("2"))
        await WindowAdmissionTestSupport.drainLayoutRefreshes(fixture.controller)
        fixture.controller.settings.savedWindowGroups.append(
            SavedWindowGroup(name: "Nothing", scope: .allWorkspaces, include: [.init(bundleId: "com.example.none")])
        )
        fixture.controller.settings.layoutRecipes = [
            SavedLayoutRecipe(name: "Empty", group: "Nothing", action: .gatherColumn),
            SavedLayoutRecipe(name: "Broken", group: "Browsers", action: .gatherColumn, columnWidth: 3),
            SavedLayoutRecipe(name: "Marked", group: "Browsers", action: .gatherColumn, focus: .mark, focusMark: "x")
        ]
        let layouts = ["1", "2"].map { fixture.layout(fixture.workspace($0)) }
        let executor = executor(fixture)

        XCTAssertEqual(executor.response(for: .apply(name: "Missing"), id: "1").code, .unknownRecipe)
        XCTAssertEqual(executor.response(for: .apply(name: "\n"), id: "2").code, .invalidRecipeName)

        let broken = executor.response(for: .apply(name: "Broken"), id: "3")
        XCTAssertEqual(broken.code, .invalidRecipe)
        guard case let .windowRecipe(definition)? = broken.result?.payload
        else { return XCTFail("expected definition") }
        XCTAssertEqual(definition.issues, [.init(code: .invalidColumnWidth)])

        let empty = executor.response(for: .apply(name: "Empty"), id: "4")
        XCTAssertEqual(empty.code, .groupNoMatch)
        guard case let .windowRecipeApply(emptyResult)? = empty.result?.payload else {
            return XCTFail("expected an apply result")
        }
        XCTAssertEqual(emptyResult.outcome, .refused)
        XCTAssertEqual(emptyResult.reason, .noMatch)
        XCTAssertEqual(emptyResult.groupStatus, .noMatch)

        let marked = executor.response(for: .apply(name: "Marked"), id: "5")
        XCTAssertEqual(marked.code, .focusUnresolved)
        guard case let .windowRecipeApply(markedResult)? = marked.result?.payload else {
            return XCTFail("expected an apply result")
        }
        XCTAssertEqual(markedResult.reason, .focusMarkUnresolved)
        XCTAssertEqual(markedResult.windows.map(\.status), [.blocked, .blocked])

        XCTAssertEqual(["1", "2"].map { fixture.layout(fixture.workspace($0)) }, layouts)
    }

    func testStaleTokenAfterResolutionIsReportedPerWindow() async throws {
        let fixture = try makeFixture()
        let active = fixture.workspace("1")
        fixture.add([1, 11], to: active)
        fixture.add([2, 3], to: fixture.workspace("2"))
        await WindowAdmissionTestSupport.drainLayoutRefreshes(fixture.controller)
        fixture.controller.settings.layoutRecipes = [
            SavedLayoutRecipe(name: "Research", group: "Browsers", action: .gatherColumn)
        ]
        guard case let .ready(plan) = try fixture.controller.planLayoutRecipe(named: "Research", reader: reader())
            .get()
        else {
            return XCTFail("expected a ready plan")
        }
        _ = fixture.manager.removeWindow(pid: fixture.token(3).pid, windowId: fixture.token(3).windowId)

        let response = executor(fixture).response(for: fixture.controller.applyLayoutRecipe(plan), id: "stale")

        XCTAssertEqual(response.code, .staleWindowId)
        guard case let .windowRecipeApply(result)? = response.result?.payload else {
            return XCTFail("expected an apply result")
        }
        XCTAssertEqual(result.reason, .windowRefused)
        XCTAssertEqual(result.windows.map(\.status), [.blocked, .blocked, .stale])
        XCTAssertEqual(result.windows.last?.reason, .notFound)
        XCTAssertEqual(result.steps, [])
        XCTAssertEqual(fixture.layout(active), [[1], [11]])
    }

    private func makeFixture() throws -> NiriGatherFixture {
        let monitor = NiriGatherFixture.monitor(displayId: 76_201)
        let fixture = try NiriGatherFixture(
            prefix: "OmniWMLayoutRecipeExecutor",
            monitors: [monitor],
            workspaces: [.init(name: "1"), .init(name: "2")]
        )
        XCTAssertTrue(fixture.manager.setActiveWorkspace(fixture.workspace("1"), on: monitor.id))
        fixture.manager.setInteractionMonitor(monitor.id)
        fixture.controller.settings.savedWindowGroups = [
            SavedWindowGroup(name: "Browsers", scope: .allWorkspaces, include: [.init(bundleId: "com.example.browser")])
        ]
        return fixture
    }

    private func executor(_ fixture: NiriGatherFixture) -> IPCWindowRecipeRequestExecutor {
        IPCWindowRecipeRequestExecutor(controller: fixture.controller, sessionToken: sessionToken, reader: reader())
    }

    private func reader() -> SavedWindowGroupSnapshotReader {
        SavedWindowGroupSnapshotReader(
            applicationInfo: { pid in
                let bundle = pid < 73_010 ? "com.example.browser" : "com.example.other"
                return AppInfoCache.AppInfo(name: bundle, bundleId: bundle, icon: nil, activationPolicy: .regular)
            },
            windowFacts: { _, _ in nil }
        )
    }

    private func opaqueID(_ token: WindowToken) -> String {
        IPCWindowOpaqueID.encode(token: token, sessionToken: sessionToken)
    }
}
