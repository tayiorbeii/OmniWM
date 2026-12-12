// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

enum CommandPaletteFilteredItems {
    case windows([CommandPaletteWindowItem])
    case menu([MenuItemModel])
    case clipboard([ClipboardPaletteItem])
    case commands([CommandPaletteCommandItem])
    case scripts([CommandPaletteScriptItem])
    case launcher
}

extension CommandPaletteController {
    var isCurrentWorkspaceEmpty: Bool {
        guard let wmController, let workspaceId = focusSession.workspaceId else { return false }
        return wmController.workspaceManager.windowCount(in: workspaceId) == 0
    }

    var filteredWindowItems: [CommandPaletteWindowItem] {
        guard case let .windows(items) = filteredItems else { return [] }
        return items
    }

    var filteredMenuItems: [MenuItemModel] {
        guard case let .menu(items) = filteredItems else { return [] }
        return items
    }

    var filteredClipboardItems: [ClipboardPaletteItem] {
        guard case let .clipboard(items) = filteredItems else { return [] }
        return items
    }

    var filteredCommandItems: [CommandPaletteCommandItem] {
        guard case let .commands(items) = filteredItems else { return [] }
        return items
    }

    var isMenuModeAvailable: Bool {
        CommandPalettePresentation.menuModeAvailable(hasMenuFocusTarget: focusSession.menuFocusTarget != nil)
    }

    var isSummonRightAvailable: Bool {
        focusSession.summonAnchor != nil
    }

    func allowsWindowAlternateAction(_ item: CommandPaletteWindowItem) -> Bool {
        guard let wmController,
              let entry = wmController.workspaceManager.entry(for: item.id),
              !wmController.workspaceManager.isAppHidden(pid: item.id.pid)
        else { return false }
        return CommandPalettePresentation.allowsSummonRight(
            item,
            isTiling: entry.mode == .tiling,
            isCurrentWorkspaceEmpty: isCurrentWorkspaceEmpty
        )
    }

    var menuStatusText: String {
        if let menuFocusTarget = focusSession.menuFocusTarget {
            return CommandPalettePresentation.availableMenuStatusText(for: menuFocusTarget.app.localizedName)
        }
        return CommandPalettePresentation.unavailableMenuStatusText
    }

    var enabledModes: [CommandPaletteMode] {
        wmController?.settings.commandPalette.enabledModes ?? CommandPaletteMode.allCases
    }

    var sessionModesEnabled: Bool {
        guard let settings = wmController?.settings.commandPalette else { return true }
        let disabled = settings.disabledModes
        guard !disabled.isEmpty else { return true }
        if isUnifiedSearch {
            let searched = unifiedSearchedModes
            return searched.isEmpty ? !settings.enabledModes.isEmpty : !searched.contains(where: disabled.contains)
        }
        return !disabled.contains(selectedMode)
    }

    func beginFocusSession(wmController: WMController, requestedMode: CommandPaletteMode?) -> CommandPaletteMode? {
        guard !wmController.settings.commandPalette.enabledModes.isEmpty else { return nil }
        self.wmController = wmController
        focusSession.begin(wmController: wmController)
        let preferredMode = requestedMode ?? (
            wmController.settings.commandPalette.rememberLastMode
                ? wmController.settings.commandPaletteLastMode
                : CommandPaletteMode.defaultOpeningMode
        )
        if let mode = resolvedInitialMode(preferredMode) { return mode }
        focusSession.clear()
        self.wmController = nil
        return nil
    }

    func resolvedInitialMode(_ preferredMode: CommandPaletteMode) -> CommandPaletteMode? {
        if isModeAvailable(preferredMode) { return preferredMode }
        let menuAvailable = isMenuModeAvailable
        return enabledModes.first { $0 != .menu || menuAvailable }
    }

    func isModeEnabled(_ mode: CommandPaletteMode) -> Bool {
        wmController?.settings.commandPalette.isModeEnabled(mode) ?? true
    }

    func isModeAvailable(_ mode: CommandPaletteMode) -> Bool {
        (mode != .menu || isMenuModeAvailable) && isModeEnabled(mode)
    }

    func selectMode(_ mode: CommandPaletteMode) {
        selectedMode = mode
        expandResults()
    }

    var selectableWindowItems: [CommandPaletteWindowItem] {
        isUnifiedSearch ? windows : filteredWindowItems
    }

    func resolvedSelectionAction(
        for trigger: CommandPaletteSelectionTrigger
    ) -> CommandPaletteActionExecutor.Action? {
        guard sessionModesEnabled else { return nil }
        if isUnifiedSearch {
            return resolvedUnifiedSelectionAction(for: trigger)
        }
        if trigger.joinsSideColumn, selectedMode != .windows {
            return nil
        }
        switch selectedMode {
        case .windows:
            return resolvedWindowSelectionAction(for: trigger)
        case .menu:
            guard case let .menu(id)? = selectedItemID,
                  filteredMenuItems.contains(where: { $0.id == id })
            else {
                return nil
            }
            return menuSelectionAction(id)
        case .clipboard:
            guard case let .clipboard(id)? = selectedItemID,
                  filteredClipboardItems.contains(where: { $0.id == id })
            else {
                return nil
            }
            return clipboardSelectionAction(id, trigger: trigger)
        case .commands:
            guard case let .command(id)? = selectedItemID,
                  filteredCommandItems.contains(where: { $0.id == id })
            else {
                return nil
            }
            return commandSelectionAction(id)
        case .applications:
            return resolvedLauncherSelectionAction(for: trigger)
        case .files:
            return resolvedLauncherSelectionAction(for: trigger)
        case .groups,
             .recipes:
            return nil
        case .scripts:
            return resolvedScriptSelectionAction(for: trigger)
        }
    }

    private func resolvedUnifiedSelectionAction(
        for trigger: CommandPaletteSelectionTrigger
    ) -> CommandPaletteActionExecutor.Action? {
        if trigger.joinsSideColumn {
            switch selectedItemID {
            case .window?:
                return resolvedWindowSelectionAction(for: trigger)
            case let .browserTab(tabId)?:
                return resolvedBrowserTabSelectionAction(tabId, for: trigger)
            default:
                return nil
            }
        }
        switch selectedItemID {
        case .window?:
            return resolvedWindowSelectionAction(for: trigger)
        case let .browserTab(tabId)?:
            return resolvedBrowserTabSelectionAction(tabId, for: trigger)
        case let .menu(id)?:
            return menuSelectionAction(id)
        case let .clipboard(id)?:
            return clipboardSelectionAction(id, trigger: trigger)
        case let .command(id)?:
            return commandSelectionAction(id)
        case let .launcherEntry(id)?:
            guard let entry = wmController?.settings.launcher.entries.first(where: { $0.id == id }) else {
                return nil
            }
            return launcherEntryAction(entry, trigger: trigger)
        case let .application(sectionID, id)?:
            return applicationResult(sectionID, id).flatMap { applicationAction($0, trigger: trigger) }
        case let .file(sectionID, id)?:
            return fileResult(sectionID, id).flatMap { fileAction($0, trigger: trigger) }
        case .executable?,
             .group?,
             .recipe?,
             .scriptItem?,
             .showAll?,
             nil:
            return nil
        }
    }

    private func resolvedWindowSelectionAction(
        for trigger: CommandPaletteSelectionTrigger
    ) -> CommandPaletteActionExecutor.Action? {
        if case let .browserTab(tabId)? = selectedItemID {
            return resolvedBrowserTabSelectionAction(tabId, for: trigger)
        }
        guard let wmController,
              case let .window(token)? = selectedItemID,
              let item = selectableWindowItems.first(where: { $0.id == token }),
              let entry = wmController.workspaceManager.entry(for: token),
              entry.layoutReason == .standard,
              let liveHandle = wmController.workspaceManager.handle(for: token),
              liveHandle === item.handle
        else {
            return nil
        }
        switch trigger {
        case .primary,
             .reveal:
            return .navigateWindow(wmController, item.handle)
        case .alternate,
             .alternateLeft,
             .summonJoinRight,
             .summonJoinLeft:
            return summonWindowSelectionAction(item: item, trigger: trigger, wmController: wmController)
        }
    }

    private func summonWindowSelectionAction(
        item: CommandPaletteWindowItem,
        trigger: CommandPaletteSelectionTrigger,
        wmController: WMController
    ) -> CommandPaletteActionExecutor.Action? {
        if trigger.joinsSideColumn {
            return summonJoinWindowSelectionAction(item: item, trigger: trigger, wmController: wmController)
        }
        guard allowsWindowAlternateAction(item) else { return nil }
        if isCurrentWorkspaceEmpty, let workspaceId = focusSession.workspaceId {
            return .moveWindowToWorkspace(wmController, item.handle, workspaceId)
        }
        let side = trigger.summonSide ?? .right
        let summonAnchor = focusSession.summonAnchor
        let validAnchor = summonAnchor.flatMap { anchor in
            wmController.workspaceManager.entry(for: anchor.token) != nil ? anchor : nil
        }
        if !item.markNames.isEmpty || summonAnchor == nil || validAnchor == nil {
            return side == .left
                ? .summonMarkedWindowLeft(wmController, item.handle, summonAnchor == nil ? nil : validAnchor)
                : .summonMarkedWindowRight(wmController, item.handle, summonAnchor == nil ? nil : validAnchor)
        }
        guard let validAnchor else { return nil }
        return side == .left
            ? .summonWindowLeft(wmController, item.handle, validAnchor)
            : .summonWindowRight(wmController, item.handle, validAnchor)
    }

    private func summonJoinWindowSelectionAction(
        item: CommandPaletteWindowItem,
        trigger: CommandPaletteSelectionTrigger,
        wmController: WMController
    ) -> CommandPaletteActionExecutor.Action? {
        guard wmController.isSummonJoinTargetEligible(item.id, expectedHandle: item.handle) else { return nil }
        if isCurrentWorkspaceEmpty, let workspaceId = focusSession.workspaceId {
            guard wmController.workspaceManager.activeLayoutKind(for: workspaceId) == .niri else { return nil }
            return .moveWindowToWorkspace(wmController, item.handle, workspaceId)
        }
        let side = trigger.summonSide ?? .right
        let validAnchor = focusSession.summonAnchor.flatMap { anchor in
            wmController.isSummonJoinAnchorEligible(anchor.token, in: anchor.workspaceId) ? anchor : nil
        }
        return side == .left
            ? .summonJoinWindowLeft(wmController, item.handle, validAnchor)
            : .summonJoinWindowRight(wmController, item.handle, validAnchor)
    }

    private func menuSelectionAction(_ id: UUID) -> CommandPaletteActionExecutor.Action? {
        guard let item = menuItems.first(where: { $0.id == id }),
              let menuFocusTarget = focusSession.menuFocusTarget
        else {
            return nil
        }
        return .pressMenu(menuFocusTarget, item.axElement)
    }

    private func clipboardSelectionAction(
        _ id: UUID,
        trigger: CommandPaletteSelectionTrigger
    ) -> CommandPaletteActionExecutor.Action? {
        guard let wmController,
              isClipboardHistoryEnabled,
              clipboardItems.contains(where: { $0.id == id })
        else {
            return nil
        }
        switch trigger {
        case .primary,
             .reveal:
            return .copyClipboard(wmController, id)
        case .alternate,
             .alternateLeft:
            return .pasteClipboard(wmController, id, focusSession.clipboardPasteTarget(), false)
        case .summonJoinRight,
             .summonJoinLeft:
            return nil
        }
    }

    private func commandSelectionAction(_ id: String) -> CommandPaletteActionExecutor.Action? {
        guard let wmController,
              let item = commandItems.first(where: { $0.id == id }),
              item.isLayoutCompatible
        else {
            return nil
        }
        let target = [.openSettings, .openWelcome, .openCommunity].contains(item.spec.command) ? nil : focusSession
            .restoreFocusTarget
        return .command(wmController, item.spec.command, target)
    }

    private func resolvedLauncherSelectionAction(
        for trigger: CommandPaletteSelectionTrigger
    ) -> CommandPaletteActionExecutor.Action? {
        guard launcherPublishedGeneration == launcherRequestGeneration else { return nil }
        switch selectedItemID {
        case let .launcherEntry(id)? where selectedMode == .applications:
            guard let entry = launcherSavedEntries.first(where: { $0.id == id }) else { return nil }
            return launcherEntryAction(entry, trigger: trigger)
        case let .application(sectionID, id)? where selectedMode == .applications:
            return applicationResult(sectionID, id).flatMap { applicationAction($0, trigger: trigger) }
        case let .file(sectionID, id)? where selectedMode == .files:
            return fileResult(sectionID, id).flatMap { fileAction($0, trigger: trigger) }
        default:
            return nil
        }
    }

    private func launcherEntryAction(
        _ entry: LauncherEntry,
        trigger: CommandPaletteSelectionTrigger
    ) -> CommandPaletteActionExecutor.Action? {
        guard let wmController else { return nil }
        if trigger == .reveal {
            guard !entry.path.isEmpty else { return nil }
            return .revealFile(URL(fileURLWithPath: LauncherPaths.expanded(entry.path)))
        }
        if !trigger.joinsSideColumn,
           entry.kind == .application,
           let side = trigger.summonSide,
           let url = ApplicationCatalogFilter.resolvedBundleURL(LauncherPaths.expanded(entry.path)),
           let action = summonRunningApplicationAction(
               LauncherApplicationResult(
                   bundleURL: url,
                   bundleIdentifier: Bundle(url: url)?.bundleIdentifier,
                   displayName: entry.name
               ),
               side: side,
               controller: wmController
           )
        {
            return action
        }
        return .launchEntry(wmController, entry, searchText)
    }

    private func applicationAction(
        _ item: LauncherApplicationResult,
        trigger: CommandPaletteSelectionTrigger
    ) -> CommandPaletteActionExecutor.Action? {
        guard let wmController else { return nil }
        if trigger == .reveal {
            return .revealApplication(item.bundleURL)
        }
        if !trigger.joinsSideColumn,
           let side = trigger.summonSide,
           let action = summonRunningApplicationAction(item, side: side, controller: wmController)
        {
            return action
        }
        return .openApplication(wmController, item, searchText)
    }

    private func summonRunningApplicationAction(
        _ item: LauncherApplicationResult,
        side: WindowSummonSide,
        controller wmController: WMController
    ) -> CommandPaletteActionExecutor.Action? {
        guard let pid = environment.runningApplicationForResult(item),
              let handle = environment.mostRecentWindowForPID(wmController, pid),
              let entry = wmController.workspaceManager.entry(for: handle.id),
              entry.layoutReason == .standard,
              !wmController.workspaceManager.isAppHidden(pid: pid),
              entry.mode == .tiling
        else {
            return nil
        }
        if isCurrentWorkspaceEmpty, let workspaceId = focusSession.workspaceId {
            return .moveWindowToWorkspace(wmController, handle, workspaceId)
        }
        guard let summonAnchor = focusSession.summonAnchor,
              summonAnchor.token != handle.id,
              wmController.workspaceManager.entry(for: summonAnchor.token) != nil
        else {
            return nil
        }
        return side == .left
            ? .summonWindowLeft(wmController, handle, summonAnchor)
            : .summonWindowRight(wmController, handle, summonAnchor)
    }

    private func fileAction(
        _ item: LauncherFileResult,
        trigger: CommandPaletteSelectionTrigger
    ) -> CommandPaletteActionExecutor.Action? {
        guard let wmController else { return nil }
        return trigger == .reveal ? .revealFile(item.fileURL) : .openFile(wmController, item, searchText)
    }

    func applicationResult(_ sectionID: LauncherSectionID, _ id: String) -> LauncherApplicationResult? {
        applicationSections.first(where: { $0.id == sectionID })?.items.first(where: { $0.id == id })
    }

    func fileResult(_ sectionID: LauncherSectionID, _ id: String) -> LauncherFileResult? {
        fileSections.first(where: { $0.id == sectionID })?.items.first(where: { $0.id == id })
    }

    func currentSelectionList() -> [CommandPaletteSelectionID] {
        if isUnifiedSearch {
            return unifiedSelectionList
        }
        switch selectedMode {
        case .windows:
            return filteredWindowItems.map { CommandPaletteSelectionID.window($0.id) }
                + filteredBrowserTabs.map { CommandPaletteSelectionID.browserTab($0.id) }
        case .menu:
            return filteredMenuItems.map { CommandPaletteSelectionID.menu($0.id) }
        case .clipboard:
            guard isClipboardHistoryEnabled else { return [] }
            return filteredClipboardItems.map { CommandPaletteSelectionID.clipboard($0.id) }
        case .commands:
            return filteredCommandItems.filter(\.isLayoutCompatible).map { CommandPaletteSelectionID.command($0.id) }
        case .applications:
            if launcherFilter == .cli { return launcherExecutables.map { .executable($0.path) } }
            return launcherSavedEntries.map { .launcherEntry($0.id) } + displayedApplicationSections
                .flatMap { section in
                    section.items.map { .application(section.id, $0.id) }
                }
        case .files:
            return fileSections.flatMap { section in
                section.items.map { .file(section.id, $0.id) }
            }
        case .groups:
            return filteredGroupItems.map { .group($0.id) }
        case .recipes:
            return filteredRecipeItems.map { .recipe($0.id) }
        case .scripts:
            return filteredScriptItems.map { .scriptItem($0.id) }
        }
    }

    func updateSelectionAfterFilterChange() {
        let selectionList = currentSelectionList()
        updateShellSelectionIndex(selectionList)
        if isUnifiedSearch, let selectedItemID, !selectionList.contains(selectedItemID) {
            unifiedSelectionFollowsFirstRow = true
        }
        if selectionList.isEmpty {
            selectedItemID = nil
            return
        }

        if isUnifiedSearch, unifiedSelectionFollowsFirstRow {
            selectedItemID = selectionList.first
        } else if let selectedItemID, !selectionList.contains(selectedItemID) {
            self.selectedItemID = selectionList.first
        } else if selectedItemID == nil {
            selectedItemID = selectionList.first
        }
    }
}
