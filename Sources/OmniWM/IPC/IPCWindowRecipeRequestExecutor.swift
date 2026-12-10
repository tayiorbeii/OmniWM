// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
import OmniWMIPC

@MainActor
struct IPCWindowRecipeRequestExecutor {
    private let controller: WMController
    private let sessionToken: String
    private let reader: SavedWindowGroupSnapshotReader

    init(controller: WMController, sessionToken: String, reader: SavedWindowGroupSnapshotReader? = nil) {
        self.controller = controller
        self.sessionToken = sessionToken
        self.reader = reader ?? controller.defaultSavedWindowGroupReader
    }

    func response(for request: IPCWindowRecipeRequest, id: String) -> IPCResponse {
        switch request {
        case .list:
            let recipes = controller.savedLayoutRecipeCatalog.entries.map {
                IPCWindowRecipeDefinition($0.recipe, issues: $0.issues)
            }
            return .success(
                id: id,
                kind: .windowRecipe,
                result: IPCResult(windowRecipes: IPCWindowRecipesResult(recipes: recipes))
            )
        case let .apply(name):
            return applyResponse(name, id: id)
        }
    }

    private func applyResponse(_ name: String, id: String) -> IPCResponse {
        controller.noteUserAction()
        if let guardResult = controller.automationRefusal {
            return IPCApplicationBridge.response(for: guardResult, id: id, kind: .windowRecipe)
        }
        switch controller.applyLayoutRecipe(named: name, reader: reader) {
        case let .success(application):
            return response(for: application, id: id)
        case .failure(.invalidName):
            return .failure(id: id, kind: .windowRecipe, code: .invalidRecipeName)
        case .failure(.unknownRecipe):
            return .failure(id: id, kind: .windowRecipe, code: .unknownRecipe)
        case let .failure(.invalidDefinition(recipe, issues)):
            return .failure(
                id: id,
                kind: .windowRecipe,
                code: .invalidRecipe,
                result: IPCResult(windowRecipe: IPCWindowRecipeDefinition(recipe, issues: issues))
            )
        }
    }

    func response(for application: LayoutRecipeApplication, id: String) -> IPCResponse {
        let result = IPCResult(windowRecipeApply: projected(application))
        switch application.outcome {
        case .applied:
            return .success(id: id, kind: .windowRecipe, status: .executed, result: result)
        case .unchanged:
            return .failure(id: id, kind: .windowRecipe, status: .ignored, code: .noChange, result: result)
        case .partial:
            return .failure(id: id, kind: .windowRecipe, code: .recipeStepFailed, result: result)
        case let .refused(refusal):
            return .failure(id: id, kind: .windowRecipe, code: code(for: refusal, application), result: result)
        }
    }

    private func projected(_ application: LayoutRecipeApplication) -> IPCWindowRecipeApplyResult {
        let outcome: IPCWindowRecipeOutcome
        var reason: IPCWindowRecipeReason?
        var failedStep: IPCWindowRecipeStep?
        switch application.outcome {
        case .applied:
            outcome = .applied
        case .unchanged:
            outcome = .unchanged
        case let .partial(step):
            outcome = .partial
            reason = .stepFailed
            failedStep = IPCWindowRecipeStep(step)
        case let .refused(refusal):
            outcome = .refused
            reason = IPCWindowRecipeReason(refusal)
        }
        return IPCWindowRecipeApplyResult(
            recipe: application.recipe.name,
            group: application.recipe.group,
            action: IPCWindowRecipeAction(application.recipe.action),
            outcome: outcome,
            reason: reason,
            failedStep: failedStep,
            groupStatus: application.resolution.map { IPCWindowGroupResolutionStatus($0.status) },
            workspace: application.workspaceId.flatMap(workspaceRef),
            windows: application.windows.map(window),
            steps: application.steps.map { IPCWindowRecipeStepResult(step: .init($0.step), status: .init($0.status)) }
        )
    }

    private func window(_ report: LayoutRecipeWindowReport) -> IPCWindowRecipeWindowResult {
        let windowId = IPCWindowOpaqueID.encode(token: report.token, sessionToken: sessionToken)
        return switch report.status {
        case .moved: .init(windowId: windowId, status: .moved)
        case .unchanged: .init(windowId: windowId, status: .unchanged)
        case let .refused(issue):
            .init(windowId: windowId, status: .refused, reason: IPCWindowGatherRequestExecutor.reason(for: issue))
        case .unresolved: .init(windowId: windowId, status: .unresolved)
        case .stale: .init(windowId: windowId, status: .stale, reason: .notFound)
        case .blocked: .init(windowId: windowId, status: .blocked)
        case .failed: .init(windowId: windowId, status: .failed)
        case .skipped: .init(windowId: windowId, status: .skipped)
        }
    }

    private func code(for refusal: LayoutRecipeRefusal, _ application: LayoutRecipeApplication) -> IPCErrorCode {
        switch refusal {
        case .groupScopeUnavailable: .groupScopeUnavailable
        case .noMatch: .groupNoMatch
        case .incomplete: .groupIncomplete
        case .focusMarkUnresolved,
             .focusMarkNotMember: .focusUnresolved
        case .destinationUnavailable: .notFound
        case .unsupportedLayout: .unsupportedLayout
        case .doesNotFit: .doesNotFit
        case .noAnchor: .noFocusedWindow
        case .windowsRefused:
            application.windows.lazy.compactMap { report -> IPCErrorCode? in
                switch report.status {
                case .stale: .staleWindowId
                case .refused(.layoutConflict): .workspaceStateConflict
                case .refused: .ineligibleWindow
                default: nil
                }
            }.first ?? .ineligibleWindow
        }
    }

    private func workspaceRef(_ workspaceId: WorkspaceDescriptor.ID) -> IPCWorkspaceRef? {
        controller.workspaceManager.descriptor(for: workspaceId).map {
            IPCWorkspaceRef(descriptor: $0, settings: controller.settings)
        }
    }
}

extension IPCWindowRecipeDefinition {
    init(_ recipe: SavedLayoutRecipe, issues: [SavedLayoutRecipeDefinitionIssue]) {
        self.init(
            id: recipe.id.uuidString,
            name: recipe.name,
            group: recipe.group,
            action: IPCWindowRecipeAction(recipe.action),
            columnWidth: recipe.columnWidth.flatMap { $0.isFinite ? $0 : nil },
            fullSpan: recipe.fullSpan,
            tabbed: recipe.tabbed,
            focus: IPCWindowRecipeFocus(recipe.focus),
            focusMark: recipe.focusMark,
            issues: issues.map(IPCWindowRecipeIssue.init)
        )
    }
}

extension IPCWindowRecipeAction {
    init(_ action: SavedLayoutRecipeAction) {
        switch action {
        case .gatherColumn: self = .gatherColumn
        case .summon: self = .summon
        }
    }
}

extension IPCWindowRecipeFocus {
    init(_ focus: SavedLayoutRecipeFocus) {
        switch focus {
        case .firstMember: self = .firstMember
        case .mark: self = .mark
        case .keep: self = .keep
        }
    }
}

extension IPCWindowRecipeStep {
    init(_ step: LayoutRecipeStep) {
        switch step {
        case .gather: self = .gather
        case .summon: self = .summon
        case .columnWidth: self = .columnWidth
        case .fullSpan: self = .fullSpan
        case .tabbed: self = .tabbed
        case .focus: self = .focus
        }
    }
}

extension IPCWindowRecipeStepStatus {
    init(_ status: LayoutRecipeStepStatus) {
        switch status {
        case .applied: self = .applied
        case .unchanged: self = .unchanged
        case .failed: self = .failed
        case .skipped: self = .skipped
        }
    }
}

extension IPCWindowRecipeReason {
    init(_ refusal: LayoutRecipeRefusal) {
        switch refusal {
        case .groupScopeUnavailable: self = .groupScopeUnavailable
        case .noMatch: self = .noMatch
        case .incomplete: self = .incomplete
        case .focusMarkUnresolved: self = .focusMarkUnresolved
        case .focusMarkNotMember: self = .focusMarkNotMember
        case .destinationUnavailable: self = .destinationUnavailable
        case .unsupportedLayout: self = .unsupportedLayout
        case .windowsRefused: self = .windowRefused
        case .doesNotFit: self = .doesNotFit
        case .noAnchor: self = .noAnchor
        }
    }
}

extension IPCWindowRecipeOption {
    init(_ option: SavedLayoutRecipeOption) {
        switch option {
        case .columnWidth: self = .columnWidth
        case .fullSpan: self = .fullSpan
        case .tabbed: self = .tabbed
        }
    }
}

extension IPCWindowRecipeIssue {
    init(_ issue: SavedLayoutRecipeDefinitionIssue) {
        switch issue {
        case .invalidName: self.init(code: .invalidName)
        case .duplicateName: self.init(code: .duplicateName)
        case .duplicateID: self.init(code: .duplicateId)
        case .unknownGroup: self.init(code: .unknownGroup)
        case .invalidGroup: self.init(code: .invalidGroup)
        case .invalidColumnWidth: self.init(code: .invalidColumnWidth)
        case .conflictingSpan: self.init(code: .conflictingSpan)
        case let .unsupportedOption(option):
            self.init(code: .unsupportedOption, option: IPCWindowRecipeOption(option))
        case .missingFocusMark: self.init(code: .missingFocusMark)
        case .unexpectedFocusMark: self.init(code: .unexpectedFocusMark)
        }
    }
}
