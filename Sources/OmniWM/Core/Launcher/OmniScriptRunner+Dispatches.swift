// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

@MainActor
extension OmniScriptRunner {
    static func applyDispatches(
        _ commands: [ConfigScriptDispatch],
        target: ConfigScriptTarget,
        controller: WMController,
        launchCaptureMask: UInt64
    ) async throws {
        try Task.checkCancellation()
        if launchCaptureMask != 0 {
            throw ConfigScriptError(
                line: nil,
                message: "omniwm.launch callbacks require init.luau or OmniFlex recipes."
            )
        }
        for (index, dispatch) in commands.enumerated() {
            try Task.checkCancellation()
            try await applySingleDispatch(dispatch, target: target, controller: controller)
            onAfterDispatchHook?(index)
            try Task.checkCancellation()
        }
    }

    private static func applySingleDispatch(
        _ dispatch: ConfigScriptDispatch,
        target: ConfigScriptTarget,
        controller: WMController
    ) async throws {
        switch dispatch.operation {
        case let .native(.runProgram(arguments)):
            try await applyProgramLaunch(arguments, dispatch: dispatch, target: target, controller: controller)
        case let .dwindleReplace(replace):
            try applyDwindleReplace(replace, dispatch: dispatch, target: target, controller: controller)
        case let .batch(request):
            do {
                _ = try controller.performConfigScriptBatch(request, target: target)
            } catch {
                throw ConfigScriptError(line: dispatch.line, message: "batch \(error.reason).", source: dispatch.source)
            }
        case let .mark(action):
            do {
                _ = try controller.performConfigScriptMark(action, target: target)
            } catch {
                throw ConfigScriptError(
                    line: dispatch.line,
                    message: "\(dispatch.displayName): \(error.reason).",
                    source: dispatch.source
                )
            }
        case let .workspace(request):
            do {
                _ = try controller.performConfigScriptWorkspace(request, target: target)
            } catch {
                throw ConfigScriptError(
                    line: dispatch.line,
                    message: "\(dispatch.displayName): \(error.reason).",
                    source: dispatch.source
                )
            }
        case let .ruleApply(request):
            try await applyRule(request, dispatch: dispatch, target: target, controller: controller)
        case .launchCapture:
            throw ConfigScriptError(
                line: dispatch.line,
                message: "omniwm.launch callbacks require init.luau or OmniFlex recipes.",
                source: dispatch.source
            )
        default:
            let outcome = controller.performConfigScriptDispatch(dispatch.operation, target: target)
            try requireExecuted(outcome, dispatch: dispatch)
        }
    }

    private static func applyProgramLaunch(
        _ arguments: [String],
        dispatch: borrowing ConfigScriptDispatch,
        target: ConfigScriptTarget,
        controller: WMController
    ) async throws {
        let outcome: ExternalCommandResult
        do {
            outcome = try await controller.startConfigScriptProgram(arguments, target: target)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw ConfigScriptError(line: dispatch.line, message: error.localizedDescription, source: dispatch.source)
        }
        try requireExecuted(outcome, dispatch: dispatch)
    }

    private static func applyDwindleReplace(
        _ replace: ConfigScriptDwindleReplace,
        dispatch: borrowing ConfigScriptDispatch,
        target: ConfigScriptTarget,
        controller: WMController
    ) throws {
        switch controller.performConfigScriptDwindleReplace(replace, target: target) {
        case .result(.executed),
             .result(.noChange):
            return
        case let .result(result):
            throw ConfigScriptError(
                line: dispatch.line,
                message: dispatch.refusalMessage(result),
                source: dispatch.source
            )
        case let .refused(refusal):
            throw ConfigScriptError(
                line: dispatch.line,
                message: "dwindle replace: \(refusal.reason).",
                source: dispatch.source
            )
        }
    }

    private static func applyRule(
        _ request: ConfigScriptRuleApplyTarget,
        dispatch: borrowing ConfigScriptDispatch,
        target: ConfigScriptTarget,
        controller: WMController
    ) async throws {
        if let refusal = controller.configScriptAutomationRefusal(session: target.sessionID) {
            throw ConfigScriptError(
                line: dispatch.line,
                message: "\(dispatch.displayName): \(refusal.reason).",
                source: dispatch.source
            )
        }
        let nativeTarget = try resolveRuleApplyTarget(
            request,
            dispatch: dispatch,
            target: target,
            controller: controller
        )
        let outcome = await controller.reevaluateWindowRules(
            for: [nativeTarget],
            context: .explicitRuleApply,
            stillWantsExplicitApply: {
                !Task.isCancelled
                    && controller.configScriptAutomationRefusal(session: target.sessionID) == nil
                    && (request != .focused || (target.token != nil && target.workspaceId != nil
                            && controller.matchesAutomationFocus(target.token!, workspaceId: target.workspaceId!)))
            }
        )
        try Task.checkCancellation()
        if outcome.stale {
            throw ConfigScriptError(
                line: dispatch.line,
                message: "\(dispatch.displayName): rule re-evaluation became stale.",
                source: dispatch.source
            )
        }
        guard outcome.resolvedAnyTarget, outcome.evaluatedAnyWindow else {
            throw ConfigScriptError(
                line: dispatch.line,
                message: "\(dispatch.displayName): no managed window was evaluated.",
                source: dispatch.source
            )
        }
    }

    private static func resolveRuleApplyTarget(
        _ request: ConfigScriptRuleApplyTarget,
        dispatch: borrowing ConfigScriptDispatch,
        target: ConfigScriptTarget,
        controller: WMController
    ) throws -> WindowRuleReevaluationTarget {
        switch request {
        case .focused:
            guard let token = target.token, let workspaceId = target.workspaceId,
                  controller.matchesAutomationFocus(token, workspaceId: workspaceId)
            else {
                throw ConfigScriptError(
                    line: dispatch.line,
                    message: "\(dispatch.displayName): no captured managed window has focus.",
                    source: dispatch.source
                )
            }
            return .window(token)
        case let .window(token, session):
            guard target.sessionID == session else {
                throw ConfigScriptError(
                    line: dispatch.line,
                    message: "\(dispatch.displayName): the window ID belongs to an earlier session.",
                    source: dispatch.source
                )
            }
            return .window(token)
        case let .pid(pid):
            guard controller.workspaceManager.hasEntries(forPid: pid) else {
                throw ConfigScriptError(
                    line: dispatch.line,
                    message: "\(dispatch.displayName): the process has no managed windows.",
                    source: dispatch.source
                )
            }
            return .pid(pid)
        }
    }

    private static func requireExecuted(
        _ outcome: ExternalCommandResult,
        dispatch: borrowing ConfigScriptDispatch
    ) throws {
        guard outcome == .executed || outcome == .noChange else {
            throw ConfigScriptError(
                line: dispatch.line,
                message: dispatch.refusalMessage(outcome),
                source: dispatch.source
            )
        }
    }

    static func reportFailure(
        script: OmniScriptDefinition,
        message: String,
        line: Int?,
        source: String?,
        controller: WMController,
        titleOverride: String? = nil
    ) -> RunResult {
        let title = titleOverride ?? script.title
        let formatted: String = if let line {
            if let source, source != script.fileURL.lastPathComponent {
                "\(source):\(line): \(message)"
            } else {
                "\(script.relativePath):\(line): \(message)"
            }
        } else {
            message
        }
        Log.config.error("OmniScript \(script.relativePath): \(formatted)")
        LauncherExecution.shared.outcome = LauncherExecution.Outcome(
            name: title,
            message: formatted,
            output: "",
            failed: true
        )
        controller.commandHandler.scriptNotice.showTransient(
            "\(title): \(formatted)",
            at: controller.currentMouseLocation()
        )
        return .failed(formatted)
    }
}
