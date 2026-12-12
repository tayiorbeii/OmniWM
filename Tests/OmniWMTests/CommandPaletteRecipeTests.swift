// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation
@testable import OmniWM
import XCTest

@MainActor
final class CommandPaletteRecipeTests: XCTestCase {
    func testRecipesModeFollowsGroupsBeforeScripts() {
        XCTAssertEqual(CommandPaletteMode.allCases.dropLast().last, .recipes)
        XCTAssertEqual(CommandPalettePresentation.searchPlaceholder(for: .recipes), "Search layout recipes...")
        XCTAssertEqual(CommandPaletteSelectionID.recipe(0).mode, .recipes)
        XCTAssertEqual(CommandPalettePresentation.modeHint(for: .recipes), .init(title: "Recipes", shortcut: "⌘8"))
    }

    func testRecipeRowsListEveryRecipeFilterAndDescribeTheirAction() throws {
        let fixture = try makeFixture()
        fixture.controller.settings.layoutRecipes = [
            SavedLayoutRecipe(
                name: "Research",
                group: "Browsers",
                action: .gatherColumn,
                columnWidth: 0.5,
                tabbed: true,
                focus: .firstMember
            ),
            SavedLayoutRecipe(name: "Chat", group: "Browsers", action: .summon),
            SavedLayoutRecipe(name: "Broken", group: "Missing", action: .gatherColumn)
        ]
        let palette = palette(fixture)

        XCTAssertEqual(palette.recipeBrowser.items.map(\.recipe.name), ["Research", "Chat", "Broken"])
        XCTAssertEqual(palette.recipeBrowser.items.map(\.issues), [[], [], [.unknownGroup]])
        XCTAssertEqual(palette.currentSelectionList(), [.recipe(0), .recipe(1), .recipe(2)])
        XCTAssertEqual(palette.selectedItemID, .recipe(0))
        XCTAssertNil(palette.resolvedSelectionAction(for: .primary))

        let research = CommandPaletteController.recipeRow(palette.recipeBrowser.items[0], key: "r0")
        XCTAssertEqual(research.title, "Research")
        XCTAssertEqual(research.subtitle, "Gather into one column · width 50% · tabbed · focus first window")
        XCTAssertEqual(research.badges.map(\.text), ["Browsers"])
        XCTAssertTrue(research.enabled)
        let broken = CommandPaletteController.recipeRow(palette.recipeBrowser.items[2], key: "r2")
        XCTAssertEqual(broken.badges.map(\.text), ["Invalid definition", "Missing"])
        XCTAssertEqual(
            CommandPaletteController.recipeRow(palette.recipeBrowser.items[1], key: "r1").subtitle,
            "Summon to this workspace"
        )

        palette.searchText = "brok"
        XCTAssertEqual(palette.filteredRecipeItems.map(\.recipe.name), ["Broken"])
        XCTAssertEqual(palette.selectedItemID, .recipe(2))
        palette.searchText = "browsers"
        XCTAssertEqual(palette.filteredRecipeItems.map(\.recipe.name), ["Research", "Chat"])
    }

    func testRecipeRowsWithAnOutOfRangeWidthShowTheIssueInsteadOfAPercentage() throws {
        let fixture = try makeFixture()
        fixture.controller.settings.layoutRecipes = [1e20, -.infinity, .nan].map {
            SavedLayoutRecipe(name: "Wide", group: "Browsers", action: .gatherColumn, columnWidth: $0)
        }
        let palette = palette(fixture)

        for (index, item) in palette.recipeBrowser.items.enumerated() {
            XCTAssertEqual(
                CommandPaletteController.recipeRow(item, key: "r\(index)").subtitle,
                "Gather into one column · columnWidth must be between 0.05 and 1."
            )
        }
    }

    func testEnterAppliesTheSelectedRecipeThroughTheSharedApplyPath() async throws {
        let fixture = try makeFixture()
        let active = fixture.workspace("1")
        fixture.add([1, 11], to: active)
        fixture.add([2], to: fixture.workspace("2"))
        await WindowAdmissionTestSupport.drainLayoutRefreshes(fixture.controller)
        fixture.controller.settings.layoutRecipes = [
            SavedLayoutRecipe(name: "Research", group: "Browsers", action: .gatherColumn)
        ]
        let palette = palette(fixture)

        palette.applySelectedRecipe()

        XCTAssertEqual(fixture.layout(active), [[1, 2], [11]])
        XCTAssertNil(palette.selectedRecipeResult)
        XCTAssertNil(palette.actionFeedbackText)
    }

    func testRefusedAndInvalidRecipesStayOpenWithDiagnostics() async throws {
        let fixture = try makeFixture()
        let active = fixture.workspace("1")
        fixture.add([1, 11], to: active)
        XCTAssertTrue(fixture.manager.setWindowMinimized(true, token: fixture.token(1)))
        fixture.add([2], to: fixture.workspace("2"))
        await WindowAdmissionTestSupport.drainLayoutRefreshes(fixture.controller)
        fixture.controller.settings.layoutRecipes = [
            SavedLayoutRecipe(name: "Research", group: "Browsers", action: .gatherColumn, tabbed: true),
            SavedLayoutRecipe(name: "Broken", group: "Browsers", action: .summon, tabbed: true)
        ]
        let palette = palette(fixture)
        let layouts = ["1", "2"].map { fixture.layout(fixture.workspace($0)) }

        palette.applySelectedRecipe()

        let refused = try XCTUnwrap(palette.selectedRecipeResult)
        XCTAssertEqual(try refused.outcome.get().outcome, .refused(.windowsRefused))
        XCTAssertEqual(refused.windows.map(\.id), [1, 2].map(fixture.token))
        XCTAssertEqual(refused.windows.map(\.status), [.refused(.minimized), .blocked])
        XCTAssertEqual(palette.actionFeedbackText, "Not applied: some windows cannot be moved")
        let rows = CommandPaletteController.recipeDetailRows(palette.recipeBrowser.items[0], result: refused)
        XCTAssertEqual(rows.first?.title, "Not applied: some windows cannot be moved")
        XCTAssertEqual(rows.dropFirst().map { $0.badges.first?.text }, ["Refused: minimized", "Not moved"])
        XCTAssertEqual(["1", "2"].map { fixture.layout(fixture.workspace($0)) }, layouts)

        palette.selectedItemID = .recipe(1)
        palette.applySelectedRecipe()

        let invalid = try XCTUnwrap(palette.selectedRecipeResult)
        XCTAssertEqual(invalid.itemID, 1)
        XCTAssertEqual(palette.actionFeedbackText, "Invalid definition: fix it in settings.luau")
        let invalidRows = CommandPaletteController.recipeDetailRows(palette.recipeBrowser.items[1], result: invalid)
        XCTAssertEqual(invalidRows.map(\.title), [
            "Invalid definition: fix it in settings.luau",
            "A summon recipe cannot set tabbed."
        ])
        XCTAssertEqual(["1", "2"].map { fixture.layout(fixture.workspace($0)) }, layouts)
    }

    private func makeFixture() throws -> NiriGatherFixture {
        let monitor = NiriGatherFixture.monitor(displayId: 76_301)
        let fixture = try NiriGatherFixture(
            prefix: "OmniWMPaletteRecipe",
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

    private func palette(_ fixture: NiriGatherFixture) -> CommandPaletteController {
        var environment = CommandPaletteEnvironment()
        environment.savedWindowGroupReader = { _ in
            SavedWindowGroupSnapshotReader(
                applicationInfo: { pid in
                    let bundle = pid < 73_010 ? "com.example.browser" : "com.example.other"
                    return AppInfoCache.AppInfo(name: bundle, bundleId: bundle, icon: nil, activationPolicy: .regular)
                },
                windowFacts: { _, _ in nil }
            )
        }
        let palette = CommandPaletteController(
            motionPolicy: MotionPolicy(animationsEnabled: false),
            environment: environment
        )
        palette.wmController = fixture.controller
        palette.selectedMode = .recipes
        palette.refreshRecipeItems()
        return palette
    }
}
