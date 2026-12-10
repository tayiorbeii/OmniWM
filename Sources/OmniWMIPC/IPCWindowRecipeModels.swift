// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

public enum IPCWindowRecipeActionName: String, Codable, CaseIterable, Equatable, Sendable {
    case list
    case apply
}

public enum IPCWindowRecipeRequest: Equatable, Sendable {
    case list
    case apply(name: String)

    public var name: IPCWindowRecipeActionName {
        switch self {
        case .list:
            .list
        case .apply:
            .apply
        }
    }
}

extension IPCWindowRecipeRequest: Codable {
    private enum CodingKeys: String, CodingKey {
        case name
        case recipe
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let action = try container.decode(IPCWindowRecipeActionName.self, forKey: .name)
        let recipe = try container.decodeIfPresent(String.self, forKey: .recipe)

        switch action {
        case .list:
            guard recipe == nil else {
                throw DecodingError.dataCorruptedError(
                    forKey: .recipe,
                    in: container,
                    debugDescription: "list does not accept a recipe name"
                )
            }
            self = .list
        case .apply:
            guard let recipe else {
                throw DecodingError.keyNotFound(
                    CodingKeys.recipe,
                    .init(codingPath: container.codingPath, debugDescription: "apply requires a recipe name")
                )
            }
            self = .apply(name: recipe)
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(name, forKey: .name)
        if case let .apply(recipe) = self {
            try container.encode(recipe, forKey: .recipe)
        }
    }
}

public enum IPCWindowRecipeAction: String, Codable, Equatable, Sendable {
    case gatherColumn = "gather-column"
    case summon
}

public enum IPCWindowRecipeFocus: String, Codable, Equatable, Sendable {
    case firstMember = "first-member"
    case mark
    case keep
}

public enum IPCWindowRecipeIssueCode: String, Codable, Equatable, Sendable {
    case invalidName = "invalid-name"
    case duplicateName = "duplicate-name"
    case duplicateId = "duplicate-id"
    case unknownGroup = "unknown-group"
    case invalidGroup = "invalid-group"
    case invalidColumnWidth = "invalid-column-width"
    case conflictingSpan = "conflicting-span"
    case unsupportedOption = "unsupported-option"
    case missingFocusMark = "missing-focus-mark"
    case unexpectedFocusMark = "unexpected-focus-mark"
}

public enum IPCWindowRecipeOption: String, Codable, Equatable, Sendable {
    case columnWidth = "column-width"
    case fullSpan = "full-span"
    case tabbed
}

public struct IPCWindowRecipeIssue: Codable, Equatable, Sendable {
    public let code: IPCWindowRecipeIssueCode
    public let option: IPCWindowRecipeOption?

    public init(code: IPCWindowRecipeIssueCode, option: IPCWindowRecipeOption? = nil) {
        self.code = code
        self.option = option
    }
}

public struct IPCWindowRecipeDefinition: Codable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let group: String
    public let action: IPCWindowRecipeAction
    public let columnWidth: Double?
    public let fullSpan: Bool?
    public let tabbed: Bool?
    public let focus: IPCWindowRecipeFocus
    public let focusMark: String?
    public let issues: [IPCWindowRecipeIssue]

    public init(
        id: String,
        name: String,
        group: String,
        action: IPCWindowRecipeAction,
        columnWidth: Double? = nil,
        fullSpan: Bool? = nil,
        tabbed: Bool? = nil,
        focus: IPCWindowRecipeFocus,
        focusMark: String? = nil,
        issues: [IPCWindowRecipeIssue] = []
    ) {
        self.id = id
        self.name = name
        self.group = group
        self.action = action
        self.columnWidth = columnWidth
        self.fullSpan = fullSpan
        self.tabbed = tabbed
        self.focus = focus
        self.focusMark = focusMark
        self.issues = issues
    }
}

public struct IPCWindowRecipesResult: Codable, Equatable, Sendable {
    public let recipes: [IPCWindowRecipeDefinition]

    public init(recipes: [IPCWindowRecipeDefinition]) {
        self.recipes = recipes
    }
}

public enum IPCWindowRecipeOutcome: String, Codable, Equatable, Sendable {
    case applied
    case unchanged
    case partial
    case refused
}

public enum IPCWindowRecipeReason: String, Codable, Equatable, Sendable {
    case groupScopeUnavailable = "group-scope-unavailable"
    case noMatch = "no-match"
    case incomplete
    case focusMarkUnresolved = "focus-mark-unresolved"
    case focusMarkNotMember = "focus-mark-not-member"
    case destinationUnavailable = "destination-unavailable"
    case unsupportedLayout = "unsupported-layout"
    case windowRefused = "window-refused"
    case doesNotFit = "does-not-fit"
    case noAnchor = "no-anchor"
    case stepFailed = "step-failed"
}

public enum IPCWindowRecipeWindowStatus: String, Codable, Equatable, Sendable {
    case moved
    case unchanged
    case refused
    case unresolved
    case stale
    case blocked
    case failed
    case skipped
}

public struct IPCWindowRecipeWindowResult: Codable, Equatable, Sendable {
    public let windowId: String
    public let status: IPCWindowRecipeWindowStatus
    public let reason: IPCWindowGatherReason?

    public init(windowId: String, status: IPCWindowRecipeWindowStatus, reason: IPCWindowGatherReason? = nil) {
        self.windowId = windowId
        self.status = status
        self.reason = reason
    }
}

public enum IPCWindowRecipeStep: String, Codable, Equatable, Sendable {
    case gather
    case summon
    case columnWidth = "column-width"
    case fullSpan = "full-span"
    case tabbed
    case focus
}

public enum IPCWindowRecipeStepStatus: String, Codable, Equatable, Sendable {
    case applied
    case unchanged
    case failed
    case skipped
}

public struct IPCWindowRecipeStepResult: Codable, Equatable, Sendable {
    public let step: IPCWindowRecipeStep
    public let status: IPCWindowRecipeStepStatus

    public init(step: IPCWindowRecipeStep, status: IPCWindowRecipeStepStatus) {
        self.step = step
        self.status = status
    }
}

public struct IPCWindowRecipeApplyResult: Codable, Equatable, Sendable {
    public let recipe: String
    public let group: String
    public let action: IPCWindowRecipeAction
    public let outcome: IPCWindowRecipeOutcome
    public let reason: IPCWindowRecipeReason?
    public let failedStep: IPCWindowRecipeStep?
    public let groupStatus: IPCWindowGroupResolutionStatus?
    public let workspace: IPCWorkspaceRef?
    public let windows: [IPCWindowRecipeWindowResult]
    public let steps: [IPCWindowRecipeStepResult]

    public init(
        recipe: String,
        group: String,
        action: IPCWindowRecipeAction,
        outcome: IPCWindowRecipeOutcome,
        reason: IPCWindowRecipeReason? = nil,
        failedStep: IPCWindowRecipeStep? = nil,
        groupStatus: IPCWindowGroupResolutionStatus? = nil,
        workspace: IPCWorkspaceRef? = nil,
        windows: [IPCWindowRecipeWindowResult],
        steps: [IPCWindowRecipeStepResult]
    ) {
        self.recipe = recipe
        self.group = group
        self.action = action
        self.outcome = outcome
        self.reason = reason
        self.failedStep = failedStep
        self.groupStatus = groupStatus
        self.workspace = workspace
        self.windows = windows
        self.steps = steps
    }
}

public struct IPCWindowRecipeActionDescriptor: Codable, Equatable, Sendable {
    public let path: String
    public let name: IPCWindowRecipeActionName
    public let summary: String
    public let arguments: [String]

    public init(path: String, name: IPCWindowRecipeActionName, summary: String, arguments: [String] = []) {
        self.path = path
        self.name = name
        self.summary = summary
        self.arguments = arguments
    }
}
