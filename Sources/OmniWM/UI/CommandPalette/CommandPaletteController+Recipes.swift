// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Observation

@MainActor
@Observable
final class CommandPaletteRecipeBrowser {
    private(set) var items: [CommandPaletteRecipeItem] = []
    private(set) var result: CommandPaletteRecipeResult?

    func load(_ catalog: SavedLayoutRecipeCatalog) {
        items = catalog.entries.enumerated().map { index, entry in
            CommandPaletteRecipeItem(id: index, recipe: entry.recipe, issues: entry.issues)
        }
        result = nil
    }

    func record(_ result: CommandPaletteRecipeResult) {
        self.result = result
    }

    func clear() {
        items = []
        result = nil
    }
}

@MainActor
extension CommandPaletteController {
    var filteredRecipeItems: [CommandPaletteRecipeItem] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return recipeBrowser.items }
        return recipeBrowser.items.filter {
            $0.recipe.name.localizedCaseInsensitiveContains(query) || $0.recipe.group
                .localizedCaseInsensitiveContains(query)
        }
    }

    var selectedRecipeItem: CommandPaletteRecipeItem? {
        guard case let .recipe(id)? = selectedItemID else { return nil }
        return recipeBrowser.items.first { $0.id == id }
    }

    var selectedRecipeResult: CommandPaletteRecipeResult? {
        guard let result = recipeBrowser.result, selectedItemID == .recipe(result.itemID) else { return nil }
        return result
    }

    func loadSavedDefinitions(from wmController: WMController) {
        groupBrowser.load(wmController.savedWindowGroupCatalog)
        recipeBrowser.load(wmController.savedLayoutRecipeCatalog)
        resetChromeTabsSession()
    }

    func clearSavedDefinitions() {
        groupBrowser.clear()
        recipeBrowser.clear()
        resetChromeTabsSession()
    }

    func refreshRecipeItems() {
        if let wmController {
            recipeBrowser.load(wmController.savedLayoutRecipeCatalog)
        } else {
            recipeBrowser.clear()
        }
        updateSelectionAfterFilterChange()
    }

    func applySelectedRecipe() {
        guard let wmController, let item = selectedRecipeItem else { return }
        let outcome: Result<LayoutRecipeApplication, LayoutRecipeFailure>
        if item.issues.isEmpty {
            outcome = wmController.applyLayoutRecipe(
                named: item.recipe.name,
                reader: environment.savedWindowGroupReader(wmController)
            )
        } else {
            outcome = .failure(.invalidDefinition(item.recipe, item.issues))
        }
        if case let .success(application) = outcome,
           application.outcome == .applied || application.outcome == .unchanged
        {
            dismiss(reason: .selection)
            return
        }
        let reader = environment.savedWindowGroupReader(wmController)
        let application = try? outcome.get()
        let resolved: [any SavedWindowGroupResolvedWindow] =
            (application?.resolution?.members ?? []) + (application?.resolution?.unresolved ?? [])
        let captured = Dictionary(resolved.map { ($0.token, $0) }, uniquingKeysWith: { first, _ in first })
        let windows: [CommandPaletteRecipeWindow] = application?.windows.map { report in
            let token = report.token
            let resolved = captured[token]
            let identity: SavedWindowGroupCandidate.Application = resolved?.application
                ?? reader.applicationInfo(token.pid).map { .known(bundleId: $0.bundleId, name: $0.name) }
                ?? .unavailable
            return CommandPaletteRecipeWindow(
                id: token,
                appName: identity.name ?? "PID \(token.pid)",
                bundleIdentifier: identity.bundleId,
                title: SavedWindowGroupResolution.displayTitle(token, captured: resolved?.title),
                status: report.status
            )
        } ?? []
        recipeBrowser.record(CommandPaletteRecipeResult(itemID: item.id, outcome: outcome, windows: windows))
        actionFeedbackText = CommandPalettePresentation.recipeOutcomeSummary(outcome)
    }

    func recipeRows(into data: inout ShellCommandPaletteData, limit: Float) {
        let selectedID: Int? = if case let .recipe(id)? = selectedItemID { id } else { nil }
        var rows: [ShellCommandPaletteData.Row] = []
        var selectedIndex: Int?
        for item in filteredRecipeItems {
            var row = Self.recipeRow(item, key: shellRowKey(.recipe(item.id)))
            if item.id == selectedID {
                row.selected = true
                row.hint = selectedRecipeResult == nil ? "Apply" : "Apply again"
                row.hintShortcut = "↩"
                selectedIndex = rows.count
            }
            rows.append(row)
            if item.id == selectedID, let result = selectedRecipeResult {
                rows += Self.recipeDetailRows(item, result: result)
            }
        }
        let range = sliceRows(ids: rows.map(\.id), selectedIndex: selectedIndex, limit: limit, into: &data)
        data.rows.append(contentsOf: rows[range])
    }

    static func recipeRow(_ item: CommandPaletteRecipeItem, key: String) -> ShellCommandPaletteData.Row {
        var badges: [ShellCommandPaletteData.Badge] = []
        if !item.issues.isEmpty {
            badges.append(.init(text: "Invalid definition", tone: .danger, symbol: "exclamationmark.triangle.fill"))
        }
        badges.append(.init(text: item.recipe.group, tone: .neutral, symbol: CommandPaletteMode.groups.symbolName))
        return ShellCommandPaletteData.Row(
            id: key,
            kind: .command,
            title: item.recipe.name,
            subtitle: CommandPalettePresentation.recipeSummary(item.recipe),
            icon: .init(app: nil, pid: nil, symbol: CommandPaletteMode.recipes.symbolName),
            badges: badges,
            marks: [],
            hint: nil,
            hintShortcut: nil,
            selected: false,
            enabled: true
        )
    }

    static func recipeDetailRows(
        _ item: CommandPaletteRecipeItem,
        result: CommandPaletteRecipeResult
    ) -> [ShellCommandPaletteData.Row] {
        let prefix = "recipe-\(item.id)-"
        var rows = [recipeDetail(
            prefix + "status",
            kind: .heading,
            title: CommandPalettePresentation.recipeOutcomeSummary(result.outcome),
            subtitle: "",
            symbol: nil
        )]
        if case let .failure(.invalidDefinition(_, issues)) = result.outcome {
            rows += issues.enumerated().map { index, issue in
                recipeDetail(
                    prefix + "issue-\(index)",
                    title: CommandPalettePresentation.recipeIssueDescription(issue),
                    subtitle: "Definition issue",
                    symbol: "exclamationmark.triangle"
                )
            }
        }
        if case let .success(application) = result.outcome {
            rows += application.steps.map { report in
                recipeDetail(
                    prefix + "step-\(report.step.rawValue)",
                    title: CommandPalettePresentation.recipeStepDescription(report.step),
                    subtitle: CommandPalettePresentation.recipeStepStatusDescription(report.status),
                    symbol: report.status == .failed ? "xmark.circle" : "checkmark.circle"
                )
            }
        }
        rows += result.windows.map { window in
            ShellCommandPaletteData.Row(
                id: prefix + "window-" + shellRowID(window.id),
                kind: .window,
                title: window.title ?? window.appName,
                subtitle: window.appName,
                icon: .init(app: window.bundleIdentifier, pid: window.id.pid, symbol: nil),
                badges: [.init(
                    text: CommandPalettePresentation.recipeWindowStatusDescription(window.status),
                    tone: CommandPalettePresentation.recipeWindowStatusIsProblem(window.status) ? .danger : .neutral,
                    symbol: nil
                )],
                marks: [],
                hint: nil,
                hintShortcut: nil,
                selected: false,
                enabled: false
            )
        }
        return rows
    }

    private static func recipeDetail(
        _ id: String,
        kind: ShellCommandPaletteRowKind = .command,
        title: String,
        subtitle: String,
        symbol: String?
    ) -> ShellCommandPaletteData.Row {
        ShellCommandPaletteData.Row(
            id: id,
            kind: kind,
            title: title,
            subtitle: subtitle,
            icon: .init(app: nil, pid: nil, symbol: symbol),
            badges: [],
            marks: [],
            hint: nil,
            hintShortcut: nil,
            selected: false,
            enabled: false
        )
    }
}
