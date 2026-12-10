// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
import OmniWMIPC

enum CLIWindowRecipeRenderer {
    static func formatted(_ payload: IPCResult.Payload, format: CLIOutputFormat) -> String {
        switch payload {
        case let .windowRecipes(recipes):
            formattedDefinitions(recipes.recipes, format: format)
        case let .windowRecipe(definition):
            formattedDefinitions([definition], format: format)
        case let .windowRecipeApply(result):
            formattedApply(result, format: format)
        default:
            ""
        }
    }

    static func formattedDefinitions(_ recipes: [IPCWindowRecipeDefinition], format: CLIOutputFormat) -> String {
        guard !recipes.isEmpty else { return "no layout recipes" }
        let rows = recipes.map { recipe in
            [
                recipe.name,
                recipe.group,
                recipe.action.rawValue,
                optionsDescription(recipe),
                focusDescription(recipe),
                recipe.issues.isEmpty ? "valid" : recipe.issues.map(issueDescription).joined(separator: ", ")
            ]
        }
        return CLITableRenderer.formatRows(
            headers: ["RECIPE", "GROUP", "ACTION", "OPTIONS", "FOCUS", "DEFINITION"],
            rows: rows,
            format: format
        )
    }

    static func formattedApply(_ result: IPCWindowRecipeApplyResult, format: CLIOutputFormat) -> String {
        var summary = "recipe \(result.recipe) (\(result.action.rawValue) \(result.group)): \(result.outcome.rawValue)"
        if let reason = result.reason { summary += " (\(reason.rawValue))" }
        if let failedStep = result.failedStep { summary += ", failed step: \(failedStep.rawValue)" }
        if let workspace = result.workspace { summary += " on \(workspace.displayName)" }
        var sections = [summary]
        if !result.windows.isEmpty {
            sections.append(CLITableRenderer.formatRows(
                headers: ["ID", "STATUS", "REASON"],
                rows: result.windows.map { [$0.windowId, $0.status.rawValue, $0.reason?.rawValue ?? "-"] },
                format: format
            ))
        }
        if !result.steps.isEmpty {
            sections.append(CLITableRenderer.formatRows(
                headers: ["STEP", "STATUS"],
                rows: result.steps.map { [$0.step.rawValue, $0.status.rawValue] },
                format: format
            ))
        }
        return sections.joined(separator: "\n\n")
    }

    private static func optionsDescription(_ recipe: IPCWindowRecipeDefinition) -> String {
        var parts: [String] = []
        if let width = recipe.columnWidth { parts.append("width \(width)") }
        if let fullSpan = recipe.fullSpan { parts.append(fullSpan ? "full span" : "no full span") }
        if let tabbed = recipe.tabbed { parts.append(tabbed ? "tabbed" : "not tabbed") }
        return parts.isEmpty ? "-" : parts.joined(separator: ", ")
    }

    private static func focusDescription(_ recipe: IPCWindowRecipeDefinition) -> String {
        guard recipe.focus == .mark else { return recipe.focus.rawValue }
        return "mark \(recipe.focusMark ?? "-")"
    }

    private static func issueDescription(_ issue: IPCWindowRecipeIssue) -> String {
        issue.option.map { "\(issue.code.rawValue) \($0.rawValue)" } ?? issue.code.rawValue
    }
}
