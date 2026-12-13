// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import SwiftUI

extension HotkeySettingsView {
    func resolvedDisplayTitle(_ binding: HotkeyBinding) -> String {
        switch binding.command {
        case let .runLauncherEntry(entryID):
            guard let entry = settings.launcher.entries.first(where: { $0.id.uuidString == entryID }) else {
                return binding.command.displayName
            }
            let name = entry.name.trimmingCharacters(in: .whitespacesAndNewlines)
            return "Run \(name.isEmpty ? entry.kind.title : name)"
        case let .runOmniScript(scriptID):
            guard let script = controller.omniScriptCatalogStorage?.script(withID: scriptID) else {
                return binding.command.displayName
            }
            return "Run Script: \(script.title)"
        default:
            return binding.command.displayName
        }
    }

    func dynamicSearchTerms(for binding: HotkeyBinding) -> [String] {
        switch binding.command {
        case let .runLauncherEntry(entryID):
            guard let entry = settings.launcher.entries.first(where: { $0.id.uuidString == entryID }) else { return [] }
            return [entry.name, entry.kind.title, entry.keywords, entry.path, entry.command]
                .filter { !$0.isEmpty }
        case let .runScriptCommand(name):
            guard let command = controller.configScript?.acceptedCommands.first(where: { $0.name == name }) else {
                return []
            }
            return [name, command.sourceLocation, HotkeyCategory.script.rawValue]
        case let .runOmniScript(scriptID):
            guard let script = controller.omniScriptCatalogStorage?.script(withID: scriptID) else { return [] }
            return [script.title, script.subtitle, script.relativePath, script.kindLabel] + script.metadata.keywords
        case let .applyLayoutRecipe(key):
            guard let recipe = matchingLayoutRecipe(forKey: key),
                  let name = ActionCatalog.decodeLayoutRecipeKey(key)
            else { return [] }
            return [name, recipe.group]
        default:
            return []
        }
    }

    func dynamicShortcutNotes(for binding: HotkeyBinding) -> [String] {
        switch binding.command {
        case let .runLauncherEntry(entryID):
            guard let entry = settings.launcher.entries.first(where: { $0.id.uuidString == entryID }) else { return [] }
            let detail = entry.command.isEmpty ? entry.path : entry.command
            return detail.isEmpty ? [entry.kind.title] : ["\(entry.kind.title): \(detail)"]
        case let .runScriptCommand(name):
            guard let command = controller.configScript?.acceptedCommands.first(where: { $0.name == name }) else {
                return []
            }
            return ["Defined in \(command.sourceLocation)"]
        case let .runOmniScript(scriptID):
            guard let script = controller.omniScriptCatalogStorage?.script(withID: scriptID) else { return [] }
            let label = script.kind == .luau ? "Luau script" : "Executable script"
            return ["\(label): \(script.fileURL.path)"]
        case let .applyLayoutRecipe(key):
            guard let recipe = matchingLayoutRecipe(forKey: key),
                  !recipe.group.isEmpty
            else { return [] }
            return ["Group: \(recipe.group)"]
        default:
            return []
        }
    }

    func matchingLayoutRecipe(forKey key: String) -> SavedLayoutRecipe? {
        guard let targetName = ActionCatalog.decodeLayoutRecipeKey(key) else { return nil }
        let targetBytes = Array(targetName.utf8)
        return settings.layoutRecipes.first {
            SavedWindowGroup.normalizedName($0.name).map { Array($0.utf8) } == targetBytes
        }
    }

    private static let defaultPauseTimeoutChoices: [Double] = [60, 300, 900, 1800, 3600]

    static func pauseTimeoutSelection(_ seconds: Double?) -> Double? {
        SettingsExport.KeyboardModes(pauseTimeoutSeconds: seconds).pauseTimeout == nil ? nil : seconds
    }

    static func pauseTimeoutChoices(including seconds: Double?) -> [Double] {
        guard let current = pauseTimeoutSelection(seconds), !defaultPauseTimeoutChoices.contains(current) else {
            return defaultPauseTimeoutChoices
        }
        return (defaultPauseTimeoutChoices + [current]).sorted()
    }

    static func hasAssignedModeLeader(_ configured: [HotkeyBinding], scriptBindings: [HotkeyBinding]) -> Bool {
        func isAssigned(_ binding: HotkeyBinding) -> Bool {
            (binding.command == .keyboardMode(.beginPrefix) || binding.command == .keyboardMode(.toggleWindowMode))
                && !binding.binding.isUnassigned
        }
        return configured.contains(where: isAssigned) || scriptBindings.contains(where: isAssigned)
    }

    var keyboardModesSection: some View {
        Section("Keyboard Modes") {
            LabeledContent("Pause Timeout") {
                Picker("Pause Timeout", selection: pauseTimeoutBinding) {
                    Text("Until Resumed").tag(Double?.none)
                    ForEach(
                        Self.pauseTimeoutChoices(including: settings.keyboardModes.pauseTimeoutSeconds),
                        id: \.self
                    ) { seconds in
                        Text(Duration.seconds(seconds).formatted(.units(
                            allowed: [.hours, .minutes, .seconds],
                            width: .wide
                        )))
                        .tag(Double?.some(seconds))
                    }
                }
                .labelsHidden()
                .frame(minWidth: 160)
            }
            .settingsField(.keyboardModesPauseTimeoutSeconds)
            SettingsCaption("While paused, only Pause or Resume Shortcuts and Leave Keyboard Mode keep working.")
            SettingsCaption(
                "In Prefix and Window mode, single keys run commands. After you give Begin Prefix or Enter or Leave Window Mode a shortcut, set mode keys beside the commands below. Needs Input Monitoring permission."
            )
        }
    }

    private var pauseTimeoutBinding: Binding<Double?> {
        Binding(
            get: { Self.pauseTimeoutSelection(settings.keyboardModes.pauseTimeoutSeconds) },
            set: { seconds in
                settings.keyboardModes.pauseTimeoutSeconds = seconds
                controller.updateKeyboardModeSettings()
            }
        )
    }
}
