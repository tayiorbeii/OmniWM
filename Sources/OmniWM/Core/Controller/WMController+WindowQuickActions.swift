// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation

struct WindowQuickActionAppChoice: Equatable {
    let displayName: String
    let bundleId: String?
    let hostedAppId: String?
    let pid: pid_t
    let windowCount: Int

    init(
        displayName: String,
        bundleId: String?,
        hostedAppId: String? = nil,
        pid: pid_t,
        windowCount: Int
    ) {
        self.displayName = displayName
        self.bundleId = bundleId
        self.hostedAppId = hostedAppId
        self.pid = pid
        self.windowCount = windowCount
    }
}

struct WindowQuickActionWindowChoice: Equatable {
    let token: WindowToken
    let title: String
    let appName: String
    let workspaceName: String
}

private struct FocusedAppIdentity {
    let bundleId: String?
    let hostedAppId: String?
    let pid: pid_t

    var groupKey: String {
        if let hostedAppId {
            return "hosted:\(hostedAppId)"
        }
        if let bundleId {
            return "bundle:\(bundleId)"
        }
        return "pid:\(pid)"
    }
}

extension WMController {
    static let finderBundleID = "com.apple.finder"

    func gatherFinderWindows() -> ExternalCommandResult {
        gatherAppWindows(bundleId: Self.finderBundleID)
    }

    func gatherFocusedAppWindows() -> ExternalCommandResult {
        guard let target = resolvedFocusedAppIdentity() else { return .notFound }
        return gatherAppWindows(
            bundleId: target.bundleId,
            hostedAppId: target.hostedAppId,
            pid: target.pid
        )
    }

    func gatherAppWindows(
        bundleId: String? = nil,
        hostedAppId: String? = nil,
        pid: pid_t? = nil
    ) -> ExternalCommandResult {
        guard bundleId != nil || hostedAppId != nil || pid != nil else { return .notFound }
        guard let destination = niriLayoutHandler.gatherDestination() else { return .notFound }
        guard workspaceManager.activeLayoutKind(for: destination.workspaceId) == .niri else {
            return .ignoredLayoutMismatch
        }
        let tokens = gatherEligibleTokens(
            matchingBundleId: bundleId,
            hostedAppId: hostedAppId,
            pid: pid,
            destinationWorkspaceId: destination.workspaceId
        )
        guard !tokens.isEmpty else { return .notFound }

        guard let layoutStart = gatherHistoryStart(
            for: tokens, destinationWorkspaceId: destination.workspaceId
        ) else {
            return .windowActionFailed
        }
        switch niriLayoutHandler.gatherWindows(tokens, from: .all, into: destination, overflowPolicy: .tabColumn) {
        case let .gathered(plan):
            niriLayoutHandler.reconcileGatheredWorkspaces(for: plan, controller: self)
            niriLayoutHandler.recordLayoutChange(since: layoutStart)
            return .executed
        case .unchanged:
            return .noChange
        case .refused(.unsupportedLayout):
            return .ignoredLayoutMismatch
        case .refused:
            return .windowActionFailed
        }
    }

    func gatherableAppChoices() -> [WindowQuickActionAppChoice] {
        let entries = orderedAllEntries().filter(isGatherableQuickActionEntry)
        return groupedAppChoices(from: entries)
    }

    func closeAllFocusedAppWindows(closeHandle: ((WindowHandle) -> Bool)? = nil) -> ExternalCommandResult {
        guard let target = resolvedFocusedAppIdentity(),
              target.hostedAppId == nil
        else {
            return .notFound
        }
        return closeAllAppWindows(bundleId: target.bundleId, pid: target.pid, closeHandle: closeHandle)
    }

    func closeAllAppWindows(
        bundleId: String? = nil,
        pid: pid_t? = nil,
        closeHandle: ((WindowHandle) -> Bool)? = nil
    ) -> ExternalCommandResult {
        guard bundleId != nil || pid != nil else { return .notFound }
        let handles = closableHandles(matchingBundleId: bundleId, pid: pid)
        guard !handles.isEmpty else { return .notFound }

        let performClose = closeHandle ?? { [weak self] handle in
            self?.windowActionHandler.closeWindow(handle: handle) ?? false
        }
        var closedAny = false
        for handle in handles where performClose(handle) {
            closedAny = true
        }
        return closedAny ? .executed : .windowActionFailed
    }

    func closableAppChoices() -> [WindowQuickActionAppChoice] {
        let entries = orderedAllEntries().filter { entry in
            !isOwnProcessWindow(entry) && workspaceManager.handle(for: entry.token) != nil
        }
        return groupedAppChoices(from: entries)
    }

    func summonJoinWindowChoices(anchorToken: WindowToken) -> [WindowQuickActionWindowChoice] {
        let anchorWorkspaceId = workspaceManager.entry(for: anchorToken)?.workspaceId
        return orderedAllEntries(prioritizing: anchorWorkspaceId).compactMap { entry in
            guard entry.token != anchorToken,
                  isSummonJoinTargetEligible(entry.token)
            else {
                return nil
            }
            let presentation = appInfoCache.presentation(
                for: entry,
                title: AXWindowService.titlePreferFast(windowId: UInt32(entry.windowId))
            )
            let appName = presentation.name ?? "App"
            let rawTitle = presentation.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let title = rawTitle.isEmpty ? appName : rawTitle
            let workspaceName = workspaceManager.descriptor(for: entry.workspaceId)?.name ?? "?"
            return WindowQuickActionWindowChoice(
                token: entry.token,
                title: title,
                appName: appName,
                workspaceName: workspaceName
            )
        }
    }

    func isSummonJoinTargetEligible(
        _ token: WindowToken,
        expectedHandle: WindowHandle? = nil
    ) -> Bool {
        guard let entry = workspaceManager.entry(for: token),
              let liveHandle = workspaceManager.handle(for: token),
              expectedHandle == nil || liveHandle === expectedHandle
        else {
            return false
        }
        return isSummonJoinEntryEligible(entry, in: entry.workspaceId)
    }

    func isSummonJoinAnchorEligible(
        _ anchorToken: WindowToken,
        in workspaceId: WorkspaceDescriptor.ID
    ) -> Bool {
        guard let entry = workspaceManager.entry(for: anchorToken),
              entry.workspaceId == workspaceId,
              workspaceManager.handle(for: anchorToken) != nil
        else {
            return false
        }
        return isSummonJoinEntryEligible(entry, in: workspaceId)
    }

    private func isSummonJoinEntryEligible(
        _ entry: WindowState,
        in workspaceId: WorkspaceDescriptor.ID
    ) -> Bool {
        let token = entry.token
        guard entry.layoutReason == .standard,
              entry.mode == .tiling,
              workspaceManager.nativeFullscreenRecord(for: token) == nil,
              entry.hiddenState?.isScratchpad != true,
              workspaceManager.scratchpadIndex(for: token) == nil,
              !workspaceManager.isWindowSuppressedByMacOS(token),
              !entry.observedState.isMinimized,
              !entry.observedState.isNativeWithdrawn,
              !workspaceManager.isAppHidden(pid: entry.pid)
        else {
            return false
        }
        switch workspaceManager.activeLayoutKind(for: workspaceId) {
        case .niri:
            return niriEngine?.findNode(for: token, in: workspaceId)?.isFullscreen != true
        case .dwindle:
            return dwindleEngine?.isWindowFullscreen(token, in: workspaceId) != true
        }
    }

    private func resolvedFocusedAppIdentity() -> FocusedAppIdentity? {
        if case let .external(identity) = workspaceManager.nativeFocusOwner {
            guard let resolvedPid = commandHandler.frontmostAppPidProvider?()
                ?? identity.pid
                ?? NSWorkspace.shared.frontmostApplication?.processIdentifier,
                resolvedPid != ProcessInfo.processInfo.processIdentifier
            else {
                return nil
            }
            let bundleId = appInfoCache.bundleId(for: resolvedPid)
                ?? NSRunningApplication(processIdentifier: resolvedPid)?.bundleIdentifier
            return FocusedAppIdentity(bundleId: bundleId, hostedAppId: nil, pid: resolvedPid)
        }
        if let token = focusedManagedTokenForCommand(),
           let entry = workspaceManager.entry(for: token),
           workspaceManager.monitors.isEmpty || workspaceManager.visibleWorkspaceIds().contains(entry.workspaceId)
        {
            if let hosted = entry.target.hostedMetadata {
                return FocusedAppIdentity(bundleId: nil, hostedAppId: hosted.appId, pid: token.pid)
            }
            return FocusedAppIdentity(
                bundleId: appInfoCache.bundleId(for: token.pid),
                hostedAppId: nil,
                pid: token.pid
            )
        }
        if let pid = commandHandler.frontmostAppPidProvider?() {
            guard pid != ProcessInfo.processInfo.processIdentifier else { return nil }
            let bundleId = appInfoCache.bundleId(for: pid)
                ?? NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
            return FocusedAppIdentity(bundleId: bundleId, hostedAppId: nil, pid: pid)
        }
        if let frontmost = NSWorkspace.shared.frontmostApplication,
           frontmost.processIdentifier != ProcessInfo.processInfo.processIdentifier
        {
            let pid = frontmost.processIdentifier
            return FocusedAppIdentity(
                bundleId: appInfoCache.bundleId(for: pid) ?? frontmost.bundleIdentifier,
                hostedAppId: nil,
                pid: pid
            )
        }
        return nil
    }

    func moveCommandPaletteWindowToEmptyWorkspace(
        _ handle: WindowHandle,
        to workspaceId: WorkspaceDescriptor.ID
    ) -> Bool {
        guard workspaceManager.windowCount(in: workspaceId) == 0,
              workspaceManager.handle(for: handle.id) === handle,
              let entry = workspaceManager.entry(for: handle),
              entry.layoutReason == .standard,
              !workspaceManager.isAppHidden(pid: handle.id.pid),
              entry.workspaceId != workspaceId
        else { return false }
        let sourceWorkspaceId = entry.workspaceId
        let destinationIsNiri = workspaceManager.activeLayoutKind(for: workspaceId) == .niri
        let sourceIsNiri = workspaceManager.activeLayoutKind(for: sourceWorkspaceId) == .niri
        var layoutStart: NiriLayoutChangeStart?
        if destinationIsNiri, sourceIsNiri {
            guard let engine = niriEngine,
                  !engine.hasLiveDragPlaceholders(in: workspaceId),
                  !engine.hasLiveDragPlaceholders(in: sourceWorkspaceId),
                  let start = niriLayoutHandler.layoutChangeStartCoveringEveryNiriWorkspace(in: workspaceId),
                  start.snapshots[workspaceId] != nil,
                  start.snapshots[sourceWorkspaceId] != nil
            else { return false }
            layoutStart = start
        } else if destinationIsNiri || sourceIsNiri {
            guard let engine = niriEngine else { return false }
            if destinationIsNiri, engine.hasLiveDragPlaceholders(in: workspaceId) { return false }
            if sourceIsNiri, engine.hasLiveDragPlaceholders(in: sourceWorkspaceId) { return false }
        }
        guard case .changed = workspaceNavigationHandler.commitWindowMove(
            handle: handle, toWorkspaceId: workspaceId
        ) else { return false }
        niriLayoutHandler.recordLayoutChange(since: layoutStart)
        return true
    }

    private func gatherHistoryStart(
        for tokens: [WindowToken],
        destinationWorkspaceId: WorkspaceDescriptor.ID
    ) -> NiriLayoutChangeStart? {
        guard let engine = niriEngine,
              !engine.hasLiveDragPlaceholders(in: destinationWorkspaceId),
              let layoutStart = niriLayoutHandler.layoutChangeStartCoveringEveryNiriWorkspace(
                  in: destinationWorkspaceId
              ),
              layoutStart.snapshots[destinationWorkspaceId] != nil
        else { return nil }
        let niriSources = Set(tokens.compactMap { token -> WorkspaceDescriptor.ID? in
            guard let wsId = workspaceManager.entry(for: token)?.workspaceId,
                  workspaceManager.activeLayoutKind(for: wsId) == .niri
            else { return nil }
            return wsId
        })
        guard niriSources.allSatisfy({
            !engine.hasLiveDragPlaceholders(in: $0) && layoutStart.snapshots[$0] != nil
        }) else { return nil }
        return layoutStart
    }

    private func entryMatchesApp(
        _ entry: WindowState,
        bundleId: String?,
        hostedAppId: String?,
        pid: pid_t?
    ) -> Bool {
        if let hostedAppId {
            return entry.target.hostedMetadata?.appId == hostedAppId
        }
        guard entry.target.hostedMetadata == nil else { return false }
        if let bundleId {
            return appInfoCache.bundleId(for: entry.pid) == bundleId
        }
        return pid != nil && entry.pid == pid
    }

    private func isOwnProcessWindow(_ entry: WindowState) -> Bool {
        if entry.pid == ProcessInfo.processInfo.processIdentifier {
            return true
        }
        if let ownBundleID = Bundle.main.bundleIdentifier,
           entry.target.hostedMetadata == nil,
           appInfoCache.bundleId(for: entry.pid) == ownBundleID
        {
            return true
        }
        return false
    }

    private func orderedAllEntries(prioritizing firstWorkspaceId: WorkspaceDescriptor.ID? = nil) -> [WindowState] {
        let grouped = Dictionary(grouping: workspaceManager.allEntries(), by: \.workspaceId)
        return orderedWorkspaceIds(prioritizing: firstWorkspaceId, entriesByWorkspace: grouped).flatMap { workspaceId in
            orderedEntries(in: workspaceId, entries: grouped[workspaceId] ?? [])
        }
    }

    private func orderedWorkspaceIds(
        prioritizing firstWorkspaceId: WorkspaceDescriptor.ID? = nil,
        entriesByWorkspace: [WorkspaceDescriptor.ID: [WindowState]]
    ) -> [WorkspaceDescriptor.ID] {
        var orderedIds: [WorkspaceDescriptor.ID] = []
        var seen: Set<WorkspaceDescriptor.ID> = []
        if let firstWorkspaceId, entriesByWorkspace[firstWorkspaceId] != nil, seen.insert(firstWorkspaceId).inserted {
            orderedIds.append(firstWorkspaceId)
        }
        for workspace in workspaceManager.workspaces where seen.insert(workspace.id).inserted {
            orderedIds.append(workspace.id)
        }
        let remaining = entriesByWorkspace.keys
            .filter { !seen.contains($0) }
            .sorted { $0.uuidString < $1.uuidString }
        orderedIds.append(contentsOf: remaining)
        return orderedIds
    }

    private func orderedEntries(
        in workspaceId: WorkspaceDescriptor.ID,
        entries: [WindowState]
    ) -> [WindowState] {
        var rankByToken: [WindowToken: Int] = [:]
        if workspaceManager.activeLayoutKind(for: workspaceId) == .niri,
           let engine = niriEngine
        {
            for (index, node) in engine.columns(in: workspaceId).flatMap(\.windowNodes).enumerated() {
                rankByToken[node.token] = index
            }
        }
        return entries.sorted { lhs, rhs in
            let lhsRank = rankByToken[lhs.token] ?? Int.max
            let rhsRank = rankByToken[rhs.token] ?? Int.max
            if lhsRank != rhsRank { return lhsRank < rhsRank }
            if lhs.pid != rhs.pid { return lhs.pid < rhs.pid }
            return lhs.windowId < rhs.windowId
        }
    }

    private func isGatherableQuickActionEntry(_ entry: WindowState) -> Bool {
        guard workspaceManager.handle(for: entry.token) != nil,
              niriLayoutHandler.gatherStateIssue(for: entry, manager: workspaceManager) == nil,
              let engine = niriEngine,
              let node = engine.findNode(for: entry.token, in: entry.workspaceId),
              engine.findColumn(containing: node, in: entry.workspaceId) != nil,
              !node.isFullscreen
        else {
            return false
        }
        return true
    }

    private func gatherEligibleTokens(
        matchingBundleId bundleId: String?,
        hostedAppId: String?,
        pid: pid_t?,
        destinationWorkspaceId: WorkspaceDescriptor.ID
    ) -> [WindowToken] {
        var seen: Set<WindowToken> = []
        return orderedAllEntries(prioritizing: destinationWorkspaceId).compactMap { entry in
            guard entryMatchesApp(entry, bundleId: bundleId, hostedAppId: hostedAppId, pid: pid),
                  isGatherableQuickActionEntry(entry),
                  seen.insert(entry.token).inserted
            else {
                return nil
            }
            return entry.token
        }
    }

    private func closableHandles(matchingBundleId bundleId: String?, pid: pid_t?) -> [WindowHandle] {
        if let bundleId, bundleId == Bundle.main.bundleIdentifier {
            return []
        }
        if bundleId == nil, pid == ProcessInfo.processInfo.processIdentifier {
            return []
        }
        var seen: Set<WindowToken> = []
        return orderedAllEntries().compactMap { entry in
            guard !isOwnProcessWindow(entry),
                  entryMatchesApp(entry, bundleId: bundleId, hostedAppId: nil, pid: pid),
                  seen.insert(entry.token).inserted
            else {
                return nil
            }
            return workspaceManager.handle(for: entry.token)
        }
    }

    private func groupedAppChoices(from entries: [WindowState]) -> [WindowQuickActionAppChoice] {
        let focusedKey = resolvedFocusedAppIdentity()?.groupKey
        var order: [String] = []
        var choicesByKey: [String: WindowQuickActionAppChoice] = [:]
        for entry in entries {
            let hosted = entry.target.hostedMetadata
            let bundleId = hosted == nil ? appInfoCache.bundleId(for: entry.pid) : nil
            let identity = FocusedAppIdentity(bundleId: bundleId, hostedAppId: hosted?.appId, pid: entry.pid)
            let key = identity.groupKey
            if let existing = choicesByKey[key] {
                choicesByKey[key] = WindowQuickActionAppChoice(
                    displayName: existing.displayName, bundleId: existing.bundleId,
                    hostedAppId: existing.hostedAppId, pid: existing.pid,
                    windowCount: existing.windowCount + 1
                )
                continue
            }
            order.append(key)
            choicesByKey[key] = WindowQuickActionAppChoice(
                displayName: appDisplayName(for: entry, bundleId: bundleId),
                bundleId: bundleId, hostedAppId: hosted?.appId, pid: entry.pid, windowCount: 1
            )
        }
        return order.compactMap { key in choicesByKey[key].map { (key, $0) } }.sorted { lhs, rhs in
            let lhsFocused = lhs.0 == focusedKey
            let rhsFocused = rhs.0 == focusedKey
            if lhsFocused != rhsFocused { return lhsFocused }
            let nameOrder = lhs.1.displayName.localizedCaseInsensitiveCompare(rhs.1.displayName)
            if nameOrder != .orderedSame { return nameOrder == .orderedAscending }
            if lhs.0 != rhs.0 { return lhs.0 < rhs.0 }
            return lhs.1.pid < rhs.1.pid
        }.map(\.1)
    }

    private func appDisplayName(for entry: WindowState, bundleId: String?) -> String {
        if let hosted = entry.target.hostedMetadata {
            let trimmed = hosted.title.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? hosted.appId : trimmed
        }
        return appInfoCache.name(for: entry.pid) ?? bundleId ?? "PID \(entry.pid)"
    }
}
