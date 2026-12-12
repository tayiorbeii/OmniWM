// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

extension CommandHandler {
    func runLauncherEntry(_ entryID: String, controller: WMController) -> ExternalCommandResult {
        guard let uuid = UUID(uuidString: entryID),
              uuid.uuidString == entryID,
              let entry = controller.settings.launcher.entries.first(where: { $0.id == uuid })
        else {
            return .notFound
        }
        controller.commandPaletteController.actionExecutor.perform(.launchEntry(controller, entry, ""))
        return .executed
    }

    func runScriptCommand(_ name: String, controller: WMController) -> ExternalCommandResult {
        guard let command = controller.configScript?.acceptedCommands.first(where: { $0.name == name }) else {
            return .notFound
        }
        return controller.enqueueConfigFunction(command.function)
    }

    func performOmniScript(_ scriptID: String, query: String, source: Source = .shortcut) -> ExternalCommandResult {
        guard let controller else { return .notFound }
        if let refusal = Self.commandEligibilityRefusal(
            for: .runOmniScript(scriptID),
            source: source,
            controller: controller
        ) {
            return refusal
        }
        return runOmniScript(scriptID, controller: controller, query: query)
    }

    func runOmniScript(_ scriptID: String, controller: WMController, query: String = "") -> ExternalCommandResult {
        let catalog = controller.omniScriptCatalog
        guard let script = catalog.script(withID: scriptID) else {
            if !catalog.hasLoadedOnce {
                catalog.refresh(extraFolders: controller.settings.launcher.scriptFolders)
            }
            return .notFound
        }
        _ = OmniScriptRunner.run(script, controller: controller, query: query)
        return .executed
    }

    func applyLayoutRecipe(_ key: String, controller: WMController) -> ExternalCommandResult {
        guard let recipeName = ActionCatalog.decodeLayoutRecipeKey(key) else {
            return .invalidArguments
        }
        let reader = controller.commandPaletteController.environment.savedWindowGroupReader(controller)
        switch controller.applyLayoutRecipe(named: recipeName, reader: reader) {
        case let .success(application):
            switch application.outcome {
            case .applied:
                return .executed
            case .unchanged:
                return .noChange
            case .partial,
                 .refused:
                return .windowActionFailed
            }
        case .failure(.unknownRecipe):
            return .notFound
        case .failure(.invalidName),
             .failure(.invalidDefinition):
            return .invalidArguments
        }
    }
}
