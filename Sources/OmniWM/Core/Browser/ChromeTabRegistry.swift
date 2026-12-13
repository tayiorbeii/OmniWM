// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import ApplicationServices
import Foundation

struct ChromeWindowSnapshot: Equatable {
    let token: WindowToken
    let title: String
    let profileName: String?
    let workspaceName: String
}

struct ChromeTabEntry: Identifiable, Equatable, Hashable {
    let tabId: String
    let chromeWindowId: String
    let title: String
    let url: String
    let profileName: String?
    let windowToken: WindowToken?
    let workspaceName: String?

    var id: String {
        tabId
    }

    var isUnindexed: Bool {
        windowToken == nil
    }
}

struct ChromeWindowIndexSummary: Equatable, Sendable {
    let verifiedCount: Int
    let totalChromeWindows: Int
    let unindexedCount: Int
}

@MainActor
final class ChromeTabRegistry {
    private let bridge: ChromeAppleScriptBridge
    private let profileResolver: ChromeProfileResolver
    private var chromeWindowIdByToken: [WindowToken: String] = [:]
    private var tokenByChromeWindowId: [String: WindowToken] = [:]
    private var cachedProfileByToken: [WindowToken: String] = [:]
    private var focusLearnGeneration: UInt64 = 0
    private var focusLearnTask: Task<Void, Never>?

    init(
        bridge: ChromeAppleScriptBridge = ChromeAppleScriptBridge(),
        profileResolver: ChromeProfileResolver = ChromeProfileResolver()
    ) {
        self.bridge = bridge
        self.profileResolver = profileResolver
    }

    func profileName(
        for token: WindowToken,
        bundleId: String?,
        title: String?,
        axElement: AXUIElement?
    ) -> String? {
        guard bundleId == ChromeAppleScriptBridge.googleChromeBundleId else { return nil }
        if let resolved = profileResolver.profileName(forWindowTitle: title, axElement: nil) {
            cachedProfileByToken[token] = resolved
            return resolved
        }
        if let cached = cachedProfileByToken[token] {
            return cached
        }
        if let resolved = profileResolver.profileName(forWindowTitle: title, axElement: axElement) {
            cachedProfileByToken[token] = resolved
            return resolved
        }
        return nil
    }

    func recordAssociation(token: WindowToken, chromeWindowId: String) {
        guard ChromeAppleScriptBridge.isNumericIdentifier(chromeWindowId) else { return }
        if let previousWindowId = chromeWindowIdByToken[token], previousWindowId != chromeWindowId {
            tokenByChromeWindowId.removeValue(forKey: previousWindowId)
        }
        if let previousToken = tokenByChromeWindowId[chromeWindowId], previousToken != token {
            chromeWindowIdByToken.removeValue(forKey: previousToken)
        }
        chromeWindowIdByToken[token] = chromeWindowId
        tokenByChromeWindowId[chromeWindowId] = token
    }

    func associatedWindowToken(for chromeWindowId: String) -> WindowToken? {
        tokenByChromeWindowId[chromeWindowId]
    }

    func associatedChromeWindowId(for token: WindowToken) -> String? {
        chromeWindowIdByToken[token]
    }

    func pruneClosedWindows(liveTokens: Set<WindowToken>) {
        let staleTokens = chromeWindowIdByToken.keys.filter { !liveTokens.contains($0) }
        for token in staleTokens {
            if let chromeWindowId = chromeWindowIdByToken.removeValue(forKey: token) {
                tokenByChromeWindowId.removeValue(forKey: chromeWindowId)
            }
        }
        for token in cachedProfileByToken.keys where !liveTokens.contains(token) {
            cachedProfileByToken.removeValue(forKey: token)
        }
    }

    func observeFocusedWindow(_ token: WindowToken?, in controller: WMController) {
        focusLearnGeneration &+= 1
        focusLearnTask?.cancel()
        focusLearnTask = nil

        guard let token,
              controller.appInfoCache.bundleId(for: token.pid) == ChromeAppleScriptBridge.googleChromeBundleId,
              let entry = controller.workspaceManager.entry(for: token)
        else {
            return
        }

        let title = AXWindowService.titlePreferFast(windowId: UInt32(entry.windowId))
        _ = profileName(
            for: token,
            bundleId: ChromeAppleScriptBridge.googleChromeBundleId,
            title: title,
            axElement: entry.axRef?.element
        )

        let generation = focusLearnGeneration
        let bridge = self.bridge
        focusLearnTask = Task { @MainActor [weak self, weak controller] in
            guard let frontId = try? await bridge.frontWindowId(),
                  !Task.isCancelled,
                  let self,
                  let controller,
                  self.focusLearnGeneration == generation,
                  controller.workspaceManager.nativeManagedFocusToken == token,
                  controller.workspaceManager.entry(for: token) != nil
            else {
                return
            }
            self.recordAssociation(token: token, chromeWindowId: frontId)
        }
    }

    func loadTabs(matching windows: [ChromeWindowSnapshot]) async throws -> [ChromeTabEntry] {
        pruneClosedWindows(liveTokens: Set(windows.map(\.token)))
        let records = try await bridge.listTabs()
        return buildTabEntries(from: records, windows: windows)
    }

    func buildTabEntries(
        from records: [ChromeTabRecord],
        windows: [ChromeWindowSnapshot]
    ) -> [ChromeTabEntry] {
        let associatedByChromeWindowId = resolveWindowAssociations(for: records, windows: windows)
        return records.map { record in
            let window = associatedByChromeWindowId[record.chromeWindowId]
            return ChromeTabEntry(
                tabId: record.tabId,
                chromeWindowId: record.chromeWindowId,
                title: record.title,
                url: record.url,
                profileName: window?.profileName,
                windowToken: window?.token,
                workspaceName: window?.workspaceName
            )
        }
    }

    func resolveWindowAssociations(
        for records: [ChromeTabRecord],
        windows: [ChromeWindowSnapshot]
    ) -> [String: ChromeWindowSnapshot] {
        let windowsByToken = Dictionary(uniqueKeysWithValues: windows.map { ($0.token, $0) })
        var resolved: [String: ChromeWindowSnapshot] = [:]
        var usedTokens: Set<WindowToken> = []

        for (chromeWindowId, token) in tokenByChromeWindowId {
            guard let snapshot = windowsByToken[token] else { continue }
            resolved[chromeWindowId] = snapshot
            usedTokens.insert(token)
        }

        let unassociatedSnapshots = windows.filter { !usedTokens.contains($0.token) }
        guard !unassociatedSnapshots.isEmpty else { return resolved }

        let titleMatches = unambiguousTitleAssociations(
            records: records,
            alreadyResolved: Set(resolved.keys),
            unassociatedSnapshots: unassociatedSnapshots
        )
        for (chromeWindowId, snapshot) in titleMatches {
            resolved[chromeWindowId] = snapshot
        }
        return resolved
    }

    private func unambiguousTitleAssociations(
        records: [ChromeTabRecord],
        alreadyResolved: Set<String>,
        unassociatedSnapshots: [ChromeWindowSnapshot]
    ) -> [String: ChromeWindowSnapshot] {
        var activeTitleByChromeWindowId: [String: String] = [:]
        for record in records where !alreadyResolved.contains(record.chromeWindowId) {
            if record.isActiveInWindow {
                activeTitleByChromeWindowId[record.chromeWindowId] = normalizedMatchTitle(record.title)
            } else if activeTitleByChromeWindowId[record.chromeWindowId] == nil, !record.windowName.isEmpty {
                activeTitleByChromeWindowId[record.chromeWindowId] = normalizedMatchTitle(
                    ChromeProfileResolver.strippingChromeProductSuffix(from: record.windowName)
                )
            }
        }

        var chromeWindowIdsByTitle: [String: [String]] = [:]
        for (chromeWindowId, title) in activeTitleByChromeWindowId where !title.isEmpty {
            chromeWindowIdsByTitle[title, default: []].append(chromeWindowId)
        }

        var snapshotsByTitle: [String: [ChromeWindowSnapshot]] = [:]
        for snapshot in unassociatedSnapshots {
            let cleaned = normalizedMatchTitle(ChromeProfileResolver.strippingChromeProductSuffix(from: snapshot.title))
            guard !cleaned.isEmpty else { continue }
            snapshotsByTitle[cleaned, default: []].append(snapshot)
        }

        var resolved: [String: ChromeWindowSnapshot] = [:]
        for (title, chromeWindowIds) in chromeWindowIdsByTitle where chromeWindowIds.count == 1 {
            guard let matchingSnapshots = snapshotsByTitle[title], matchingSnapshots.count == 1 else { continue }
            resolved[chromeWindowIds[0]] = matchingSnapshots[0]
        }
        return resolved
    }

    func selectTab(tabId: String, activateWindow: Bool = true) async throws -> ChromeTabSelectionResult {
        try await bridge.selectTab(tabId: tabId, activateWindow: activateWindow)
    }

    func frontWindowId() async throws -> String? {
        try await bridge.frontWindowId()
    }

    func unindexedChromeWindowCount(in controller: WMController) -> Int {
        chromeWindowEntries(in: controller).filter { chromeWindowIdByToken[$0.token] == nil }.count
    }

    func indexUnassociatedChromeWindows(in controller: WMController) async -> ChromeWindowIndexSummary {
        let chromeEntries = chromeWindowEntries(in: controller)
        pruneClosedWindows(liveTokens: Set(controller.workspaceManager.allEntries().map(\.token)))
        let originToken = controller.workspaceManager.nativeManagedFocusToken
        let toIndex = chromeEntries.filter { chromeWindowIdByToken[$0.token] == nil }
        var verified = chromeEntries.count - toIndex.count

        for entry in toIndex {
            guard let handle = controller.workspaceManager.handle(for: entry.token),
                  controller.windowActionHandler.navigateToExplicitlySelectedWindow(handle: handle)
            else {
                continue
            }
            guard await waitForFocus(token: entry.token, in: controller),
                  let frontId = try? await bridge.frontWindowId(),
                  controller.workspaceManager.nativeManagedFocusToken == entry.token
            else {
                continue
            }
            let title = AXWindowService.titlePreferFast(windowId: UInt32(entry.windowId))
            _ = profileName(
                for: entry.token,
                bundleId: ChromeAppleScriptBridge.googleChromeBundleId,
                title: title,
                axElement: entry.axRef?.element
            )
            recordAssociation(token: entry.token, chromeWindowId: frontId)
            verified += 1
        }

        if let originToken,
           let originHandle = controller.workspaceManager.handle(for: originToken)
        {
            _ = controller.windowActionHandler.navigateToExplicitlySelectedWindow(handle: originHandle)
        }

        let total = chromeEntries.count
        return ChromeWindowIndexSummary(
            verifiedCount: verified,
            totalChromeWindows: total,
            unindexedCount: max(0, total - verified)
        )
    }

    private func chromeWindowEntries(in controller: WMController) -> [WindowState] {
        controller.workspaceManager.allEntries().filter { entry in
            entry.layoutReason == .standard
                && !entry.observedState.isNativeWithdrawn
                && controller.appInfoCache.bundleId(for: entry.pid) == ChromeAppleScriptBridge.googleChromeBundleId
        }
    }

    private func waitForFocus(token: WindowToken, in controller: WMController) async -> Bool {
        for _ in 0 ..< 20 {
            if controller.workspaceManager.nativeManagedFocusToken == token {
                return true
            }
            try? await Task.sleep(for: .milliseconds(25))
        }
        return controller.workspaceManager.nativeManagedFocusToken == token
    }

    private func normalizedMatchTitle(_ title: String) -> String {
        title.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
