// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation

struct WindowQuickActionAppChoice: Equatable {
    let displayName: String
    let bundleId: String?
    let pid: pid_t
    let windowCount: Int
}

struct WindowQuickActionWindowChoice: Equatable {
    let token: WindowToken
    let title: String
    let appName: String
    let workspaceName: String
}

extension WMController {
    static let finderBundleID = "com.apple.finder"

    func gatherFinderWindows() -> ExternalCommandResult {
        gatherAppWindows(bundleId: Self.finderBundleID)
    }

    func gatherFocusedAppWindows() -> ExternalCommandResult {
        guard let target = resolvedFocusedAppIdentity() else { return .notFound }
        return gatherAppWindows(bundleId: target.bundleId, pid: target.pid)
    }

    func gatherAppWindows(bundleId: String? = nil, pid: pid_t? = nil) -> ExternalCommandResult {
        guard bundleId != nil || pid != nil else { return .notFound }
        guard let destination = niriLayoutHandler.gatherDestination() else { return .notFound }
        guard workspaceManager.activeLayoutKind(for: destination.workspaceId) == .niri else {
            return .ignoredLayoutMismatch
        }
        let tokens = gatherEligibleTokens(
            matchingBundleId: bundleId,
            pid: pid,
            destinationWorkspaceId: destination.workspaceId
        )
        guard !tokens.isEmpty else { return .notFound }

        switch niriLayoutHandler.gatherWindows(tokens, from: .all, into: destination) {
        case .gathered:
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
        let entries = workspaceManager.allEntries().filter { entry in
            workspaceManager.handle(for: entry.token) != nil
                && niriLayoutHandler.gatherStateIssue(for: entry, manager: workspaceManager) == nil
        }
        return groupedAppChoices(from: entries)
    }

    func closeAllFocusedAppWindows(closeHandle: ((WindowHandle) -> Bool)? = nil) -> ExternalCommandResult {
        guard let target = resolvedFocusedAppIdentity() else { return .notFound }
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
        let entries = workspaceManager.allEntries().filter { entry in
            !isOwnProcessWindow(entry) && workspaceManager.handle(for: entry.token) != nil
        }
        return groupedAppChoices(from: entries)
    }

    func summonJoinWindowChoices(anchorToken: WindowToken) -> [WindowQuickActionWindowChoice] {
        workspaceManager.allEntries().compactMap { entry in
            guard entry.token != anchorToken,
                  entry.layoutReason == .standard,
                  entry.mode == .tiling,
                  entry.hiddenState?.isScratchpad != true,
                  workspaceManager.scratchpadIndex(for: entry.token) == nil,
                  !workspaceManager.isWindowSuppressedByMacOS(entry.token),
                  !workspaceManager.isAppHidden(pid: entry.pid),
                  workspaceManager.handle(for: entry.token) != nil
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

    private func resolvedFocusedAppIdentity() -> (bundleId: String?, pid: pid_t)? {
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
            return (bundleId, resolvedPid)
        }
        if let token = focusedManagedTokenForCommand(),
           let entry = workspaceManager.entry(for: token),
           workspaceManager.monitors.isEmpty || workspaceManager.visibleWorkspaceIds().contains(entry.workspaceId)
        {
            let bundleId = entry.target.hostedMetadata == nil
                ? appInfoCache.bundleId(for: token.pid)
                : nil
            return (bundleId, token.pid)
        }
        if let pid = commandHandler.frontmostAppPidProvider?() {
            guard pid != ProcessInfo.processInfo.processIdentifier else { return nil }
            let bundleId = appInfoCache.bundleId(for: pid)
                ?? NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
            return (bundleId, pid)
        }
        if let frontmost = NSWorkspace.shared.frontmostApplication,
           frontmost.processIdentifier != ProcessInfo.processInfo.processIdentifier
        {
            let pid = frontmost.processIdentifier
            return (appInfoCache.bundleId(for: pid) ?? frontmost.bundleIdentifier, pid)
        }
        return nil
    }

    private func entryMatchesApp(_ entry: WindowState, bundleId: String?, pid: pid_t?) -> Bool {
        if let bundleId {
            guard entry.target.hostedMetadata == nil else { return false }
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

    private func gatherEligibleTokens(
        matchingBundleId bundleId: String?,
        pid: pid_t?,
        destinationWorkspaceId: WorkspaceDescriptor.ID
    ) -> [WindowToken] {
        var workspaceOrder = [destinationWorkspaceId]
        for workspace in workspaceManager.workspaces where workspace.id != destinationWorkspaceId {
            workspaceOrder.append(workspace.id)
        }
        var groupedByWorkspace: [WorkspaceDescriptor.ID: [WindowToken]] = [:]
        var seen: Set<WindowToken> = []
        for entry in workspaceManager.allEntries() {
            guard entryMatchesApp(entry, bundleId: bundleId, pid: pid),
                  workspaceManager.handle(for: entry.token) != nil,
                  niriLayoutHandler.gatherStateIssue(for: entry, manager: workspaceManager) == nil,
                  seen.insert(entry.token).inserted
            else {
                continue
            }
            groupedByWorkspace[entry.workspaceId, default: []].append(entry.token)
        }
        return workspaceOrder.flatMap { groupedByWorkspace[$0] ?? [] }
    }

    private func closableHandles(matchingBundleId bundleId: String?, pid: pid_t?) -> [WindowHandle] {
        if let bundleId, bundleId == Bundle.main.bundleIdentifier {
            return []
        }
        if bundleId == nil, pid == ProcessInfo.processInfo.processIdentifier {
            return []
        }
        var seen: Set<WindowToken> = []
        return workspaceManager.allEntries().compactMap { entry in
            guard !isOwnProcessWindow(entry),
                  entryMatchesApp(entry, bundleId: bundleId, pid: pid),
                  seen.insert(entry.token).inserted
            else {
                return nil
            }
            return workspaceManager.handle(for: entry.token)
        }
    }

    private func groupedAppChoices(from entries: [WindowState]) -> [WindowQuickActionAppChoice] {
        let focused = resolvedFocusedAppIdentity()
        struct Bucket {
            let displayName: String
            let bundleId: String?
            let pid: pid_t
            var count: Int
        }
        var order: [String] = []
        var buckets: [String: Bucket] = [:]
        for entry in entries {
            let bundleId = entry.target.hostedMetadata == nil ? appInfoCache.bundleId(for: entry.pid) : nil
            let key = bundleId.map { "bundle:\($0)" } ?? "pid:\(entry.pid)"
            if var existing = buckets[key] {
                existing.count += 1
                buckets[key] = existing
                continue
            }
            let displayName = if let hosted = entry.target.hostedMetadata {
                hosted.title
            } else {
                appInfoCache.name(for: entry.pid) ?? bundleId ?? "PID \(entry.pid)"
            }
            order.append(key)
            buckets[key] = Bucket(displayName: displayName, bundleId: bundleId, pid: entry.pid, count: 1)
        }
        let focusedKey = focused.flatMap { $0.bundleId.map { "bundle:\($0)" } ?? "pid:\($0.pid)" }
        return order.compactMap { key in
            buckets[key].map {
                (key: key, choice: WindowQuickActionAppChoice(
                    displayName: $0.displayName, bundleId: $0.bundleId, pid: $0.pid, windowCount: $0.count
                ))
            }
        }.sorted { lhs, rhs in
            let lhsFocused = lhs.key == focusedKey
            let rhsFocused = rhs.key == focusedKey
            if lhsFocused != rhsFocused { return lhsFocused }
            return lhs.choice.displayName.localizedCaseInsensitiveCompare(rhs.choice.displayName) == .orderedAscending
        }.map(\.choice)
    }
}
