// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Carbon
import Foundation
import Observation
import OmniWMIPC

struct LauncherLaunchRequest: Sendable {
    let executable: String
    let arguments: [String]
    let directory: String
    let environment: [String: String]

    var terminalEnvironment: [String: String] {
        environment.filter { !LauncherHelperRequest.terminalEnvironmentKeys.contains($0.key) }
    }

    static func prepare(
        entry: LauncherEntry,
        configuration: LauncherConfiguration,
        environmentCache: LauncherEnvironmentCache = .shared
    ) async throws -> Self {
        try Task.checkCancellation()
        var configuration = configuration
        if entry.shell != .defaultShell || !entry.shellExecutable.isEmpty {
            configuration.shell = entry.shell
            configuration.shellExecutable = entry.shellExecutable
        }
        let environment = try await environmentCache.environment(for: configuration)
        try Task.checkCancellation()
        let directory = entry.workingDirectory.isEmpty
            ? FileManager.default.homeDirectoryForCurrentUser.path : LauncherPaths.expanded(entry.workingDirectory)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: directory, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw LauncherFailure("The working directory does not exist: \(directory)")
        }
        let resolved = try resolveExecutableAndArguments(entry: entry, environment: environment)
        return Self(
            executable: resolved.executable,
            arguments: resolved.arguments,
            directory: directory,
            environment: environment.values
        )
    }

    private static func resolveExecutableAndArguments(
        entry: LauncherEntry,
        environment: LauncherEnvironment
    ) throws -> (executable: String, arguments: [String]) {
        switch entry.kind {
        case .command:
            guard !entry.command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw LauncherFailure("Enter a command to run.")
            }
            return (environment.executable, environment.shell.commandArguments(entry.command, interactive: false))
        case .script,
             .executable:
            let path = LauncherPaths.expanded(entry.path)
            guard FileManager.default.fileExists(atPath: path) else {
                throw LauncherFailure("The selected file does not exist: \(path)")
            }
            let executable = entry.interpreter.isEmpty ? path : LauncherPaths.expanded(entry.interpreter)
            let arguments = entry.interpreter.isEmpty ? entry.arguments : [path] + entry.arguments
            guard FileManager.default.isExecutableFile(atPath: executable) else {
                throw LauncherFailure(
                    "The file is not executable. Choose an interpreter or an executable script."
                )
            }
            return (executable, arguments)
        case .application:
            throw LauncherFailure("Applications use the application launcher.")
        }
    }
}

actor LauncherEnvironmentCache {
    static let shared = LauncherEnvironmentCache()
    private struct Key: Hashable {
        let shell: LauncherShell
        let executable: String
        let folders: [String]
    }

    private var environments: [Key: Task<LauncherEnvironment, Error>] = [:]
    private let helperExecutable: URL?

    init(helperExecutable: URL? = nil) {
        self.helperExecutable = helperExecutable
    }

    func environment(
        for configuration: LauncherConfiguration,
        refresh: Bool = false
    ) async throws -> LauncherEnvironment {
        let key = Key(
            shell: configuration.shell,
            executable: configuration.shellExecutable,
            folders: configuration.cliFolders
        )
        if refresh { environments.removeAll() }
        if let task = environments[key] { return try await task.value }
        let task = Task { [helperExecutable] in
            try await LauncherEnvironment.load(configuration: configuration, helperExecutable: helperExecutable)
        }
        environments[key] = task
        do {
            return try await task.value
        } catch {
            environments[key] = nil
            throw error
        }
    }
}

@MainActor @Observable
final class LauncherExecution {
    static let shared = LauncherExecution()
    struct Outcome: Identifiable, Equatable, Sendable {
        let id = UUID()
        let name: String
        let message: String
        let output: String
        let failed: Bool
    }

    private struct RunContext {
        let entry: LauncherEntry
        let configuration: LauncherConfiguration
        let request: LauncherLaunchRequest
        let recordedTargetID: String
        let query: String
        let presentSettingsOnFailure: Bool
    }

    private(set) var running: [UUID: String] = [:]
    var outcome: Outcome?

    @discardableResult
    func run(
        _ entry: LauncherEntry,
        controller: WMController,
        query: String = "",
        targetID: String? = nil,
        presentSettingsOnFailure: Bool = true,
        environmentCache: LauncherEnvironmentCache = .shared
    ) -> Task<Outcome, Never> {
        let configuration = controller.settings.launcher
        let recordedTargetID = targetID ?? entry.id.uuidString
        let runID = UUID()
        running[runID] = entry.name
        return Task { [weak self, weak controller] in
            guard let self, let controller else {
                return Outcome(name: entry.name, message: "Launcher unavailable.", output: "", failed: true)
            }
            defer { self.running[runID] = nil }
            do {
                try Task.checkCancellation()
                let request = try await LauncherLaunchRequest.prepare(
                    entry: entry,
                    configuration: configuration,
                    environmentCache: environmentCache
                )
                try Task.checkCancellation()
                let context = RunContext(
                    entry: entry,
                    configuration: configuration,
                    request: request,
                    recordedTargetID: recordedTargetID,
                    query: query,
                    presentSettingsOnFailure: presentSettingsOnFailure
                )
                return try await executePreparedRun(context, controller: controller)
            } catch {
                if error is CancellationError || Task.isCancelled {
                    return Outcome(
                        name: entry.name,
                        message: "Script execution was cancelled.",
                        output: "",
                        failed: true
                    )
                }
                let failure = Outcome(name: entry.name, message: error.localizedDescription, output: "", failed: true)
                outcome = failure
                if presentSettingsOnFailure {
                    Self.showOutcome(settings: controller.settings, controller: controller)
                }
                return failure
            }
        }
    }

    private func executePreparedRun(_ context: RunContext, controller: WMController) async throws -> Outcome {
        try Task.checkCancellation()
        let terminal = context.entry.terminal == .defaultTerminal
            ? context.configuration.terminal
            : context.entry.terminal
        if terminal == .background {
            let result = try await LauncherProcess.run(
                executable: context.request.executable,
                arguments: context.request.arguments,
                environment: context.request.environment,
                directory: context.request.directory
            )
            try Task.checkCancellation()
            var output = String(decoding: result.output, as: UTF8.self)
            if result.truncated { output += "\n" + "Output truncated." }
            let runOutcome = Outcome(
                name: context.entry.name,
                message: "Exited with status \(result.status)",
                output: output,
                failed: result.status != 0
            )
            outcome = runOutcome
            if runOutcome.failed {
                if context.presentSettingsOnFailure {
                    Self.showOutcome(settings: controller.settings, controller: controller)
                }
                return runOutcome
            }
            controller.settings.recordLauncherLaunch(
                targetID: context.recordedTargetID,
                query: context.query,
                displayName: context.entry.name
            )
            return runOutcome
        }
        try await launchTerminal(terminal, request: context.request, controller: controller)
        try Task.checkCancellation()
        controller.settings.recordLauncherLaunch(
            targetID: context.recordedTargetID,
            query: context.query,
            displayName: context.entry.name
        )
        return Outcome(name: context.entry.name, message: "Launched in \(terminal.title).", output: "", failed: false)
    }

    private static func showOutcome(settings: SettingsStore, controller: WMController) {
        SettingsWindowController.shared.show(settings: settings, controller: controller, section: .launcher)
    }

    private func launchTerminal(
        _ terminal: LauncherTerminal, request: LauncherLaunchRequest, controller: WMController
    ) async throws {
        if terminal == .builtIn {
            guard controller.appliedQuakeTerminalSelection == .ghostty else {
                throw LauncherFailure(
                    "Enable the built-in Ghostty Quake Terminal, or choose an external terminal."
                )
            }
            guard controller.quakeTerminalController.launch(request) else {
                throw LauncherFailure("The built-in terminal could not create a command tab.")
            }
            return
        }
        _ = try await LauncherExternalTerminal.launch(terminal, request: request)
    }
}

struct LauncherTerminalReference: Sendable {
    let type: DescType
    let data: Data
}

@MainActor
struct LauncherTerminalSession {
    let application: NSRunningApplication
    let terminal: LauncherTerminal
    let reference: LauncherTerminalReference?

    func sendReturn() async throws {
        _ = try await LauncherExternalTerminal.sessionEvent(
            terminal: terminal, pid: application.processIdentifier, reference: reference, action: .returnInput
        )
    }

    func close() async throws {
        _ = try await LauncherExternalTerminal.sessionEvent(
            terminal: terminal, pid: application.processIdentifier, reference: reference, action: .close
        )
    }
}

@MainActor
enum LauncherExternalTerminal {
    enum SessionAction: Sendable {
        case launch(String)
        case returnInput
        case close
    }

    static func launch(
        _ terminal: LauncherTerminal,
        request: LauncherLaunchRequest
    ) async throws -> LauncherTerminalSession {
        guard let identifier = terminal.bundleIdentifier,
              let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: identifier)
        else {
            throw LauncherFailure("The selected terminal is not installed.")
        }
        let reused = terminal == .terminal || terminal == .iterm
        let transfer = try LauncherEnvironmentTransfer(
            request: request, isolateEnvironment: reused, holdOutput: reused
        )
        let options = NSWorkspace.OpenConfiguration()
        options.createsNewApplicationInstance = !reused
        options.environment = request.terminalEnvironment
        if terminal == .ghostty {
            options.arguments = ["--wait-after-command=true", "-e"] + transfer.arguments
        } else if terminal == .kitty {
            options.arguments = [
                "-o",
                "macos_quit_when_last_window_closed=yes",
                "--hold",
                "--session=none",
                "--directory",
                request.directory
            ] + transfer.arguments
        }
        do {
            let app = try await NSWorkspace.shared.openApplication(at: appURL, configuration: options)
            let reference = reused ? try await sessionEvent(
                terminal: terminal, pid: app.processIdentifier, reference: nil, action: .launch(transfer.command)
            ) : nil
            try await transfer.waitForDelivery()
            return LauncherTerminalSession(application: app, terminal: terminal, reference: reference)
        } catch {
            transfer.cancel()
            throw error
        }
    }

    nonisolated static func sessionEvent(
        terminal: LauncherTerminal, pid: pid_t, reference: LauncherTerminalReference?, action: SessionAction
    ) async throws -> LauncherTerminalReference? {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let event = try makeEvent(terminal: terminal, pid: pid, reference: reference, action: action)
                    let reply = try event.sendEvent(options: [.waitForReply], timeout: 10)
                    if case .launch = action {
                        guard let object = reply.paramDescriptor(forKeyword: AEKeyword(keyDirectObject)),
                              object.descriptorType == typeObjectSpecifier
                        else {
                            throw LauncherFailure("The terminal did not return its new session.")
                        }
                        continuation.resume(returning: LauncherTerminalReference(
                            type: object.descriptorType,
                            data: object.data
                        ))
                    } else {
                        continuation.resume(returning: nil)
                    }
                } catch {
                    if case .close = action, (error as NSError).code == -1728 {
                        continuation.resume(returning: nil)
                    } else {
                        continuation.resume(throwing: LauncherFailure(error.localizedDescription))
                    }
                }
            }
        }
    }

    private nonisolated static func makeEvent(
        terminal: LauncherTerminal, pid: pid_t, reference: LauncherTerminalReference?, action: SessionAction
    ) throws -> NSAppleEventDescriptor {
        let target = NSAppleEventDescriptor(processIdentifier: pid)
        let event: NSAppleEventDescriptor
        if case let .launch(helper) = action {
            event = makeEvent(
                pid: target,
                eventClass: terminal == .terminal ? 0x636F7265 : 0x4974726D,
                id: terminal == .terminal ? 0x646F7363 : 0x6E77776E
            )
            event.setParam(
                NSAppleEventDescriptor(string: helper),
                forKeyword: terminal == .terminal ? AEKeyword(keyDirectObject) : 0x4E77636D
            )
            return event
        }
        guard let reference,
              let object = NSAppleEventDescriptor(descriptorType: reference.type, data: reference.data)
        else {
            throw LauncherFailure("The terminal session is unavailable.")
        }
        if case .close = action {
            event = makeEvent(pid: target, eventClass: 0x636F7265, id: 0x636C6F73)
            let window = terminal == .terminal ? object.forKeyword(AEKeyword(keyAEContainer)) : object
            guard let window else { throw LauncherFailure("The terminal window is unavailable.") }
            event.setParam(window, forKeyword: AEKeyword(keyDirectObject))
            if terminal == .terminal { event.setParam(
                NSAppleEventDescriptor(enumCode: kAENo),
                forKeyword: AEKeyword(keyAESaveOptions)
            ) }
        } else if terminal == .terminal {
            event = makeEvent(pid: target, eventClass: 0x636F7265, id: 0x646F7363)
            event.setParam(NSAppleEventDescriptor(string: ""), forKeyword: AEKeyword(keyDirectObject))
            event.setParam(object, forKeyword: 0x6B66696C)
        } else {
            let session = try currentITermSession(object)
            event = makeEvent(pid: target, eventClass: 0x4974726D, id: 0x736E7478)
            event.setParam(session, forKeyword: AEKeyword(keyDirectObject))
            event.setParam(NSAppleEventDescriptor(string: ""), forKeyword: 0x54657874)
            event.setParam(NSAppleEventDescriptor(boolean: true), forKeyword: 0x57746E6C)
        }
        return event
    }

    private nonisolated static func currentITermSession(
        _ object: NSAppleEventDescriptor
    ) throws -> NSAppleEventDescriptor {
        let property = NSAppleEventDescriptor.record()
        property.setDescriptor(
            NSAppleEventDescriptor(typeCode: typeProperty),
            forKeyword: AEKeyword(keyAEDesiredClass)
        )
        property.setDescriptor(
            NSAppleEventDescriptor(enumCode: OSType(formPropertyID)),
            forKeyword: AEKeyword(keyAEKeyForm)
        )
        property.setDescriptor(NSAppleEventDescriptor(typeCode: 0x5763736E), forKeyword: AEKeyword(keyAEKeyData))
        property.setDescriptor(object, forKeyword: AEKeyword(keyAEContainer))
        guard let session = property.coerce(toDescriptorType: typeObjectSpecifier) else {
            throw LauncherFailure("The terminal session could not be addressed.")
        }
        return session
    }

    private nonisolated static func makeEvent(
        pid: NSAppleEventDescriptor, eventClass: AEEventClass, id: AEEventID
    ) -> NSAppleEventDescriptor {
        NSAppleEventDescriptor(
            eventClass: eventClass,
            eventID: id,
            targetDescriptor: pid,
            returnID: AEReturnID(kAutoGenerateReturnID),
            transactionID: AETransactionID(kAnyTransactionID)
        )
    }
}
