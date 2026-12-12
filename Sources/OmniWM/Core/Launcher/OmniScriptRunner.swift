// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

@MainActor
enum OmniScriptRunner {
    enum RunResult: Equatable, Sendable {
        case executed
        case failed(String)
    }

    private struct LuauInvocationContext {
        let script: OmniScriptDefinition
        let fileURL: URL
        let sourceData: Data
        let hyperMask: UInt32
        let target: ConfigScriptTarget
    }

    private static let commandDuringCallbackError = "omniwm.command is only available while loading the config"

    @discardableResult
    static func run(
        _ script: OmniScriptDefinition,
        controller: WMController,
        query: String = "",
        environmentCache: LauncherEnvironmentCache = .shared
    ) -> Task<RunResult, Never> {
        if script.kind == .executable {
            let entry = LauncherEntry(
                name: script.title,
                kind: .script,
                path: script.fileURL.path,
                workingDirectory: script.metadata.workingDirectory ?? "",
                interpreter: script.metadata.interpreter ?? "",
                terminal: script.metadata.terminal ?? .background
            )
            let task = LauncherExecution.shared.run(
                entry,
                controller: controller,
                query: query,
                targetID: script.actionID,
                presentSettingsOnFailure: false,
                environmentCache: environmentCache
            )
            return Task { @MainActor [weak controller] in
                if await task.value {
                    return .executed
                }
                let message = LauncherExecution.shared.outcome?.message ?? "Script failed."
                if let controller {
                    controller.commandHandler.scriptNotice.showTransient(
                        "\(script.title): \(message)",
                        at: controller.currentMouseLocation()
                    )
                }
                return .failed(message)
            }
        }
        return Task { @MainActor in
            await executeLuau(script, controller: controller, query: query)
        }
    }

    static func executeLuau(
        _ script: OmniScriptDefinition,
        controller: WMController,
        query: String = ""
    ) async -> RunResult {
        do {
            let target = controller.configScriptTarget()
            let (sourceData, resolvedURL) = try readLuauSource(at: script.fileURL)
            let context = LuauInvocationContext(
                script: script,
                fileURL: resolvedURL,
                sourceData: sourceData,
                hyperMask: controller.settings.hyperKeyModifiers.carbonMask,
                target: target
            )
            let (invocation, usedGeneration) = try await invokeLuauScript(context, controller: controller)
            do {
                try await applyDispatches(
                    invocation.commands,
                    target: target,
                    controller: controller,
                    launchCaptureMask: invocation.launchCaptureMask
                )
            } catch {
                if invocation.launchCaptureMask != 0 {
                    await usedGeneration.releaseUnadmittedLaunches(
                        in: invocation.commands,
                        mask: invocation.launchCaptureMask
                    )
                }
                throw error
            }
            controller.settings.recordLauncherLaunch(
                targetID: script.actionID,
                query: query,
                displayName: script.title
            )
            return .executed
        } catch let error as ConfigScriptError {
            return reportFailure(script: script, message: error.message, line: error.line, controller: controller)
        } catch {
            return reportFailure(
                script: script,
                message: error.localizedDescription,
                line: nil,
                controller: controller
            )
        }
    }
}

@MainActor
extension OmniScriptRunner {
    private static func readLuauSource(at fileURL: URL) throws -> (Data, URL) {
        let targetURL = try SettingsFileAccess.settingsTarget(for: fileURL)
        let canonical = try SettingsFileAccess.canonicalURL(for: targetURL)
        let contents = try SettingsFileAccess.readContents(at: canonical, maximumBytes: ConfigScriptLoader.sourceLimit)
        return (contents.data, canonical)
    }

    private static func invokeLuauScript(
        _ context: LuauInvocationContext,
        controller: WMController
    ) async throws -> (ConfigScriptInvocation, ConfigScriptGeneration) {
        let wrappedData = try wrappedLuauSource(context.sourceData, reads: context.script.metadata.reads)
        let wrappedGeneration = controller.configScriptLoader.makeGeneration()
        let fileName = context.fileURL.lastPathComponent
        do {
            let evaluation = try await wrappedGeneration.evaluateOneShot(
                fileURL: context.fileURL,
                source: wrappedData,
                hyperMask: context.hyperMask
            )
            guard let command = evaluation.namedCommands.first else {
                throw ConfigScriptError(
                    line: nil,
                    message: "Script did not register an executable chunk.",
                    source: fileName
                )
            }
            let snapshot = captureSnapshot(reads: command.reads, target: context.target, controller: controller)
            let invocation = try await wrappedGeneration.invoke(
                function: command.function,
                target: context.target,
                snapshot: snapshot
            )
            return (invocation, wrappedGeneration)
        } catch let error as ConfigScriptError where error.message.contains(commandDuringCallbackError) {
            return try await invokeStyleALuauScript(context, controller: controller)
        } catch let error as ConfigScriptError {
            throw adjustedLineError(error, fileName: fileName, offset: 2)
        }
    }

    private static func invokeStyleALuauScript(
        _ context: LuauInvocationContext,
        controller: WMController
    ) async throws -> (ConfigScriptInvocation, ConfigScriptGeneration) {
        let generation = controller.configScriptLoader.makeGeneration()
        let evaluation = try await generation.evaluateOneShot(
            fileURL: context.fileURL,
            source: context.sourceData,
            hyperMask: context.hyperMask
        )
        let preferredName = context.script.metadata.name
        let command = preferredName.flatMap { name in evaluation.namedCommands.first { $0.name == name } }
            ?? evaluation.namedCommands.first
        guard let command else {
            let message = evaluation.bindings.isEmpty
                ? "Script did not define an omniwm.command entrypoint or runnable body."
                : "Top-level keymap bindings belong in init.luau rather than quick scripts."
            throw ConfigScriptError(line: nil, message: message, source: context.fileURL.lastPathComponent)
        }
        let snapshot = captureSnapshot(reads: command.reads, target: context.target, controller: controller)
        let invocation = try await generation.invoke(
            function: command.function,
            target: context.target,
            snapshot: snapshot
        )
        return (invocation, generation)
    }

    private static func captureSnapshot(
        reads: ConfigScriptReads,
        target: ConfigScriptTarget,
        controller: WMController
    ) -> ConfigScriptSnapshot? {
        guard !reads.isEmpty else { return nil }
        var pool = ConfigScriptSnapshotPool()
        return controller.configScriptSnapshot(reads: reads, target: target, pool: &pool)
    }

    private static func wrappedLuauSource(_ rawData: Data, reads: [String]) throws -> Data {
        guard var body = String(data: rawData, encoding: .utf8) else {
            throw ConfigScriptError(line: nil, message: "Luau scripts must be valid UTF-8.")
        }
        if body.hasPrefix("\u{FEFF}") {
            body.removeFirst()
        }
        if body.hasPrefix("#!") {
            if let newline = body.firstIndex(of: "\n") {
                body = "--" + body[body.index(after: body.startIndex) ..< newline] + body[newline...]
            } else {
                body = "--" + body
            }
        }
        let readsOption = formattedReadsOption(reads)
        let wrapped = """
        omniwm.command("__omni_script__", function(ctx)
        local __omni_result = (function(ctx)
        \(body)
        end)(ctx)
        if type(__omni_result) == "function" then __omni_result(ctx) end
        end\(readsOption))
        """
        let data = Data(wrapped.utf8)
        guard data.count <= ConfigScriptLoader.sourceLimit else {
            throw ConfigScriptError(line: nil, message: "Script source exceeds the 1 MiB limit.")
        }
        return data
    }

    private static func formattedReadsOption(_ reads: [String]) -> String {
        guard !reads.isEmpty else { return "" }
        let literals = reads.map { luaStringLiteral($0) }.joined(separator: ", ")
        return ", { reads = { \(literals) } }"
    }

    private static func luaStringLiteral(_ text: String) -> String {
        var escaped = "\""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\\": escaped += "\\\\"
            case "\"": escaped += "\\\""
            case "\n": escaped += "\\n"
            case "\r": escaped += "\\r"
            case "\t": escaped += "\\t"
            default:
                if scalar.value < 0x20 {
                    escaped += "\\u{\(String(scalar.value, radix: 16))}"
                } else {
                    escaped.unicodeScalars.append(scalar)
                }
            }
        }
        escaped += "\""
        return escaped
    }

    private static func adjustedLineError(
        _ error: ConfigScriptError,
        fileName: String,
        offset: Int
    ) -> ConfigScriptError {
        guard error.source == fileName, let line = error.line else { return error }
        return ConfigScriptError(line: max(1, line - offset), message: error.message, source: error.source)
    }
}

@MainActor
extension OmniScriptRunner {
    private static func applyDispatches(
        _ commands: [ConfigScriptDispatch],
        target: ConfigScriptTarget,
        controller: WMController,
        launchCaptureMask: UInt64
    ) async throws {
        if launchCaptureMask != 0 {
            throw ConfigScriptError(
                line: nil,
                message: "omniwm.launch callbacks require init.luau or OmniFlex recipes."
            )
        }
        for dispatch in commands {
            guard !Task.isCancelled else { return }
            try await applySingleDispatch(dispatch, target: target, controller: controller)
        }
    }

    private static func applySingleDispatch(
        _ dispatch: ConfigScriptDispatch,
        target: ConfigScriptTarget,
        controller: WMController
    ) async throws {
        switch dispatch.operation {
        case let .native(.runProgram(arguments)):
            let outcome = try await controller.startConfigScriptProgram(arguments, target: target)
            try requireExecuted(outcome, dispatch: dispatch)
        case let .dwindleReplace(replace):
            try applyDwindleReplace(replace, dispatch: dispatch, target: target, controller: controller)
        case let .batch(request):
            _ = try controller.performConfigScriptBatch(request, target: target)
        case let .mark(action):
            _ = try controller.performConfigScriptMark(action, target: target)
        case let .workspace(request):
            _ = try controller.performConfigScriptWorkspace(request, target: target)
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

    private static func reportFailure(
        script: OmniScriptDefinition,
        message: String,
        line: Int?,
        controller: WMController
    ) -> RunResult {
        let formatted = line.map { "\(script.relativePath):\($0): \(message)" } ?? message
        Log.config.error("OmniScript \(script.relativePath): \(formatted)")
        LauncherExecution.shared.outcome = LauncherExecution.Outcome(
            name: script.title,
            message: formatted,
            output: "",
            failed: true
        )
        controller.commandHandler.scriptNotice.showTransient(
            "\(script.title): \(formatted)",
            at: controller.currentMouseLocation()
        )
        return .failed(formatted)
    }
}
