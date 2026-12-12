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
        let normalizedBody: String
        let metadata: OmniScriptMetadata
        let title: String
        let hyperMask: UInt32
        let target: ConfigScriptTarget
    }

    private struct LoadedLuauSource: Sendable {
        let normalizedBody: String
        let canonicalURL: URL
        let metadata: OmniScriptMetadata
        let title: String
    }

    private struct FreshExecutableMetadata: Sendable {
        let metadata: OmniScriptMetadata
        let title: String
    }

    private struct LuauExecutionResult {
        let invocation: ConfigScriptInvocation
        let generation: ConfigScriptGeneration
        let lineOffset: Int
    }

    private static let declarationOnlyMarker = "while loading the config"
    static var onAfterDispatchHook: (@MainActor (Int) -> Void)?

    @discardableResult
    static func run(
        _ script: OmniScriptDefinition,
        controller: WMController,
        query: String = "",
        environmentCache: LauncherEnvironmentCache = .shared
    ) -> Task<RunResult, Never> {
        if script.kind == .executable {
            return Task { @MainActor [weak controller] in
                guard let controller else {
                    return .failed("Workspace controller is unavailable.")
                }
                return await executeExecutable(
                    script,
                    controller: controller,
                    query: query,
                    environmentCache: environmentCache
                )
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
        var resolvedTitle = script.title
        do {
            try Task.checkCancellation()
            let context = try await loadLuauContext(for: script, controller: controller)
            resolvedTitle = context.title
            let execution = try await invokeLuauScript(context, controller: controller)
            try Task.checkCancellation()
            try await applyExecutionDispatches(
                execution,
                canonicalURL: context.fileURL,
                target: context.target,
                controller: controller
            )
            try Task.checkCancellation()
            controller.settings.recordLauncherLaunch(
                targetID: script.actionID,
                query: query,
                displayName: context.title
            )
            return .executed
        } catch {
            return handleLuauExecutionFailure(error, script: script, title: resolvedTitle, controller: controller)
        }
    }
}

@MainActor
extension OmniScriptRunner {
    private static func executeExecutable(
        _ script: OmniScriptDefinition,
        controller: WMController,
        query: String,
        environmentCache: LauncherEnvironmentCache
    ) async -> RunResult {
        guard !Task.isCancelled else { return .failed("Script execution was cancelled.") }
        let fileURL = script.fileURL
        let fresh = await Task.detached(priority: .userInitiated) {
            let resolved = fileURL.resolvingSymlinksInPath()
            let metadata = OmniScriptMetadataParser.parse(fileURL: resolved)
            let title = metadata.name ?? OmniScriptMetadataParser.humanizedTitle(from: fileURL)
            return FreshExecutableMetadata(metadata: metadata, title: title)
        }.value
        guard !Task.isCancelled else { return .failed("Script execution was cancelled.") }
        let entry = LauncherEntry(
            name: fresh.title,
            kind: .script,
            path: fileURL.path,
            workingDirectory: fresh.metadata.workingDirectory ?? "",
            interpreter: fresh.metadata.interpreter ?? "",
            terminal: fresh.metadata.terminal ?? .background
        )
        let executionTask = LauncherExecution.shared.run(
            entry,
            controller: controller,
            query: query,
            targetID: script.actionID,
            presentSettingsOnFailure: false,
            environmentCache: environmentCache
        )
        let runOutcome = await withTaskCancellationHandler {
            await executionTask.value
        } onCancel: {
            executionTask.cancel()
        }
        guard !Task.isCancelled else { return .failed("Script execution was cancelled.") }
        if !runOutcome.failed {
            return .executed
        }
        controller.commandHandler.scriptNotice.showTransient(
            "\(fresh.title): \(runOutcome.message)",
            at: controller.currentMouseLocation()
        )
        return .failed(runOutcome.message)
    }

    private static func loadLuauContext(
        for script: OmniScriptDefinition,
        controller: WMController
    ) async throws -> LuauInvocationContext {
        let target = controller.configScriptTarget()
        let hyperMask = controller.settings.hyperKeyModifiers.carbonMask
        let fileURL = script.fileURL
        let maximumBytes = ConfigScriptLoader.sourceLimit
        let loaded = try await Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            return try Self.readNormalizedLuauSource(at: fileURL, maximumBytes: maximumBytes)
        }.value
        try Task.checkCancellation()
        return LuauInvocationContext(
            script: script,
            fileURL: loaded.canonicalURL,
            normalizedBody: loaded.normalizedBody,
            metadata: loaded.metadata,
            title: loaded.title,
            hyperMask: hyperMask,
            target: target
        )
    }

    private static func handleLuauExecutionFailure(
        _ error: Error,
        script: OmniScriptDefinition,
        title: String,
        controller: WMController
    ) -> RunResult {
        if error is CancellationError || Task.isCancelled {
            return .failed("Script execution was cancelled.")
        }
        if let scriptError = error as? ConfigScriptError {
            return reportFailure(
                script: script,
                message: scriptError.message,
                line: scriptError.line,
                source: scriptError.source,
                controller: controller,
                titleOverride: title
            )
        }
        return reportFailure(
            script: script,
            message: error.localizedDescription,
            line: nil,
            source: nil,
            controller: controller,
            titleOverride: title
        )
    }

    private static func applyExecutionDispatches(
        _ execution: LuauExecutionResult,
        canonicalURL: URL,
        target: ConfigScriptTarget,
        controller: WMController
    ) async throws {
        do {
            try await applyDispatches(
                execution.invocation.commands,
                target: target,
                controller: controller,
                launchCaptureMask: execution.invocation.launchCaptureMask
            )
        } catch {
            if execution.invocation.launchCaptureMask != 0 {
                await execution.generation.releaseUnadmittedLaunches(
                    in: execution.invocation.commands,
                    mask: execution.invocation.launchCaptureMask
                )
            }
            if let scriptError = error as? ConfigScriptError {
                throw adjustedLineError(
                    scriptError,
                    fileName: canonicalURL.lastPathComponent,
                    offset: execution.lineOffset
                )
            }
            throw error
        }
    }

    private nonisolated static func readNormalizedLuauSource(
        at fileURL: URL,
        maximumBytes: Int
    ) throws -> LoadedLuauSource {
        let targetURL = try SettingsFileAccess.settingsTarget(for: fileURL)
        let canonical = try SettingsFileAccess.canonicalURL(for: targetURL)
        let contents = try SettingsFileAccess.readContents(at: canonical, maximumBytes: maximumBytes)
        guard let rawText = String(data: contents.data, encoding: .utf8) else {
            throw ConfigScriptError(line: nil, message: "Luau scripts must be valid UTF-8.")
        }
        let metadata = OmniScriptMetadataParser.parse(text: rawText)
        let title = metadata.name ?? OmniScriptMetadataParser.humanizedTitle(from: fileURL)
        return LoadedLuauSource(
            normalizedBody: OmniScriptMetadataParser.normalizeLuauSourceText(rawText),
            canonicalURL: canonical,
            metadata: metadata,
            title: title
        )
    }

    private static func invokeLuauScript(
        _ context: LuauInvocationContext,
        controller: WMController
    ) async throws -> LuauExecutionResult {
        let callbackOffset = 2
        let wrappedData = try wrappedCallbackLuauSource(context.normalizedBody, reads: context.metadata.reads)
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
            return LuauExecutionResult(
                invocation: invocation,
                generation: wrappedGeneration,
                lineOffset: callbackOffset
            )
        } catch let error as ConfigScriptError where error.message.contains(declarationOnlyMarker) {
            return try await invokeDeclarationLuauScript(context, controller: controller)
        } catch let error as ConfigScriptError {
            throw adjustedLineError(error, fileName: fileName, offset: callbackOffset)
        }
    }

    private static func invokeDeclarationLuauScript(
        _ context: LuauInvocationContext,
        controller: WMController
    ) async throws -> LuauExecutionResult {
        let declarationOffset = 1
        let generation = controller.configScriptLoader.makeGeneration()
        let wrappedData = try wrappedDeclarationLuauSource(
            context.normalizedBody,
            reads: context.metadata.reads
        )
        let fileName = context.fileURL.lastPathComponent
        do {
            let evaluation = try await generation.evaluateOneShot(
                fileURL: context.fileURL,
                source: wrappedData,
                hyperMask: context.hyperMask
            )
            let preferredName = context.metadata.name
            let command = preferredName.flatMap { name in evaluation.namedCommands.first { $0.name == name } }
                ?? evaluation.namedCommands.first { $0.name != "__omni_script__" }
                ?? evaluation.namedCommands.first
            guard let command else {
                let message = evaluation.bindings.isEmpty
                    ? "Script did not define an omniwm.command entrypoint or runnable body."
                    : "Top-level keymap bindings belong in init.luau rather than quick scripts."
                throw ConfigScriptError(line: nil, message: message, source: fileName)
            }
            let snapshot = captureSnapshot(reads: command.reads, target: context.target, controller: controller)
            let invocation = try await generation.invoke(
                function: command.function,
                target: context.target,
                snapshot: snapshot
            )
            return LuauExecutionResult(invocation: invocation, generation: generation, lineOffset: declarationOffset)
        } catch let error as ConfigScriptError {
            throw adjustedLineError(error, fileName: fileName, offset: declarationOffset)
        }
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

    private static func wrappedCallbackLuauSource(_ normalizedBody: String, reads: [String]) throws -> Data {
        let readsOption = formattedReadsOption(reads)
        let wrapped = """
        omniwm.command("__omni_script__", function(ctx)
        local __omni_result = (function(ctx)
        \(normalizedBody)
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

    private static func wrappedDeclarationLuauSource(_ normalizedBody: String, reads: [String]) throws -> Data {
        let readsOption = formattedReadsOption(reads)
        let wrapped = """
        local __omni_entry = (function()
        \(normalizedBody)
        end)()
        if type(__omni_entry) == "function" then omniwm.command("__omni_script__", __omni_entry\(readsOption)) end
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

    static func adjustedLineError(
        _ error: ConfigScriptError,
        fileName: String,
        offset: Int
    ) -> ConfigScriptError {
        guard offset > 0, error.source == fileName, let line = error.line else { return error }
        return ConfigScriptError(line: max(1, line - offset), message: error.message, source: error.source)
    }
}
