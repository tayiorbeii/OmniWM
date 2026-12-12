// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

extension SettingsStore {
    func isCommandFeatureEnabled(_ command: HotkeyCommand) -> Bool {
        switch command {
        case .presentation(.overview): return overview.enabled
        case .presentation(.quakeTerminal): return quakeTerminal.enabled
        case let .runLauncherEntry(entryID):
            return launcher.entries.contains { $0.id.uuidString == entryID }
        case let .runScriptCommand(name):
            return (liveScriptCommandNamesForHotkeys?() ?? []).contains(name)
        case let .runOmniScript(scriptID):
            return (liveOmniScriptIDsForHotkeys?() ?? []).contains(scriptID)
        case let .applyLayoutRecipe(key):
            guard let targetName = ActionCatalog.decodeLayoutRecipeKey(key) else { return false }
            let targetBytes = Array(targetName.utf8)
            return layoutRecipes.contains {
                SavedWindowGroup.normalizedName($0.name).map { Array($0.utf8) } == targetBytes
            }
        default: return true
        }
    }

    func enabledAssignedDynamicHotkeyIDs(in bindings: [HotkeyBinding]) -> Set<String> {
        Set(bindings.compactMap { row in
            switch row.command {
            case .runLauncherEntry,
                 .runScriptCommand,
                 .runOmniScript,
                 .applyLayoutRecipe:
                guard !row.binding.isUnassigned || row.modeKey != nil,
                      isCommandFeatureEnabled(row.command)
                else {
                    return nil
                }
                return row.id
            default:
                return nil
            }
        })
    }

    func updateBinding(for commandId: String, newBinding: KeyBinding) {
        updateTrigger(for: commandId, newTrigger: newBinding.isUnassigned ? .unassigned : .chord(newBinding))
    }

    func updateTrigger(for commandId: String, newTrigger: HotkeyTrigger) {
        guard let index = hotkeyBindings.firstIndex(where: { $0.id == commandId }) else { return }
        hotkeyBindings[index] = HotkeyBinding(
            id: hotkeyBindings[index].id,
            command: hotkeyBindings[index].command,
            trigger: newTrigger,
            modeKey: hotkeyBindings[index].modeKey
        )
        lastEnabledAssignedDynamicIDs = enabledAssignedDynamicHotkeyIDs(in: hotkeyBindings)
    }

    func updateModeKey(for commandId: String, newModeKey: KeyBinding?) {
        guard let index = hotkeyBindings.firstIndex(where: { $0.id == commandId }) else { return }
        guard !hotkeyBindings[index].command.isPresentationLocal else { return }
        hotkeyBindings[index].modeKey = HotkeyBindingRegistry.canonicalizeModeKey(newModeKey)
        lastEnabledAssignedDynamicIDs = enabledAssignedDynamicHotkeyIDs(in: hotkeyBindings)
    }

    func clearBinding(for commandId: String) {
        updateBinding(for: commandId, newBinding: .unassigned)
    }

    func resetBindings(for commandId: String) {
        guard let defaultBinding = HotkeyBindingRegistry.defaultBinding(for: commandId),
              let index = hotkeyBindings.firstIndex(where: { $0.id == commandId })
        else { return }
        hotkeyBindings[index] = defaultBinding
    }

    func findConflicts(for trigger: HotkeyTrigger, excluding commandId: String) -> [HotkeyBinding] {
        if let command = HotkeyBindingRegistry.command(for: commandId), command.isPresentationLocal {
            return PresentationShortcuts.overlappingLocals(for: trigger, command: command, in: hotkeyBindings)
        }
        return hotkeyBindings.filter { row in
            row.id != commandId && !row.command.isPresentationLocal && row.binding.conflicts(with: trigger)
        }
    }
}

struct DynamicHotkeyInputs: Equatable {
    let bindings: [HotkeyBinding]
    let workspaceNames: Set<String>
    let shellNames: Set<String>
    let bundleIDs: Set<String>
    let launcherEntryIDs: Set<UUID>
    let scriptCommandNames: Set<String>
    let omniScriptIDs: Set<String>
    let layoutRecipeKeys: Set<String>
}

extension SettingsStore {
    func resetHotkeysToDefaults() {
        hyperKeyModifiers = SettingsStore.defaultExport.hyperKeyModifiers
        hotkeyBindings = withDynamicHotkeys(HotkeyBindingRegistry.defaults())
        lastEnabledAssignedDynamicIDs = enabledAssignedDynamicHotkeyIDs(in: hotkeyBindings)
        systemHyperTrigger = SettingsStore.defaultExport.systemHyperTrigger
    }

    func withDynamicHotkeys(_ bindings: [HotkeyBinding]) -> [HotkeyBinding] {
        let workspaceNames = workspaces.configuredNames() + (liveWorkspaceNamesForHotkeys?() ?? [])
        let shellNames = liveShellNamesForHotkeys?() ?? []
        let bundleIDs = launcher.entries.compactMap(\.bundleIdentifier)
        let launcherEntryIDs = launcher.entries.filter { $0.bundleIdentifier == nil }.map(\.id)
        let scriptCommandNames = liveScriptCommandNamesForHotkeys?() ?? []
        let omniScriptIDs = liveOmniScriptIDsForHotkeys?() ?? []
        let layoutRecipeNames = layoutRecipes.compactMap { SavedWindowGroup.normalizedName($0.name) }
        let layoutRecipeKeys = layoutRecipeNames.compactMap { ActionCatalog.layoutRecipeKey(forName: $0) }
        let inputs = DynamicHotkeyInputs(
            bindings: bindings,
            workspaceNames: Set(workspaceNames),
            shellNames: Set(shellNames),
            bundleIDs: Set(bundleIDs),
            launcherEntryIDs: Set(launcherEntryIDs),
            scriptCommandNames: Set(scriptCommandNames),
            omniScriptIDs: Set(omniScriptIDs),
            layoutRecipeKeys: Set(layoutRecipeKeys)
        )
        if let lastDynamicHotkeys, lastDynamicHotkeys.inputs == inputs { return lastDynamicHotkeys.result }
        let afterOpenApp = HotkeyBindingRegistry.reconcilingOpenAppBindings(
            HotkeyBindingRegistry.reconcilingShellToggleBindings(
                HotkeyBindingRegistry.reconcilingWorkspaceNumberBindings(bindings, workspaceNames: workspaceNames),
                names: shellNames
            ),
            bundleIDs: bundleIDs
        )
        let afterLauncher = HotkeyBindingRegistry.reconcilingLauncherEntryBindings(
            afterOpenApp, entryIDs: launcherEntryIDs
        )
        let afterScripts = HotkeyBindingRegistry.reconcilingScriptCommandBindings(
            afterLauncher, names: scriptCommandNames
        )
        let afterOmniScripts = HotkeyBindingRegistry.reconcilingOmniScriptBindings(
            afterScripts, scriptIDs: omniScriptIDs
        )
        let result = HotkeyBindingRegistry.reconcilingLayoutRecipeBindings(
            afterOmniScripts, names: layoutRecipeNames
        )
        lastDynamicHotkeys = (inputs, result)
        return result
    }

    func workspacesDidChange(configuredNamesChanged: Bool) {
        if configuredNamesChanged { reconcileDynamicHotkeys() }
        scheduleSave()
    }

    func reconcileDynamicHotkeys() {
        let reconciled = withDynamicHotkeys(hotkeyBindings)
        let bindingsChanged = reconciled != hotkeyBindings
        if bindingsChanged {
            hotkeyBindings = reconciled
        }
        let enabledAssigned = enabledAssignedDynamicHotkeyIDs(in: hotkeyBindings)
        let availabilityChanged = enabledAssigned != lastEnabledAssignedDynamicIDs
        lastEnabledAssignedDynamicIDs = enabledAssigned
        if (bindingsChanged || availabilityChanged), !isApplyingExport {
            onDynamicHotkeysChanged?()
        }
    }
}
