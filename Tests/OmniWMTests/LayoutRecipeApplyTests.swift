// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation
@testable import OmniWM
import XCTest

@MainActor
final class LayoutRecipeApplyTests: XCTestCase {
    private static let browserBundle = "com.example.browser"

    func testPlannerOrdersMembersAndResolvesFocusTargets() {
        let workspace = UUID()
        let one = WindowToken(pid: 1, windowId: 11)
        let two = WindowToken(pid: 2, windowId: 22)
        let outsider = WindowToken(pid: 3, windowId: 33)
        let resolution = resolution(members: [one, two], workspace: workspace)

        guard case let .ready(first) = LayoutRecipePlanner.plan(
            recipe(focus: .firstMember),
            resolution: resolution,
            markLookup: { _ in nil }
        ) else {
            return XCTFail("expected a ready plan")
        }
        XCTAssertEqual(first.members, [one, two])
        XCTAssertEqual(first.focusToken, one)
        XCTAssertEqual(first.followUpSteps, [.focus])

        guard case let .ready(marked) = LayoutRecipePlanner.plan(
            recipe(columnWidth: 0.5, tabbed: true, focus: .mark, focusMark: "docs"),
            resolution: resolution,
            markLookup: { $0 == "docs" ? two : nil }
        ) else {
            return XCTFail("expected a ready plan")
        }
        XCTAssertEqual(marked.focusToken, two)
        XCTAssertEqual(marked.followUpSteps, [.columnWidth, .tabbed, .focus])

        guard case let .ready(kept) = LayoutRecipePlanner.plan(
            recipe(fullSpan: true),
            resolution: resolution,
            markLookup: { _ in nil }
        ) else {
            return XCTFail("expected a ready plan")
        }
        XCTAssertNil(kept.focusToken)
        XCTAssertEqual(kept.followUpSteps, [.fullSpan])

        let unknownMark = LayoutRecipePlanner.plan(
            recipe(focus: .mark, focusMark: "docs"),
            resolution: resolution,
            markLookup: { _ in nil }
        )
        XCTAssertEqual(refusal(unknownMark), .focusMarkUnresolved)

        let outsideMark = LayoutRecipePlanner.plan(
            recipe(focus: .mark, focusMark: "docs"),
            resolution: resolution,
            markLookup: { _ in outsider }
        )
        XCTAssertEqual(refusal(outsideMark), .focusMarkNotMember)
        guard case let .refused(application) = outsideMark else { return XCTFail("expected refusal") }
        XCTAssertEqual(application.windows.map(\.status), [.blocked, .blocked])
        XCTAssertEqual(application.steps, [])
    }

    func testPlannerRefusesNoMatchAndIncompleteResolutions() {
        let workspace = UUID()
        let member = WindowToken(pid: 1, windowId: 11)
        let unresolved = WindowToken(pid: 2, windowId: 22)
        let stale = WindowToken(pid: 3, windowId: 33)

        let empty = LayoutRecipePlanner.plan(
            recipe(),
            resolution: resolution(members: [], workspace: workspace),
            markLookup: { _ in nil }
        )
        XCTAssertEqual(refusal(empty), .noMatch)

        let incomplete = LayoutRecipePlanner.plan(
            recipe(),
            resolution: resolution(members: [member], workspace: workspace, unresolved: [unresolved], stale: [stale]),
            markLookup: { _ in nil }
        )
        XCTAssertEqual(refusal(incomplete), .incomplete)
        guard case let .refused(application) = incomplete else { return XCTFail("expected refusal") }
        XCTAssertEqual(application.windows, [
            .init(token: member, status: .blocked),
            .init(token: unresolved, status: .unresolved),
            .init(token: stale, status: .stale)
        ])
    }

    func testGatherRecipeFormsOneColumnAndAppliesFollowUpSteps() async throws {
        let fixture = try makeFixture()
        let active = fixture.workspace("1")
        fixture.add([1, 11], to: active)
        fixture.add([2], to: fixture.workspace("2"))
        fixture.add([3], to: fixture.workspace("3"))
        _ = fixture.manager.setManagedFocus(fixture.token(11), in: active, onMonitor: fixture.monitors[0].id)
        await WindowAdmissionTestSupport.drainLayoutRefreshes(fixture.controller)
        fixture.select(11, in: active)
        fixture.controller.settings.savedWindowGroups = [browsers(scope: .allWorkspaces)]
        fixture.controller.settings.layoutRecipes = [
            SavedLayoutRecipe(
                name: "Research",
                group: "Browsers",
                action: .gatherColumn,
                columnWidth: 0.5,
                tabbed: true,
                focus: .firstMember
            )
        ]

        let application = try fixture.controller.applyLayoutRecipe(named: "Research", reader: reader()).get()

        XCTAssertEqual(application.outcome, .applied)
        XCTAssertEqual(application.workspaceId, active)
        XCTAssertEqual(application.windows.map(\.token), [1, 2, 3].map(fixture.token))
        XCTAssertEqual(application.windows.map(\.status), [.moved, .moved, .moved])
        XCTAssertEqual(application.steps, [
            .init(step: .gather, status: .applied),
            .init(step: .columnWidth, status: .applied),
            .init(step: .tabbed, status: .applied),
            .init(step: .focus, status: .applied)
        ])
        XCTAssertEqual(fixture.layout(active), [[11], [1, 2, 3]])
        let column = try XCTUnwrap(fixture.node(1, in: active).flatMap {
            fixture.engine.findColumn(containing: $0, in: active)
        })
        XCTAssertTrue(column.isTabbed)
        XCTAssertEqual(fixture.manager.workspace(for: fixture.token(2)), active)

        await WindowAdmissionTestSupport.drainLayoutRefreshes(fixture.controller)
        let repeated = try fixture.controller.applyLayoutRecipe(named: "Research", reader: reader()).get()
        XCTAssertEqual(repeated.steps.first, .init(step: .gather, status: .unchanged))
        XCTAssertEqual(repeated.steps.first { $0.step == .tabbed }?.status, .unchanged)
        XCTAssertEqual(repeated.windows.map(\.status), [.unchanged, .unchanged, .unchanged])
    }

    func testFullSpanStepComparesTheAxisItToggles() async throws {
        let fixture = try makeFixture()
        let active = fixture.workspace("1")
        fixture.add([1, 11], to: active)
        fixture.add([2], to: fixture.workspace("2"))
        _ = fixture.manager.setManagedFocus(fixture.token(11), in: active, onMonitor: fixture.monitors[0].id)
        await WindowAdmissionTestSupport.drainLayoutRefreshes(fixture.controller)
        fixture.select(11, in: active)
        fixture.controller.settings.savedWindowGroups = [browsers(scope: .allWorkspaces)]
        fixture.controller.settings.layoutRecipes = [
            SavedLayoutRecipe(name: "Gather", group: "Browsers", action: .gatherColumn),
            SavedLayoutRecipe(name: "Wide", group: "Browsers", action: .gatherColumn, fullSpan: true)
        ]
        XCTAssertEqual(
            try fixture.controller.applyLayoutRecipe(named: "Gather", reader: reader()).get().outcome,
            .applied
        )
        await WindowAdmissionTestSupport.drainLayoutRefreshes(fixture.controller)
        let column = try XCTUnwrap(fixture.node(1, in: active).flatMap {
            fixture.engine.findColumn(containing: $0, in: active)
        })
        column.isFullHeight = true

        let application = try fixture.controller.applyLayoutRecipe(named: "Wide", reader: reader()).get()

        XCTAssertEqual(application.steps.first { $0.step == .fullSpan }?.status, .applied)
        XCTAssertTrue(column.isFullWidth)
    }

    func testStaleOrIneligibleTokenIsRefusedBeforeAnyChange() async throws {
        let fixture = try makeFixture()
        let active = fixture.workspace("1")
        fixture.add([1, 11], to: active)
        fixture.add([2], to: fixture.workspace("2"))
        fixture.add([3], to: fixture.workspace("3"))
        await WindowAdmissionTestSupport.drainLayoutRefreshes(fixture.controller)
        fixture.controller.settings.savedWindowGroups = [browsers(scope: .allWorkspaces)]
        fixture.controller.settings.layoutRecipes = [
            SavedLayoutRecipe(name: "Research", group: "Browsers", action: .gatherColumn, tabbed: true)
        ]

        guard case let .ready(plan) = try fixture.controller.planLayoutRecipe(named: "Research", reader: reader()).get()
        else {
            return XCTFail("expected a ready plan")
        }
        XCTAssertEqual(plan.members, [1, 2, 3].map(fixture.token))
        _ = fixture.manager.removeWindow(pid: fixture.token(2).pid, windowId: fixture.token(2).windowId)
        XCTAssertTrue(fixture.manager.setWindowMinimized(true, token: fixture.token(3)))
        let layouts = ["1", "2", "3"].map { fixture.layout(fixture.workspace($0)) }
        let worldSeq = fixture.manager.worldSeq

        let application = fixture.controller.applyLayoutRecipe(plan)

        XCTAssertEqual(application.outcome, .refused(.windowsRefused))
        XCTAssertEqual(application.windows.map(\.status), [.blocked, .stale, .refused(.minimized)])
        XCTAssertEqual(application.steps, [])
        XCTAssertEqual(fixture.manager.worldSeq, worldSeq)
        XCTAssertEqual(["1", "2", "3"].map { fixture.layout(fixture.workspace($0)) }, layouts)
    }

    func testNoMatchAndIncompleteGroupsChangeNothing() async throws {
        let fixture = try makeFixture()
        let active = fixture.workspace("1")
        fixture.add([1, 11], to: active)
        fixture.add([2], to: fixture.workspace("2"))
        await WindowAdmissionTestSupport.drainLayoutRefreshes(fixture.controller)
        fixture.controller.settings.savedWindowGroups = [
            browsers(scope: .allWorkspaces),
            SavedWindowGroup(name: "Nothing", scope: .allWorkspaces, include: [.init(bundleId: "com.example.none")])
        ]
        fixture.controller.settings.layoutRecipes = [
            SavedLayoutRecipe(name: "Empty", group: "Nothing", action: .gatherColumn),
            SavedLayoutRecipe(name: "Research", group: "Browsers", action: .summon)
        ]
        let layouts = ["1", "2"].map { fixture.layout(fixture.workspace($0)) }
        let worldSeq = fixture.manager.worldSeq

        let empty = try fixture.controller.applyLayoutRecipe(named: "Empty", reader: reader()).get()
        XCTAssertEqual(empty.outcome, .refused(.noMatch))

        let partialReader = SavedWindowGroupSnapshotReader(
            applicationInfo: { pid in pid == fixture.token(2).pid ? nil : Self.appInfo(fixture, pid) },
            windowFacts: { _, _ in nil }
        )
        let incomplete = try fixture.controller.applyLayoutRecipe(named: "Research", reader: partialReader).get()
        XCTAssertEqual(incomplete.outcome, .refused(.incomplete))
        XCTAssertEqual(incomplete.windows, [
            .init(token: fixture.token(1), status: .blocked),
            .init(token: fixture.token(2), status: .unresolved)
        ])
        XCTAssertEqual(fixture.manager.worldSeq, worldSeq)
        XCTAssertEqual(["1", "2"].map { fixture.layout(fixture.workspace($0)) }, layouts)

        XCTAssertEqual(fixture.controller.applyLayoutRecipe(named: "Missing").failure, .unknownRecipe)
        XCTAssertEqual(fixture.controller.applyLayoutRecipe(named: " ").failure, .invalidName)
    }

    func testWindowWithAQueuedCloseIsRefusedBeforeAnyChange() async throws {
        let fixture = try makeFixture()
        let active = fixture.workspace("1")
        let closing = fixture.workspace("2")
        fixture.add([1, 11], to: active)
        fixture.add([2], to: closing)
        await WindowAdmissionTestSupport.drainLayoutRefreshes(fixture.controller)
        fixture.controller.settings.savedWindowGroups = [browsers(scope: .allWorkspaces)]
        fixture.controller.settings.layoutRecipes = [
            SavedLayoutRecipe(name: "Research", group: "Browsers", action: .summon)
        ]
        let handler = fixture.controller.axEventHandler
        handler.enqueueManagedReplacementDestroy(.init(
            token: fixture.token(2),
            replacementMetadata: ManagedReplacementMetadata(
                bundleId: Self.browserBundle,
                workspaceId: closing,
                mode: .tiling,
                role: kAXWindowRole as String,
                subrole: kAXStandardWindowSubrole as String,
                title: nil,
                windowLevel: 0,
                parentWindowId: nil,
                frame: CGRect(x: 0, y: 0, width: 800, height: 600)
            ),
            evidence: .windowClosed
        ))
        XCTAssertTrue(handler.hasPendingWindowClose(fixture.token(2), workspaceId: closing))
        let layouts = ["1", "2"].map { fixture.layout(fixture.workspace($0)) }
        let worldSeq = fixture.manager.worldSeq

        let application = try fixture.controller.applyLayoutRecipe(named: "Research", reader: reader()).get()

        XCTAssertEqual(application.outcome, .refused(.incomplete))
        XCTAssertEqual(application.windows, [
            .init(token: fixture.token(1), status: .blocked),
            .init(token: fixture.token(2), status: .stale)
        ])
        XCTAssertEqual(application.steps, [])
        XCTAssertEqual(fixture.manager.worldSeq, worldSeq)
        XCTAssertEqual(["1", "2"].map { fixture.layout(fixture.workspace($0)) }, layouts)
    }

    func testSummonRecipeBringsMembersToTheActiveWorkspaceInOrder() async throws {
        let fixture = try makeFixture()
        let active = fixture.workspace("1")
        fixture.add([11], to: active)
        fixture.add([1], to: fixture.workspace("2"))
        fixture.add([2], to: fixture.workspace("3"))
        _ = fixture.manager.setManagedFocus(fixture.token(11), in: active, onMonitor: fixture.monitors[0].id)
        await WindowAdmissionTestSupport.drainLayoutRefreshes(fixture.controller)
        fixture.select(11, in: active)
        fixture.controller.settings.savedWindowGroups = [browsers(scope: .allWorkspaces)]
        fixture.controller.settings.layoutRecipes = [
            SavedLayoutRecipe(name: "Bring", group: "Browsers", action: .summon, focus: .firstMember)
        ]

        let application = try fixture.controller.applyLayoutRecipe(named: "Bring", reader: reader()).get()

        XCTAssertEqual(application.outcome, .applied)
        XCTAssertEqual(application.workspaceId, active)
        XCTAssertEqual(application.windows.map(\.status), [.moved, .moved])
        XCTAssertEqual(application.steps, [
            .init(step: .summon, status: .applied),
            .init(step: .focus, status: .applied)
        ])
        XCTAssertEqual(fixture.manager.workspace(for: fixture.token(1)), active)
        XCTAssertEqual(fixture.manager.workspace(for: fixture.token(2)), active)
        XCTAssertEqual(fixture.layout(active), [[11], [1], [2]])
    }

    func testSummonRefusesEveryMemberBeforeMovingAny() async throws {
        let fixture = try makeFixture()
        let active = fixture.workspace("1")
        fixture.add([11], to: active)
        fixture.add([1], to: fixture.workspace("2"))
        fixture.add([2], to: fixture.workspace("3"))
        _ = fixture.manager.setManagedFocus(fixture.token(11), in: active, onMonitor: fixture.monitors[0].id)
        await WindowAdmissionTestSupport.drainLayoutRefreshes(fixture.controller)
        fixture.select(11, in: active)
        XCTAssertTrue(fixture.manager.setWindowMode(.floating, for: fixture.token(2)))
        fixture.controller.settings.savedWindowGroups = [browsers(scope: .allWorkspaces)]
        fixture.controller.settings.layoutRecipes = [
            SavedLayoutRecipe(name: "Bring", group: "Browsers", action: .summon)
        ]
        let layouts = ["1", "2", "3"].map { fixture.layout(fixture.workspace($0)) }

        let application = try fixture.controller.applyLayoutRecipe(named: "Bring", reader: reader()).get()

        XCTAssertEqual(application.outcome, .refused(.windowsRefused))
        XCTAssertEqual(application.windows.map(\.status), [.blocked, .refused(.floating)])
        XCTAssertEqual(["1", "2", "3"].map { fixture.layout(fixture.workspace($0)) }, layouts)
        XCTAssertEqual(fixture.manager.workspace(for: fixture.token(1)), fixture.workspace("2"))
    }

    func testSummonLeavesLocalMembersInPlaceAndInsertsBesideTheFocusedWindow() async throws {
        let fixture = try makeFixture()
        let active = fixture.workspace("1")
        fixture.add([11, 1], to: active)
        fixture.add([2], to: fixture.workspace("2"))
        _ = fixture.manager.setManagedFocus(fixture.token(11), in: active, onMonitor: fixture.monitors[0].id)
        await WindowAdmissionTestSupport.drainLayoutRefreshes(fixture.controller)
        fixture.select(11, in: active)
        fixture.controller.settings.savedWindowGroups = [browsers(scope: .allWorkspaces)]
        fixture.controller.settings.layoutRecipes = [
            SavedLayoutRecipe(name: "Bring", group: "Browsers", action: .summon)
        ]

        let application = try fixture.controller.applyLayoutRecipe(named: "Bring", reader: reader()).get()

        XCTAssertEqual(application.outcome, .applied)
        XCTAssertEqual(application.windows.map(\.status), [.unchanged, .moved])
        XCTAssertEqual(fixture.layout(active), [[11], [2], [1]])
    }

    func testSummonIgnoresAFloatingMemberAlreadyOnTheWorkspace() async throws {
        let fixture = try makeFixture()
        let active = fixture.workspace("1")
        fixture.add([11, 1], to: active)
        fixture.add([2], to: fixture.workspace("2"))
        _ = fixture.manager.setManagedFocus(fixture.token(11), in: active, onMonitor: fixture.monitors[0].id)
        await WindowAdmissionTestSupport.drainLayoutRefreshes(fixture.controller)
        fixture.select(11, in: active)
        XCTAssertTrue(fixture.manager.setWindowMode(.floating, for: fixture.token(1)))
        fixture.controller.settings.savedWindowGroups = [browsers(scope: .allWorkspaces)]
        fixture.controller.settings.layoutRecipes = [
            SavedLayoutRecipe(name: "Bring", group: "Browsers", action: .summon)
        ]

        let application = try fixture.controller.applyLayoutRecipe(named: "Bring", reader: reader()).get()

        XCTAssertEqual(application.outcome, .applied)
        XCTAssertEqual(application.windows.map(\.status), [.unchanged, .moved])
        XCTAssertEqual(fixture.manager.workspace(for: fixture.token(2)), active)
    }

    func testSummonRecipeFocusesOnlyTheRecipeTargetAfterAllMoves() async throws {
        for layoutType in [LayoutType.niri, .dwindle] {
            let fixture = try makeFixture(activeLayout: layoutType)
            let active = fixture.workspace("1")
            fixture.add([11], to: active)
            fixture.add([1], to: fixture.workspace("2"))
            fixture.add([2], to: fixture.workspace("3"))
            _ = fixture.manager.setManagedFocus(fixture.token(11), in: active, onMonitor: fixture.monitors[0].id)
            await WindowAdmissionTestSupport.drainLayoutRefreshes(fixture.controller)
            if layoutType == .niri { fixture.select(11, in: active) }
            fixture.controller.settings.savedWindowGroups = [browsers(scope: .allWorkspaces)]
            fixture.controller.settings.layoutRecipes = [
                SavedLayoutRecipe(name: "Bring", group: "Browsers", action: .summon, focus: .firstMember)
            ]
            fixture.focusRecorder.operations = []

            let application = try fixture.controller.applyLayoutRecipe(named: "Bring", reader: reader()).get()
            await WindowAdmissionTestSupport.drainLayoutRefreshes(fixture.controller)

            XCTAssertEqual(application.outcome, .applied, "\(layoutType)")
            let focused = fixture.focusRecorder.operations.filter { $0.contains("ocusSpecificWindow") }
            XCTAssertFalse(focused.isEmpty, "\(layoutType)")
            XCTAssertTrue(
                focused.allSatisfy { $0.hasSuffix(" \(fixture.token(1).windowId)") },
                "\(layoutType): \(focused)"
            )
        }
    }

    private func makeFixture(activeLayout: LayoutType = .niri) throws -> NiriGatherFixture {
        let monitor = NiriGatherFixture.monitor(displayId: 76_101)
        let fixture = try NiriGatherFixture(
            prefix: "OmniWMLayoutRecipe",
            monitors: [monitor],
            workspaces: [.init(name: "1", layoutType: activeLayout), .init(name: "2"), .init(name: "3")]
        )
        XCTAssertTrue(fixture.manager.setActiveWorkspace(fixture.workspace("1"), on: monitor.id))
        fixture.manager.setInteractionMonitor(monitor.id)
        return fixture
    }

    private func reader() -> SavedWindowGroupSnapshotReader {
        SavedWindowGroupSnapshotReader(
            applicationInfo: { pid in
                let bundle = pid < 73_010 ? Self.browserBundle : "com.example.other"
                return AppInfoCache.AppInfo(name: bundle, bundleId: bundle, icon: nil, activationPolicy: .regular)
            },
            windowFacts: { _, _ in nil }
        )
    }

    private static func appInfo(_ fixture: NiriGatherFixture, _ pid: pid_t) -> AppInfoCache.AppInfo? {
        let bundle = pid < 73_010 ? browserBundle : "com.example.other"
        return AppInfoCache.AppInfo(name: bundle, bundleId: bundle, icon: nil, activationPolicy: .regular)
    }

    private func browsers(scope: SavedWindowGroupScope) -> SavedWindowGroup {
        SavedWindowGroup(name: "Browsers", scope: scope, include: [.init(bundleId: Self.browserBundle)])
    }

    private func recipe(
        columnWidth: Double? = nil,
        fullSpan: Bool? = nil,
        tabbed: Bool? = nil,
        focus: SavedLayoutRecipeFocus = .keep,
        focusMark: String? = nil
    ) -> SavedLayoutRecipe {
        SavedLayoutRecipe(
            name: "Recipe",
            group: "Browsers",
            action: .gatherColumn,
            columnWidth: columnWidth,
            fullSpan: fullSpan,
            tabbed: tabbed,
            focus: focus,
            focusMark: focusMark
        )
    }

    private func resolution(
        members: [WindowToken],
        workspace: WorkspaceDescriptor.ID,
        unresolved: [WindowToken] = [],
        stale: [WindowToken] = []
    ) -> SavedWindowGroupResolution {
        SavedWindowGroupResolution(
            group: browsers(scope: .allWorkspaces),
            scope: .allWorkspaces,
            members: members.map {
                .init(token: $0, workspaceId: workspace, isAppHidden: false, clauseIndex: 0, unresolvedClauses: [])
            },
            unresolved: unresolved.map {
                .init(
                    token: $0,
                    workspaceId: workspace,
                    isAppHidden: false,
                    clauses: [.init(clause: .init(kind: .include, index: 0), facts: [.application])]
                )
            },
            stale: stale
        )
    }

    private func refusal(_ planning: LayoutRecipePlanning) -> LayoutRecipeRefusal? {
        guard case let .refused(application) = planning, case let .refused(reason) = application.outcome else {
            return nil
        }
        return reason
    }
}

private extension Result {
    var failure: Failure? {
        guard case let .failure(error) = self else { return nil }
        return error
    }
}
