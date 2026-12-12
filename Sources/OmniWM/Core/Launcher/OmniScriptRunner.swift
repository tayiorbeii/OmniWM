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
        let hyperMask: UInt32
        let target: ConfigScriptTarget
    }

    private struct LuauExecutionResult {
        let invocation: ConfigScriptInvocation
        let generation: ConfigScriptGeneration
        let lineOffset: Int
    }

    private static let declarationOnlyMarker = "while loading the config"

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
                let runOutcome = await task.value
                if !runOutcome.failed {
                    return .executed
                }
                if let controller {
                    controller.commandHandler.scriptNotice.showTransient(
                        "\(script.title): \(runOutcome.message)",
                        at: controller.currentMouseLocation()
                    )
                }
                return .failed(runOutcome.message)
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
            let (normalizedBody, canonicalURL) = try readNormalizedLuauSource(at: script.fileURL)
            let context = LuauInvocationContext(
                script: script,
                fileURL: canonicalURL,
                normalizedBody: normalizedBody,
                hyperMask: controller.settings.hyperKeyModifiers.carbonMask,
                target: target
            )
            let execution = try await invokeLuauScript(context, controller: controller)
            try await applyExecutionDispatches(
                execution,
                canonicalURL: canonicalURL,
                target: target,
                controller: controller
            )
            controller.settings.recordLauncherLaunch(
                targetID: script.actionID,
                query: query,
                displayName: script.title
            )
            return .executed
        } catch is CancellationError {
            return .failed("Script execution was cancelled.")
        } catch let error as ConfigScriptError {
            return reportFailure(
                script: script,
                message: error.message,
                line: error.line,
                source: error.source,
                controller: controller
            )
        } catch {
            return reportFailure(
                script: script,
                message: error.localizedDescription,
                line: nil,
                source: nil,
                controller: controller
            )
        }
    }
}

@MainActor
extension OmniScriptRunner {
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

    private static func readNormalizedLuauSource(at fileURL: URL) throws -> (String, URL) {
        let targetURL = try SettingsFileAccess.settingsTarget(for: fileURL)
        let canonical = try SettingsFileAccess.canonicalURL(for: targetURL)
        let contents = try SettingsFileAccess.readContents(at: canonical, maximumBytes: ConfigScriptLoader.sourceLimit)
        guard let rawText = String(data: contents.data, encoding: .utf8) else {
            throw ConfigScriptError(line: nil, message: "Luau scripts must be valid UTF-8.")
        }
        return (OmniScriptMetadataParser.normalizeLuauSourceText(rawText), canonical)
    }

    private static func invokeLuauScript(
        _ context: LuauInvocationContext,
        controller: WMController
    ) async throws -> LuauExecutionResult {
        let callbackOffset = 2
        let wrappedData = try wrappedCallbackLuauSource(context.normalizedBody, reads: context.script.metadata.reads)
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
            reads: context.script.metadata.reads
        )
        let fileName = context.fileURL.lastPathComponent
        do {
            let evaluation = try await generation.evaluateOneShot(
                fileURL: context.fileURL,
                source: wrappedData,
                hyperMask: context.hyperMask
            )
            let preferredName = context.script.metadata.name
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
