// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

extension CommandPalettePresentation {
    static func recipeSummary(_ recipe: SavedLayoutRecipe) -> String {
        var parts = [recipe.action == .gatherColumn ? "Gather into one column" : "Summon to this workspace"]
        if let width = recipe.columnWidth {
            parts.append(
                SavedLayoutRecipe.columnWidthRange.contains(width)
                    ? "width \(Int((width * 100).rounded()))%"
                    : recipeIssueDescription(.invalidColumnWidth)
            )
        }
        if let fullSpan = recipe.fullSpan { parts.append(fullSpan ? "full span" : "no full span") }
        if let tabbed = recipe.tabbed { parts.append(tabbed ? "tabbed" : "not tabbed") }
        switch recipe.focus {
        case .firstMember:
            parts.append("focus first window")
        case .mark:
            parts.append("focus mark \(recipe.focusMark ?? "")")
        case .keep:
            break
        }
        return parts.joined(separator: " · ")
    }

    static func recipeOutcomeSummary(_ outcome: Result<LayoutRecipeApplication, LayoutRecipeFailure>) -> String {
        switch outcome {
        case let .success(application):
            switch application.outcome {
            case .applied:
                "Applied"
            case .unchanged:
                "Already applied: nothing changed"
            case let .partial(step):
                "Partly applied: \(recipeStepDescription(step).lowercased()) failed"
            case let .refused(refusal):
                "Not applied: " + recipeRefusalDescription(refusal)
            }
        case .failure(.invalidName):
            "Invalid recipe name"
        case .failure(.unknownRecipe):
            "This recipe is no longer in settings"
        case .failure(.invalidDefinition):
            "Invalid definition: fix it in settings.luau"
        }
    }

    static func recipeRefusalDescription(_ refusal: LayoutRecipeRefusal) -> String {
        switch refusal {
        case .groupScopeUnavailable:
            "the group's active workspace is unavailable"
        case .noMatch:
            "no windows match the group"
        case .incomplete:
            "some windows could not be read or are gone"
        case .focusMarkUnresolved:
            "the focus mark is not set"
        case .focusMarkNotMember:
            "the focus mark is not on a window in the group"
        case .destinationUnavailable:
            "there is no current workspace"
        case .unsupportedLayout:
            "the current workspace does not use the Niri layout"
        case .windowsRefused:
            "some windows cannot be moved"
        case .doesNotFit:
            "the windows do not fit in one column"
        case .noAnchor:
            "focus a managed window on this workspace first"
        }
    }

    static func recipeStepDescription(_ step: LayoutRecipeStep) -> String {
        switch step {
        case .gather: "Gather"
        case .summon: "Summon"
        case .columnWidth: "Column width"
        case .fullSpan: "Full span"
        case .tabbed: "Tabbed"
        case .focus: "Focus"
        }
    }

    static func recipeStepStatusDescription(_ status: LayoutRecipeStepStatus) -> String {
        switch status {
        case .applied: "Applied"
        case .unchanged: "Unchanged"
        case .failed: "Failed"
        case .skipped: "Skipped"
        }
    }

    static func recipeWindowStatusDescription(_ status: LayoutRecipeWindowStatus) -> String {
        switch status {
        case .moved: "Moved"
        case .unchanged: "Unchanged"
        case let .refused(issue): "Refused: " + recipeWindowIssueDescription(issue)
        case .unresolved: "Unresolved"
        case .stale: "Gone"
        case .blocked: "Not moved"
        case .failed: "Failed"
        case .skipped: "Skipped"
        }
    }

    static func recipeWindowIssueDescription(_ issue: NiriGatherWindowIssue) -> String {
        switch issue {
        case .notFound: "gone"
        case .outsideReach: "outside the group's workspace"
        case .scratchpad: "in a scratchpad"
        case .nativeFullscreen: "native fullscreen"
        case .appHidden: "app hidden"
        case .minimized: "minimized"
        case .nativeWithdrawn: "withdrawn"
        case .floating: "floating"
        case .unsupportedLayout: "not in a Niri workspace"
        case .layoutConflict: "layout changed"
        case .layoutFullscreen: "fullscreen"
        }
    }

    static func recipeWindowStatusIsProblem(_ status: LayoutRecipeWindowStatus) -> Bool {
        switch status {
        case .refused,
             .unresolved,
             .stale,
             .failed:
            true
        case .moved,
             .unchanged,
             .blocked,
             .skipped:
            false
        }
    }

    static func recipeIssueDescription(_ issue: SavedLayoutRecipeDefinitionIssue) -> String {
        switch issue {
        case .invalidName:
            "The name is empty or contains control characters."
        case .duplicateName:
            "Another recipe uses the same name."
        case .duplicateID:
            "Another recipe uses the same ID."
        case .unknownGroup:
            "No saved window group has this name."
        case .invalidGroup:
            "The saved window group has an invalid definition."
        case .invalidColumnWidth:
            "columnWidth must be between 0.05 and 1."
        case .conflictingSpan:
            "columnWidth and fullSpan = true cannot be combined."
        case let .unsupportedOption(option):
            "A summon recipe cannot set \(option.rawValue)."
        case .missingFocusMark:
            "focus = \"mark\" needs a focusMark name."
        case .unexpectedFocusMark:
            "focusMark is only used with focus = \"mark\"."
        }
    }
}
