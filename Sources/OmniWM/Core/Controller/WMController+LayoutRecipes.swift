// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

enum LayoutRecipeFailure: Error, Equatable {
    case invalidName
    case unknownRecipe
    case invalidDefinition(SavedLayoutRecipe, [SavedLayoutRecipeDefinitionIssue])
}

enum LayoutRecipeRefusal: Equatable {
    case groupScopeUnavailable(SavedWindowGroupScopeFailure)
    case noMatch
    case incomplete
    case focusMarkUnresolved
    case focusMarkNotMember
    case destinationUnavailable
    case unsupportedLayout
    case windowsRefused
    case doesNotFit
    case noAnchor
}

enum LayoutRecipeStep: String, Equatable, Sendable {
    case gather
    case summon
    case columnWidth
    case fullSpan
    case tabbed
    case focus
}

enum LayoutRecipeStepStatus: String, Equatable, Sendable {
    case applied
    case unchanged
    case failed
    case skipped
}

enum LayoutRecipeWindowStatus: Equatable {
    case moved
    case unchanged
    case refused(NiriGatherWindowIssue)
    case unresolved
    case stale
    case blocked
    case failed
    case skipped
}

struct LayoutRecipeWindowReport: Equatable {
    let token: WindowToken
    var status: LayoutRecipeWindowStatus
}

struct LayoutRecipeStepReport: Equatable {
    let step: LayoutRecipeStep
    var status: LayoutRecipeStepStatus
}

struct LayoutRecipeApplication: Equatable {
    enum Outcome: Equatable {
        case applied
        case unchanged
        case partial(failedStep: LayoutRecipeStep)
        case refused(LayoutRecipeRefusal)
    }

    let recipe: SavedLayoutRecipe
    let resolution: SavedWindowGroupResolution?
    var workspaceId: WorkspaceDescriptor.ID?
    var outcome: Outcome
    var windows: [LayoutRecipeWindowReport]
    var steps: [LayoutRecipeStepReport]
}

struct LayoutRecipePlan: Equatable {
    let recipe: SavedLayoutRecipe
    let resolution: SavedWindowGroupResolution
    let members: [WindowToken]
    let focusToken: WindowToken?

    var followUpSteps: [LayoutRecipeStep] {
        var steps: [LayoutRecipeStep] = []
        if recipe.action == .gatherColumn {
            if recipe.columnWidth != nil { steps.append(.columnWidth) }
            if recipe.fullSpan != nil { steps.append(.fullSpan) }
            if recipe.tabbed != nil { steps.append(.tabbed) }
        }
        if focusToken != nil { steps.append(.focus) }
        return steps
    }
}

enum LayoutRecipePlanning: Equatable {
    case ready(LayoutRecipePlan)
    case refused(LayoutRecipeApplication)
}

enum LayoutRecipePlanner {
    static func plan(
        _ recipe: SavedLayoutRecipe,
        resolution: SavedWindowGroupResolution,
        markLookup: (String) -> WindowToken?
    ) -> LayoutRecipePlanning {
        let members = resolution.members.map(\.token)
        func refusal(_ reason: LayoutRecipeRefusal) -> LayoutRecipeApplication {
            LayoutRecipeApplication(
                recipe: recipe,
                resolution: resolution,
                workspaceId: nil,
                outcome: .refused(reason),
                windows: members.map { .init(token: $0, status: .blocked) }
                    + resolution.unresolved.map { .init(token: $0.token, status: .unresolved) }
                    + resolution.stale.map { .init(token: $0, status: .stale) },
                steps: []
            )
        }
        switch resolution.status {
        case .noMatch:
            return .refused(refusal(.noMatch))
        case .incomplete:
            return .refused(refusal(.incomplete))
        case .resolved:
            break
        }

        let focusToken: WindowToken?
        switch recipe.focus {
        case .keep:
            focusToken = nil
        case .firstMember:
            focusToken = members.first
        case .mark:
            guard let token = recipe.focusMark.flatMap(markLookup) else {
                return .refused(refusal(.focusMarkUnresolved))
            }
            guard members.contains(token) else { return .refused(refusal(.focusMarkNotMember)) }
            focusToken = token
        }
        return .ready(LayoutRecipePlan(
            recipe: recipe,
            resolution: resolution,
            members: members,
            focusToken: focusToken
        ))
    }
}

extension WMController {
    var savedLayoutRecipeCatalog: SavedLayoutRecipeCatalog {
        SavedLayoutRecipeCatalog(recipes: settings.layoutRecipes, groups: savedWindowGroupCatalog)
    }

    func applyLayoutRecipe(
        named name: String,
        reader: SavedWindowGroupSnapshotReader? = nil
    ) -> Result<LayoutRecipeApplication, LayoutRecipeFailure> {
        planLayoutRecipe(named: name, reader: reader).map { planned in
            switch planned {
            case let .ready(plan):
                applyLayoutRecipe(plan)
            case let .refused(refusal):
                refusal
            }
        }
    }

    func planLayoutRecipe(
        named name: String,
        reader: SavedWindowGroupSnapshotReader? = nil
    ) -> Result<LayoutRecipePlanning, LayoutRecipeFailure> {
        let recipe: SavedLayoutRecipe
        let group: CompiledSavedWindowGroup
        switch savedLayoutRecipeCatalog.lookup(name) {
        case let .valid(validRecipe, compiled):
            recipe = validRecipe
            group = compiled
        case let .invalid(invalidRecipe, issues):
            return .failure(.invalidDefinition(invalidRecipe, issues))
        case .unknown:
            return .failure(.unknownRecipe)
        case .invalidName:
            return .failure(.invalidName)
        }

        switch resolveSavedWindowGroup(group, reader: reader) {
        case let .success(resolution):
            return .success(LayoutRecipePlanner.plan(recipe, resolution: resolution) { [windowMarkRegistry] mark in
                guard case let .found(token) = windowMarkRegistry.lookup(mark) else { return nil }
                return token
            })
        case let .failure(scopeFailure):
            return .success(.refused(LayoutRecipeApplication(
                recipe: recipe,
                resolution: nil,
                workspaceId: nil,
                outcome: .refused(.groupScopeUnavailable(scopeFailure)),
                windows: [],
                steps: []
            )))
        }
    }

    func applyLayoutRecipe(_ plan: LayoutRecipePlan) -> LayoutRecipeApplication {
        var application = LayoutRecipeApplication(
            recipe: plan.recipe,
            resolution: plan.resolution,
            workspaceId: nil,
            outcome: .applied,
            windows: plan.members.map { .init(token: $0, status: .blocked) },
            steps: []
        )
        let changed: Bool
        switch plan.recipe.action {
        case .gatherColumn:
            guard let gathered = gatherLayoutRecipe(plan, into: &application) else { return application }
            changed = gathered
        case .summon:
            guard let summoned = summonLayoutRecipe(plan, into: &application) else { return application }
            changed = summoned
        }
        let followUpChanged = applyLayoutRecipeFollowUps(plan, into: &application)
        if case .applied = application.outcome, !changed, !followUpChanged {
            application.outcome = .unchanged
        }
        return application
    }

    private func gatherLayoutRecipe(
        _ plan: LayoutRecipePlan,
        into application: inout LayoutRecipeApplication
    ) -> Bool? {
        let handler = niriLayoutHandler
        guard let destination = handler.gatherDestination() else {
            application.outcome = .refused(.destinationUnavailable)
            return nil
        }
        application.workspaceId = destination.workspaceId
        let reach: NiriGatherReach = switch plan.resolution.scope {
        case .activeWorkspace: .workspace
        case .allWorkspaces: .all
        }
        switch handler.gatherWindows(plan.members, from: reach, into: destination) {
        case let .gathered(gatherPlan):
            let moved = Set(gatherPlan.movedTokens)
            for index in application.windows.indices {
                application.windows[index].status = moved.contains(application.windows[index].token)
                    ? .moved : .unchanged
            }
            application.steps.append(.init(step: .gather, status: .applied))
            return true
        case .unchanged:
            for index in application.windows.indices {
                application.windows[index].status = .unchanged
            }
            application.steps.append(.init(step: .gather, status: .unchanged))
            return false
        case let .refused(failure):
            let refusal: LayoutRecipeRefusal
            switch failure {
            case .destinationUnavailable:
                refusal = .destinationUnavailable
            case .unsupportedLayout:
                refusal = .unsupportedLayout
            case .doesNotFit:
                refusal = .doesNotFit
            case let .windows(issues):
                refusal = .windowsRefused
                for index in application.windows.indices {
                    if let issue = issues[application.windows[index].token] {
                        application.windows[index].status = issue == .notFound ? .stale : .refused(issue)
                    }
                }
            }
            application.outcome = .refused(refusal)
            return nil
        }
    }

    private func summonLayoutRecipe(
        _ plan: LayoutRecipePlan,
        into application: inout LayoutRecipeApplication
    ) -> Bool? {
        let manager = workspaceManager
        guard let workspace = activeWorkspace(),
              let anchor = manager.selectedManagedToken,
              manager.entry(for: anchor)?.workspaceId == workspace.id,
              manager.handle(for: anchor) != nil,
              !manager.isAppHidden(pid: anchor.pid)
        else {
            application.outcome = .refused(.noAnchor)
            return nil
        }
        application.workspaceId = workspace.id
        guard !markIneligibleSummonMembers(&application.windows, workspaceId: workspace.id) else {
            application.outcome = .refused(.windowsRefused)
            return nil
        }
        let (lastMoved, failed) = summonMembers(&application.windows, anchor: anchor, workspaceId: workspace.id)
        let moved = lastMoved != nil
        if failed {
            application.steps.append(.init(step: .summon, status: .failed))
            application.steps += plan.followUpSteps.map { .init(step: $0, status: .skipped) }
            application.outcome = moved ? .partial(failedStep: .summon) : .refused(.windowsRefused)
            return nil
        }
        application.steps.append(.init(step: .summon, status: moved ? .applied : .unchanged))
        if plan.focusToken == nil, let lastMoved, let handle = manager.handle(for: lastMoved) {
            _ = windowActionHandler.navigateToExplicitlySelectedWindow(handle: handle)
        }
        return moved
    }

    private func markIneligibleSummonMembers(
        _ windows: inout [LayoutRecipeWindowReport],
        workspaceId: WorkspaceDescriptor.ID
    ) -> Bool {
        let manager = workspaceManager
        var refusedAny = false
        for index in windows.indices {
            guard let entry = manager.entry(for: windows[index].token), manager.handle(for: windows[index].token) != nil
            else {
                windows[index].status = .stale
                refusedAny = true
                continue
            }
            guard entry.workspaceId != workspaceId,
                  let issue = niriLayoutHandler.gatherStateIssue(for: entry, manager: manager),
                  issue != .unsupportedLayout
            else {
                continue
            }
            windows[index].status = .refused(issue)
            refusedAny = true
        }
        return refusedAny
    }

    private func summonMembers(
        _ windows: inout [LayoutRecipeWindowReport],
        anchor: WindowToken,
        workspaceId: WorkspaceDescriptor.ID
    ) -> (lastMoved: WindowToken?, failed: Bool) {
        let manager = workspaceManager
        var anchorToken = anchor
        var lastMoved: WindowToken?
        var failed = false
        for index in windows.indices {
            let token = windows[index].token
            guard !failed else {
                windows[index].status = .skipped
                continue
            }
            guard let entry = manager.entry(for: token), let handle = manager.handle(for: token) else {
                windows[index].status = .stale
                failed = true
                continue
            }
            if entry.workspaceId == workspaceId {
                windows[index].status = .unchanged
                continue
            }
            let outcome = windowActionHandler.summonWindowRightOutcome(
                handle: handle,
                anchorToken: anchorToken,
                anchorWorkspaceId: workspaceId,
                commitsFocus: false
            )
            guard outcome == .summoned else {
                windows[index].status = .failed
                failed = true
                continue
            }
            windows[index].status = .moved
            anchorToken = token
            lastMoved = token
        }
        return (lastMoved, failed)
    }

    private func applyLayoutRecipeFollowUps(
        _ plan: LayoutRecipePlan,
        into application: inout LayoutRecipeApplication
    ) -> Bool {
        var changed = false
        var failedStep: LayoutRecipeStep?
        for step in plan.followUpSteps {
            guard failedStep == nil else {
                application.steps.append(.init(step: step, status: .skipped))
                continue
            }
            let status = applyLayoutRecipeStep(step, plan: plan)
            application.steps.append(.init(step: step, status: status))
            switch status {
            case .applied:
                changed = true
            case .failed:
                failedStep = step
            case .unchanged,
                 .skipped:
                break
            }
        }
        if let failedStep {
            application.outcome = .partial(failedStep: failedStep)
        }
        return changed
    }

    private func applyLayoutRecipeStep(_ step: LayoutRecipeStep, plan: LayoutRecipePlan) -> LayoutRecipeStepStatus {
        let recipe = plan.recipe
        let handler = niriLayoutHandler
        switch step {
        case .gather,
             .summon:
            return .skipped
        case .columnWidth:
            guard let width = recipe.columnWidth, let handle = layoutRecipeAnchorHandle(plan) else { return .failed }
            return handler.setContainerPrimarySpan(.setProportion(CGFloat(width) * 100), target: .window(handle))
                ? .applied : .failed
        case .fullSpan:
            guard let fullSpan = recipe.fullSpan,
                  let handle = layoutRecipeAnchorHandle(plan),
                  let column = layoutRecipeColumn(handle),
                  let orientation = layoutRecipeOrientation(handle)
            else {
                return .failed
            }
            guard column.isFullPrimarySpan(orientation) != fullSpan else { return .unchanged }
            return handler.toggleContainerFullPrimarySpan(target: .window(handle)) ? .applied : .failed
        case .tabbed:
            guard let tabbed = recipe.tabbed,
                  let handle = layoutRecipeAnchorHandle(plan),
                  let column = layoutRecipeColumn(handle)
            else {
                return .failed
            }
            guard column.isTabbed != tabbed else { return .unchanged }
            return handler.toggleColumnTabbed(target: .window(handle)) ? .applied : .failed
        case .focus:
            guard let token = plan.focusToken, let handle = workspaceManager.handle(for: token) else { return .failed }
            return windowActionHandler.navigateToExplicitlySelectedWindow(handle: handle) ? .applied : .failed
        }
    }

    private func layoutRecipeAnchorHandle(_ plan: LayoutRecipePlan) -> WindowHandle? {
        plan.members.first.flatMap { workspaceManager.handle(for: $0) }
    }

    private func layoutRecipeOrientation(_ handle: WindowHandle) -> Monitor.Orientation? {
        guard let engine = niriEngine,
              let workspaceId = workspaceManager.entry(for: handle.id)?.workspaceId,
              let monitor = workspaceManager.monitor(for: workspaceId)
        else {
            return nil
        }
        return niriLayoutHandler.resolvedOrientation(for: workspaceId, monitor: monitor, engine: engine)
    }

    private func layoutRecipeColumn(_ handle: WindowHandle) -> NiriContainer? {
        guard let engine = niriEngine,
              let workspaceId = workspaceManager.entry(for: handle.id)?.workspaceId,
              let node = engine.findNode(for: handle, in: workspaceId)
        else {
            return nil
        }
        return engine.findColumn(containing: node, in: workspaceId)
    }
}

extension NiriContainer {
    func isFullPrimarySpan(_ orientation: Monitor.Orientation) -> Bool {
        orientation == .vertical ? isFullHeight : isFullWidth
    }
}
