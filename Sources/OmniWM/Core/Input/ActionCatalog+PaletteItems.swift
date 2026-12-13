// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

extension ActionCatalog {
    static let launcherEntryPrefix = "launcherEntry."
    static let scriptCommandPrefix = "scriptCommand."
    static let omniScriptPrefix = "omniScript."
    static let layoutRecipePrefix = "layoutRecipe."

    static func isValidPaletteItemName(_ name: String) -> Bool {
        !name.isEmpty
            && !name.contains(where: \.isNewline)
            && !name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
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

    static func omniScriptID(for id: String) -> String? {
        guard id.hasPrefix(omniScriptPrefix) else { return nil }
        let scriptID = String(id.dropFirst(omniScriptPrefix.count))
        guard isValidPaletteItemName(scriptID) else { return nil }
        return scriptID
    }

    static func omniScriptSpec(for id: String) -> ActionSpec? {
        guard let scriptID = omniScriptID(for: id) else { return nil }
        return omniScriptSpec(id: scriptID)
    }

    static func omniScriptSpec(id scriptID: String) -> ActionSpec? {
        guard isValidPaletteItemName(scriptID) else { return nil }
        return action(
            id: omniScriptPrefix + scriptID,
            command: .runOmniScript(scriptID),
            category: .script,
            binding: .unassigned,
            keywords: ["script", "omni", "launcher", "quick", scriptID]
        )
    }

    static func omniScriptFallbackTitle(id: String) -> String {
        "Run Script: \(id)"
    }

    private static let layoutRecipeUTF8KeyPrefix = "utf8:"

    static func layoutRecipeKey(forName rawName: String) -> String? {
        guard let normalized = SavedWindowGroup.normalizedName(rawName) else { return nil }
        let utf8 = Array(normalized.utf8)
        if !normalized.hasPrefix(layoutRecipeUTF8KeyPrefix),
           utf8 == Array(normalized.precomposedStringWithCanonicalMapping.utf8)
        {
            return normalized
        }
        return layoutRecipeUTF8KeyPrefix + utf8.map {
            $0 < 16 ? "0" + String($0, radix: 16) : String($0, radix: 16)
        }.joined()
    }

    static func decodeLayoutRecipeKey(_ key: String) -> String? {
        if key.hasPrefix(layoutRecipeUTF8KeyPrefix) {
            let hex = String(key.dropFirst(layoutRecipeUTF8KeyPrefix.count))
            guard !hex.isEmpty, hex.count.isMultiple(of: 2) else { return nil }
            var bytes: [UInt8] = []
            bytes.reserveCapacity(hex.count / 2)
            var index = hex.startIndex
            while index < hex.endIndex {
                let next = hex.index(index, offsetBy: 2)
                let pair = hex[index ..< next]
                guard pair.allSatisfy({ ("0" ... "9").contains($0) || ("a" ... "f").contains($0) }),
                      let byte = UInt8(pair, radix: 16)
                else {
                    return nil
                }
                bytes.append(byte)
                index = next
            }
            guard let decoded = String(bytes: bytes, encoding: .utf8),
                  SavedWindowGroup.normalizedName(decoded) == decoded,
                  layoutRecipeKey(forName: decoded) == key
            else {
                return nil
            }
            return decoded
        }
        guard SavedWindowGroup.normalizedName(key) == key,
              layoutRecipeKey(forName: key) == key
        else {
            return nil
        }
        return key
    }

    static func layoutRecipeKey(forActionID id: String) -> String? {
        guard id.hasPrefix(layoutRecipePrefix) else { return nil }
        let key = String(id.dropFirst(layoutRecipePrefix.count))
        guard decodeLayoutRecipeKey(key) != nil else { return nil }
        return key
    }

    static func layoutRecipeName(for id: String) -> String? {
        guard let key = layoutRecipeKey(forActionID: id) else { return nil }
        return decodeLayoutRecipeKey(key)
    }

    static func layoutRecipeSpec(for id: String) -> ActionSpec? {
        guard let key = layoutRecipeKey(forActionID: id) else { return nil }
        return layoutRecipeSpec(key: key)
    }

    static func layoutRecipeSpec(name: String) -> ActionSpec? {
        guard let key = layoutRecipeKey(forName: name) else { return nil }
        return layoutRecipeSpec(key: key)
    }

    static func layoutRecipeSpec(key: String) -> ActionSpec? {
        guard let decodedName = decodeLayoutRecipeKey(key) else { return nil }
        return action(
            id: layoutRecipePrefix + key,
            command: .applyLayoutRecipe(key),
            category: .layout,
            binding: .unassigned,
            keywords: ["recipe", "layout", "apply", "palette", decodedName]
        )
    }

    static func layoutRecipeTitle(key: String) -> String {
        "Apply Recipe: \(decodeLayoutRecipeKey(key) ?? key)"
    }

    static func shortcutActionID(for entry: LauncherEntry) -> String {
        entry.bundleIdentifier.map { openAppPrefix + $0 } ?? (launcherEntryPrefix + entry.id.uuidString)
    }

    static func shortcutActionID(for entry: LauncherEntry, in bindings: [HotkeyBinding]) -> String {
        if let bundleID = entry.bundleIdentifier {
            let bundleActionID = openAppPrefix + bundleID
            let entryActionID = launcherEntryPrefix + entry.id.uuidString
            let hasBundleAssignment = bindings.contains {
                $0.id == bundleActionID && (!$0.binding.isUnassigned || $0.modeKey != nil)
            }
            let hasEntryAssignment = bindings.contains {
                $0.id == entryActionID && (!$0.binding.isUnassigned || $0.modeKey != nil)
            }
            if !hasBundleAssignment, hasEntryAssignment {
                return entryActionID
            }
            return bundleActionID
        }
        return launcherEntryPrefix + entry.id.uuidString
    }
}
