// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation

@MainActor
extension CommandPaletteController {
    var filteredScriptItems: [CommandPaletteScriptItem] {
        guard case let .scripts(items) = filteredItems else { return [] }
        return items
    }

    func finalizePresentationExpansion(wmController: WMController, skipScriptReload: Bool) {
        let opensExpanded = wmController.settings.commandPalette.openExpanded
        let searchesLauncher = isLauncherMode && !isUnifiedSearch
        if isUnifiedSearch || selectedMode == .menu { loadMenuItemsIfNeeded() }
        if !skipScriptReload, selectedMode == .scripts, !isUnifiedSearch {
            refreshScriptItems(reloadCatalog: true)
        }
        if searchesLauncher || (selectedMode == .scripts && !isUnifiedSearch)
            || (opensExpanded && (!isUnifiedSearch || showsUnifiedWindowList)) { expandResults() }
        if searchesLauncher { startLauncherSearch() }
    }

    func observeCommandAndScriptItems(from wmController: WMController) {
        CommandPaletteSearch.observeCommandItems(from: wmController) { [weak self] items in
            guard let self else { return }
            self.commandItems = items
            if self.isVisible, self.selectedMode == .scripts, !self.isUnifiedSearch {
                self.refreshScriptItems(reloadCatalog: false)
            }
        }
        wmController.omniScriptCatalogStorage?.onPaletteScriptsChanged = { [weak self] in
            guard let self, self.isVisible, self.selectedMode == .scripts, !self.isUnifiedSearch else { return }
            self.refreshScriptItems(reloadCatalog: false)
        }
    }

    func refreshScriptItems(reloadCatalog: Bool) {
        guard let wmController else {
            scriptBrowser.clear()
            return
        }
        if reloadCatalog {
            let catalog = wmController.omniScriptCatalog
            catalog.onPaletteScriptsChanged = { [weak self] in
                guard let self, self.isVisible, self.selectedMode == .scripts, !self.isUnifiedSearch else { return }
                self.refreshScriptItems(reloadCatalog: false)
            }
            catalog.refresh(extraFolders: wmController.settings.launcher.scriptFolders)
        }
        scriptBrowser.load(Self.buildScriptItems(from: wmController, commandItems: commandItems))
        if selectedMode == .scripts, !isUnifiedSearch {
            filterInputDidChange()
            if isVisible { publishShellData() }
        }
    }

    func filterScriptItems(query: String) -> [CommandPaletteScriptItem] {
        let history = wmController?.settings.launcherLaunchesSnapshot.mapValues { $0.map(\.date) } ?? [:]
        let shortcutTarget = wmController?.settings.launcherShortcutTarget(for: query)
        return OmniScriptQuickSearchRanker.rank(
            scriptBrowser.items,
            query: query,
            launchHistory: history,
            shortcutTargetID: shortcutTarget
        )
    }

    func scriptRows(into data: inout ShellCommandPaletteData, limit: Float) {
        let items = filteredScriptItems
        let grouped = searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let selectedID: String? = if case let .scriptItem(id)? = selectedItemID { id } else { nil }
        var ids: [String] = []
        ids.reserveCapacity(items.count + (grouped ? CommandPaletteScriptItemSource.allCases.count : 0))
        var selectedIndex: Int?
        for index in items.indices {
            if grouped, Self.startsScriptSource(items, at: index) {
                ids.append("heading-scripts-" + String(items[index].source.rawValue))
            }
            let key = shellRowKey(.scriptItem(items[index].id))
            if items[index].id == selectedID { selectedIndex = ids.count }
            ids.append(key)
        }
        let range = sliceRows(ids: ids, selectedIndex: selectedIndex, limit: limit, into: &data)
        var position = 0
        for index in items.indices {
            guard position < range.upperBound else { break }
            if grouped, Self.startsScriptSource(items, at: index) {
                if range.contains(position) {
                    data.rows.append(Self.scriptSectionHeading(items[index].source))
                }
                position += 1
            }
            if range.contains(position) {
                var row = Self.scriptRow(items[index], key: shellRowKey(.scriptItem(items[index].id)))
                if position == selectedIndex {
                    row.selected = true
                    row.hint = "Run"
                    row.hintShortcut = "↩"
                }
                data.rows.append(row)
            }
            position += 1
        }
    }

    func resolvedScriptSelectionAction(
        for trigger: CommandPaletteSelectionTrigger
    ) -> CommandPaletteActionExecutor.Action? {
        guard let wmController,
              case let .scriptItem(id)? = selectedItemID,
              let item = filteredScriptItems.first(where: { $0.id == id })
        else {
            return nil
        }
        if trigger == .reveal {
            switch item.payload {
            case let .omniScript(script):
                return .revealFile(script.fileURL)
            case let .launcherEntry(entry) where !entry.path.isEmpty:
                return .revealFile(URL(fileURLWithPath: LauncherPaths.expanded(entry.path)))
            default:
                return nil
            }
        }
        guard trigger == .primary else { return nil }
        switch item.payload {
        case let .command(command, _):
            let target = [.openSettings, .openWelcome, .openCommunity].contains(command)
                ? nil : focusSession.restoreFocusTarget
            return .command(wmController, command, target)
        case let .omniScript(script):
            let target = script.kind == .luau ? focusSession.restoreFocusTarget : nil
            return .runOmniScript(wmController, script, searchText, target)
        case let .layoutRecipe(name):
            guard let key = ActionCatalog.layoutRecipeKey(forName: name) else { return nil }
            return .command(wmController, .applyLayoutRecipe(key), focusSession.restoreFocusTarget)
        case let .launcherEntry(entry):
            return .launchEntry(wmController, entry, searchText)
        }
    }

    static func buildScriptItems(
        from wmController: WMController,
        commandItems: [CommandPaletteCommandItem]
    ) -> [CommandPaletteScriptItem] {
        let bindingsByID = Dictionary(
            wmController.settings.hotkeyBindings.map { ($0.id, $0.binding) },
            uniquingKeysWith: { first, _ in first }
        )
        let featured = buildFeaturedScriptItems(from: commandItems)
        let omniScripts = buildOmniScriptItems(from: wmController, bindingsByID: bindingsByID)
        let scriptCommands = buildNamedCommandScriptItems(from: commandItems)
        let excludedIDs = Set(featured.map(\.launchTargetID) + scriptCommands.map(\.launchTargetID))
        let recipes = buildRecipeScriptItems(from: wmController, bindingsByID: bindingsByID)
        let launcherEntries = buildLauncherScriptItems(from: wmController, bindingsByID: bindingsByID)
        let builtInCommands = buildRemainingCommandScriptItems(from: commandItems, excluding: excludedIDs)
        return featured + omniScripts + scriptCommands + recipes + launcherEntries + builtInCommands
    }

    private static func buildFeaturedScriptItems(
        from commandItems: [CommandPaletteCommandItem]
    ) -> [CommandPaletteScriptItem] {
        commandItems.compactMap { item in
            guard item.isLayoutCompatible, case .windowQuickAction = item.spec.command else { return nil }
            return makeCommandScriptItem(item, source: .featuredAction, symbol: "bolt.fill", badge: "Quick Action")
        }
    }

    private static func buildOmniScriptItems(
        from wmController: WMController,
        bindingsByID: [String: HotkeyTrigger]
    ) -> [CommandPaletteScriptItem] {
        (wmController.omniScriptCatalogStorage?.scripts ?? []).map { script in
            CommandPaletteScriptItem(
                id: "omni:" + script.id,
                source: .omniScript,
                title: script.title,
                subtitle: script.subtitle,
                symbol: script.symbol,
                badgeText: script.kindLabel,
                shortcut: configuredShortcutLabel(for: script.actionID, in: bindingsByID),
                keywords: script.searchKeywords,
                modifiedAt: script.modifiedAt,
                launchTargetID: script.actionID,
                payload: .omniScript(script)
            )
        }
    }

    private static func buildNamedCommandScriptItems(
        from commandItems: [CommandPaletteCommandItem]
    ) -> [CommandPaletteScriptItem] {
        commandItems.compactMap { item in
            guard item.isLayoutCompatible, item.id.hasPrefix(ActionCatalog.scriptCommandPrefix) else { return nil }
            return makeCommandScriptItem(item, source: .scriptCommand, symbol: "curlybraces", badge: "Luau Command")
        }
    }

    private static func buildRecipeScriptItems(
        from wmController: WMController,
        bindingsByID: [String: HotkeyTrigger]
    ) -> [CommandPaletteScriptItem] {
        wmController.savedLayoutRecipeCatalog.entries.compactMap { entry in
            guard entry.issues.isEmpty, let key = ActionCatalog.layoutRecipeKey(forName: entry.recipe.name) else {
                return nil
            }
            let actionID = ActionCatalog.layoutRecipePrefix + key
            return CommandPaletteScriptItem(
                id: "recipe:" + key,
                source: .layoutRecipe,
                title: entry.recipe.name,
                subtitle: CommandPalettePresentation.recipeSummary(entry.recipe),
                symbol: CommandPaletteMode.recipes.symbolName,
                badgeText: "Recipe",
                shortcut: configuredShortcutLabel(for: actionID, in: bindingsByID),
                keywords: ["recipe", "layout", entry.recipe.name, entry.recipe.group],
                modifiedAt: nil,
                launchTargetID: actionID,
                payload: .layoutRecipe(entry.recipe.name)
            )
        }
    }

    private static func buildLauncherScriptItems(
        from wmController: WMController,
        bindingsByID: [String: HotkeyTrigger]
    ) -> [CommandPaletteScriptItem] {
        wmController.settings.launcher.entries
            .filter { $0.kind != .application }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            .map { entry in
                let actionID = ActionCatalog.launcherEntryPrefix + entry.id.uuidString
                let detail = entry.command.isEmpty ? entry.path : entry.command
                return CommandPaletteScriptItem(
                    id: "launcher:" + entry.id.uuidString,
                    source: .launcherEntry,
                    title: entry.name.isEmpty ? entry.kind.title : entry.name,
                    subtitle: detail.isEmpty ? entry.kind.title : detail,
                    symbol: entry.symbol,
                    badgeText: entry.kind.title,
                    shortcut: configuredShortcutLabel(for: actionID, in: bindingsByID),
                    keywords: [entry.kind.title, entry.keywords, entry.command, entry.path].filter { !$0.isEmpty },
                    modifiedAt: nil,
                    launchTargetID: entry.id.uuidString,
                    payload: .launcherEntry(entry)
                )
            }
    }

    private static func buildRemainingCommandScriptItems(
        from commandItems: [CommandPaletteCommandItem],
        excluding excludedIDs: Set<String>
    ) -> [CommandPaletteScriptItem] {
        commandItems.compactMap { item in
            guard item.isLayoutCompatible, !excludedIDs.contains(item.id) else { return nil }
            return makeCommandScriptItem(
                item,
                source: .builtInCommand,
                symbol: CommandPaletteMode.commands.symbolName,
                badge: item.spec.category.localizedDisplayName
            )
        }
    }

    private static func makeCommandScriptItem(
        _ item: CommandPaletteCommandItem,
        source: CommandPaletteScriptItemSource,
        symbol: String,
        badge: String
    ) -> CommandPaletteScriptItem {
        CommandPaletteScriptItem(
            id: "cmd:" + item.id,
            source: source,
            title: item.spec.title,
            subtitle: item.spec.category.localizedDisplayName,
            symbol: symbol,
            badgeText: badge,
            shortcut: item.hasShortcut ? item.shortcut : nil,
            keywords: item.spec.keywords + item.shortcutSearchTerms,
            modifiedAt: nil,
            launchTargetID: item.id,
            payload: .command(item.spec.command, item.id)
        )
    }

    private static func configuredShortcutLabel(
        for actionID: String,
        in bindingsByID: [String: HotkeyTrigger]
    ) -> String? {
        guard let trigger = bindingsByID[actionID], !trigger.isUnassigned else { return nil }
        return trigger.displayString
    }

    private static func startsScriptSource(_ items: [CommandPaletteScriptItem], at index: Int) -> Bool {
        index == items.startIndex || items[index].source != items[index - 1].source
    }

    private static func scriptSectionHeading(_ source: CommandPaletteScriptItemSource) -> ShellCommandPaletteData.Row {
        ShellCommandPaletteData.Row(
            id: "heading-scripts-" + String(source.rawValue),
            kind: .heading,
            title: source.sectionTitle,
            subtitle: "",
            icon: .init(app: nil, pid: nil, symbol: nil),
            badges: [],
            marks: [],
            hint: nil,
            hintShortcut: nil,
            selected: false,
            enabled: false
        )
    }

    static func scriptRow(_ item: CommandPaletteScriptItem, key: String) -> ShellCommandPaletteData.Row {
        var badges = [ShellCommandPaletteData.Badge(text: item.badgeText, tone: .neutral, symbol: nil)]
        if let shortcut = item.shortcut, !shortcut.isEmpty {
            badges.append(.init(text: shortcut, tone: .shortcut, symbol: nil))
        }
        return ShellCommandPaletteData.Row(
            id: key,
            kind: .command,
            title: item.title,
            subtitle: item.subtitle,
            icon: .init(app: nil, pid: nil, symbol: item.symbol),
            badges: badges,
            marks: [],
            hint: nil,
            hintShortcut: nil,
            selected: false,
            enabled: true
        )
    }

    static var scriptEmptyStateText: String {
        "No scripts or matching actions. Add .luau or executable scripts to ~/.config/omniwm/scripts."
    }
}
