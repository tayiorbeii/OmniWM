// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Observation

@MainActor
@Observable
final class CommandPaletteChromeTabSession {
    var tabs: [CommandPaletteBrowserTabItem] = []
    var filteredTabs: [CommandPaletteBrowserTabItem] = []
    var isLoading = false

    @ObservationIgnored var loadStarted = false
    @ObservationIgnored var generation: UInt64 = 0
    @ObservationIgnored var loadTask: Task<Void, Never>?
    @ObservationIgnored var shellRowCache: [String: ShellCommandPaletteData.Row] = [:]

    func reset() {
        generation &+= 1
        loadTask?.cancel()
        loadTask = nil
        loadStarted = false
        isLoading = false
        tabs = []
        filteredTabs = []
        shellRowCache.removeAll(keepingCapacity: true)
    }

    func updateFilter(query: String) {
        filteredTabs = CommandPaletteSearch.filterBrowserTabItems(tabs, query: query)
    }
}

extension CommandPaletteController {
    var browserTabs: [CommandPaletteBrowserTabItem] {
        get { chromeTabSession.tabs }
        set {
            chromeTabSession.tabs = newValue
            chromeTabSession.shellRowCache.removeAll(keepingCapacity: true)
            filterInputDidChange()
        }
    }

    var filteredBrowserTabs: [CommandPaletteBrowserTabItem] {
        chromeTabSession.filteredTabs
    }

    var hasChromeWindows: Bool {
        windows.contains { $0.bundleIdentifier == ChromeAppleScriptBridge.googleChromeBundleId }
    }

    var hasUnindexedChromeWindows: Bool {
        guard let wmController, hasChromeWindows else { return false }
        return wmController.chromeTabRegistry.unindexedChromeWindowCount(in: wmController) > 0
    }

    func resetChromeTabsSession() {
        chromeTabSession.reset()
    }

    func handleModeSearchTextDidChange(from oldValue: String) {
        if selectedMode == .windows, searchText != oldValue {
            selectedItemID = nil
            startChromeTabsLoadIfNeeded()
        }
        filterInputDidChange()
    }

    func startChromeTabsLoadIfNeeded() {
        guard isVisible,
              !chromeTabSession.loadStarted,
              let wmController,
              hasChromeWindows,
              !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              selectedMode == .windows || (isUnifiedSearch && unifiedSearchedModes.contains(.windows))
        else {
            return
        }

        chromeTabSession.loadStarted = true
        chromeTabSession.isLoading = true
        let generation = chromeTabSession.generation
        let snapshots = wmController.chromeWindowSnapshots()
        let fetchChromeTabs = environment.fetchChromeTabs

        chromeTabSession.loadTask = Task { @MainActor [weak self] in
            let entries = try? await fetchChromeTabs(wmController, snapshots)
            guard let self,
                  !Task.isCancelled,
                  self.isVisible,
                  self.chromeTabSession.generation == generation
            else {
                return
            }
            self.chromeTabSession.isLoading = false
            guard let entries else { return }
            self.browserTabs = entries.map { entry in
                CommandPaletteBrowserTabItem(
                    id: entry.tabId,
                    chromeWindowId: entry.chromeWindowId,
                    title: entry.title,
                    url: entry.url,
                    profileName: entry.profileName,
                    windowToken: entry.windowToken,
                    workspaceName: entry.workspaceName
                )
            }
        }
    }

    func indexChromeWindows() {
        guard let wmController else { return }
        dismiss(reason: .selection)
        let indexAction = environment.indexChromeWindows
        Task { @MainActor in
            _ = await indexAction(wmController)
        }
    }

    func allowsBrowserTabAlternateAction(_ item: CommandPaletteBrowserTabItem) -> Bool {
        guard let token = item.windowToken,
              let windowItem = windows.first(where: { $0.id == token })
        else {
            return false
        }
        return allowsWindowAlternateAction(windowItem)
    }

    func resolvedBrowserTabSelectionAction(
        _ tabId: String,
        for trigger: CommandPaletteSelectionTrigger
    ) -> CommandPaletteActionExecutor.Action? {
        guard let wmController,
              let item = browserTabs.first(where: { $0.id == tabId })
        else {
            return nil
        }
        if trigger.joinsSideColumn {
            return resolvedBrowserTabSummonJoinAction(item: item, trigger: trigger, wmController: wmController)
        }
        let effectiveTrigger: CommandPaletteSelectionTrigger = if trigger.summonSide != nil {
            allowsBrowserTabAlternateAction(item) ? trigger : .primary
        } else {
            trigger
        }
        let emptyWorkspaceId = effectiveTrigger.summonSide != nil && isCurrentWorkspaceEmpty
            ? focusSession.workspaceId
            : nil
        let summonAnchor = effectiveTrigger.summonSide != nil && emptyWorkspaceId == nil
            ? focusSession.summonAnchor
            : nil
        return .selectChromeTab(
            CommandPaletteChromeTabActionRequest(
                controller: wmController,
                tab: item,
                trigger: effectiveTrigger,
                summonAnchor: summonAnchor,
                emptyWorkspaceId: emptyWorkspaceId
            )
        )
    }

    private func resolvedBrowserTabSummonJoinAction(
        item: CommandPaletteBrowserTabItem,
        trigger: CommandPaletteSelectionTrigger,
        wmController: WMController
    ) -> CommandPaletteActionExecutor.Action? {
        guard allowsBrowserTabAlternateAction(item),
              let linkedToken = item.windowToken,
              wmController.isSummonJoinTargetEligible(linkedToken)
        else {
            return nil
        }
        let emptyWorkspaceId = isCurrentWorkspaceEmpty ? focusSession.workspaceId : nil
        let summonAnchor = emptyWorkspaceId == nil ? focusSession.summonAnchor : nil
        if let emptyWorkspaceId {
            guard wmController.workspaceManager.activeLayoutKind(for: emptyWorkspaceId) == .niri else {
                return nil
            }
        } else {
            guard let anchor = summonAnchor,
                  wmController.isSummonJoinAnchorEligible(anchor.token, in: anchor.workspaceId),
                  wmController.workspaceManager.activeLayoutKind(for: anchor.workspaceId) == .niri
            else {
                return nil
            }
        }
        return .selectChromeTab(
            CommandPaletteChromeTabActionRequest(
                controller: wmController,
                tab: item,
                trigger: trigger,
                summonAnchor: summonAnchor,
                emptyWorkspaceId: emptyWorkspaceId
            )
        )
    }

    func cachedShellRow(_ item: CommandPaletteBrowserTabItem) -> ShellCommandPaletteData.Row {
        if let cached = chromeTabSession.shellRowCache[item.id] { return cached }
        let row = Self.browserTabShellRow(item)
        chromeTabSession.shellRowCache[item.id] = row
        return row
    }

    private static func browserTabShellRow(_ item: CommandPaletteBrowserTabItem) -> ShellCommandPaletteData.Row {
        var badges: [ShellCommandPaletteData.Badge] = [
            .init(text: "Tab", tone: .neutral, symbol: "globe")
        ]
        if let workspaceName = item.workspaceName, !workspaceName.isEmpty {
            badges.append(.init(text: workspaceName, tone: .neutral, symbol: nil))
        }
        let profileLabel = item.profileName ?? "Unindexed profile"
        let displayURL = compactDisplayURL(item.url)
        let subtitle = displayURL.isEmpty ? "Chrome tab · \(profileLabel)" : "\(profileLabel) · \(displayURL)"
        return ShellCommandPaletteData.Row(
            id: "chrome-tab-" + item.id,
            kind: .window,
            title: item.title.isEmpty ? item.url : item.title,
            subtitle: subtitle,
            icon: .init(
                app: item.bundleIdentifier,
                pid: item.windowToken?.pid,
                symbol: nil
            ),
            badges: badges,
            marks: [],
            hint: nil,
            hintShortcut: nil,
            selected: false,
            enabled: true
        )
    }

    private static func compactDisplayURL(_ rawURL: String) -> String {
        let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if let parsed = URL(string: trimmed), let host = parsed.host, !host.isEmpty {
            let path = parsed.path == "/" ? "" : parsed.path
            return host + path
        }
        return trimmed
    }
}

extension CommandPaletteSearch {
    private struct BrowserTabSearchMatch {
        let item: CommandPaletteBrowserTabItem
        let score: Int
        let index: Int
    }

    static func filterBrowserTabItems(
        _ items: [CommandPaletteBrowserTabItem],
        query rawQuery: String
    ) -> [CommandPaletteBrowserTabItem] {
        let trimmedQuery = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedQuery.isEmpty else { return [] }
        let words = trimmedQuery.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return [] }

        let scored = items.enumerated().compactMap { index, item -> BrowserTabSearchMatch? in
            guard let score = browserTabSearchScore(item, words: words) else { return nil }
            return BrowserTabSearchMatch(item: item, score: score, index: index)
        }
        return scored.sorted { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.index < rhs.index
        }.map(\.item)
    }

    private static func browserTabSearchScore(
        _ item: CommandPaletteBrowserTabItem,
        words: [String]
    ) -> Int? {
        let fields = [
            item.title.lowercased(),
            item.profileName?.lowercased() ?? "",
            item.url.lowercased(),
            item.appName.lowercased(),
            "chrome tab",
            item.workspaceName?.lowercased() ?? ""
        ]
        var totalScore = 0
        for word in words {
            var bestWordScore = 0
            for (fieldIndex, field) in fields.enumerated() where !field.isEmpty {
                let weight = max(1, 6 - fieldIndex)
                if field == word {
                    bestWordScore = max(bestWordScore, 90 + weight)
                } else if field.hasPrefix(word) {
                    bestWordScore = max(bestWordScore, 60 + weight)
                } else if field.contains(word) {
                    bestWordScore = max(bestWordScore, 30 + weight)
                }
            }
            guard bestWordScore > 0 else { return nil }
            totalScore += bestWordScore
        }
        return totalScore
    }
}
