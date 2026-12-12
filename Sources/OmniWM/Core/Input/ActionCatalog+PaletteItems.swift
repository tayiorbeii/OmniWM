// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

extension ActionCatalog {
    static let launcherEntryPrefix = "launcherEntry."
    static let scriptCommandPrefix = "scriptCommand."
    static let layoutRecipePrefix = "layoutRecipe."

    static func isValidPaletteItemName(_ name: String) -> Bool {
        !name.isEmpty
            && !name.contains(where: \.isNewline)
            && name.trimmingCharacters(in: .whitespacesAndNewlines) == name
    }

    static func launcherEntryID(for id: String) -> UUID? {
        guard id.hasPrefix(launcherEntryPrefix) else { return nil }
        let raw = String(id.dropFirst(launcherEntryPrefix.count))
        guard let uuid = UUID(uuidString: raw), uuid.uuidString == raw else { return nil }
        return uuid
    }

    static func launcherEntrySpec(for id: String) -> ActionSpec? {
        guard let entryID = launcherEntryID(for: id) else { return nil }
        return launcherEntrySpec(id: entryID)
    }

    static func launcherEntrySpec(entryIDString: String) -> ActionSpec? {
        guard let uuid = UUID(uuidString: entryIDString), uuid.uuidString == entryIDString else { return nil }
        return launcherEntrySpec(id: uuid)
    }

    static func launcherEntrySpec(id entryID: UUID) -> ActionSpec {
        action(
            id: launcherEntryPrefix + entryID.uuidString,
            command: .runLauncherEntry(entryID.uuidString),
            category: .focus,
            binding: .unassigned,
            keywords: ["launcher", "entry", "run", "command", "script", entryID.uuidString]
        )
    }

    static func launcherEntryFallbackTitle(entryIDString: String) -> String {
        "Run Launcher Entry (\(entryIDString.prefix(8)))"
    }

    static func scriptCommandName(for id: String) -> String? {
        guard id.hasPrefix(scriptCommandPrefix) else { return nil }
        let name = String(id.dropFirst(scriptCommandPrefix.count))
        guard isValidPaletteItemName(name) else { return nil }
        return name
    }

    static func scriptCommandSpec(for id: String) -> ActionSpec? {
        guard let name = scriptCommandName(for: id) else { return nil }
        return scriptCommandSpec(name: name)
    }

    static func scriptCommandSpec(name: String) -> ActionSpec? {
        guard isValidPaletteItemName(name) else { return nil }
        return action(
            id: scriptCommandPrefix + name,
            command: .runScriptCommand(name),
            category: .script,
            binding: .unassigned,
            keywords: ["script", "command", "luau", name]
        )
    }

    static func scriptCommandTitle(name: String) -> String {
        "Script: \(name)"
    }

    static func layoutRecipeName(for id: String) -> String? {
        guard id.hasPrefix(layoutRecipePrefix) else { return nil }
        let name = String(id.dropFirst(layoutRecipePrefix.count))
        guard isValidPaletteItemName(name) else { return nil }
        return name
    }

    static func layoutRecipeSpec(for id: String) -> ActionSpec? {
        guard let name = layoutRecipeName(for: id) else { return nil }
        return layoutRecipeSpec(name: name)
    }

    static func layoutRecipeSpec(name: String) -> ActionSpec? {
        guard isValidPaletteItemName(name) else { return nil }
        return action(
            id: layoutRecipePrefix + name,
            command: .applyLayoutRecipe(name),
            category: .layout,
            binding: .unassigned,
            keywords: ["recipe", "layout", "apply", "palette", name]
        )
    }

    static func layoutRecipeTitle(name: String) -> String {
        "Apply Recipe: \(name)"
    }

    static func shortcutActionID(for entry: LauncherEntry) -> String {
        entry.bundleIdentifier.map { openAppPrefix + $0 } ?? (launcherEntryPrefix + entry.id.uuidString)
    }
}
