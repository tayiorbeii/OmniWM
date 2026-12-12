// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

@MainActor
final class PinnedFloatingWindows {
    private(set) var tokens: Set<WindowToken> = []
    private(set) var pendingTiledHandoffs: Set<WindowToken> = []
    private(set) var scheduledRaiseExcludedPid: pid_t??
    var onPendingTiledHandoffsChanged: ((Bool) -> Void)?

    var isEmpty: Bool {
        tokens.isEmpty
    }

    var hasScheduledRaise: Bool {
        scheduledRaiseExcludedPid != nil
    }

    func contains(_ token: WindowToken) -> Bool {
        tokens.contains(token)
    }

    @discardableResult
    func insert(_ token: WindowToken) -> Bool {
        tokens.insert(token).inserted
    }

    @discardableResult
    func remove(_ token: WindowToken) -> Bool {
        tokens.remove(token) != nil
    }

    func forget(_ token: WindowToken) {
        tokens.remove(token)
        guard !pendingTiledHandoffs.isEmpty else { return }
        pendingTiledHandoffs.remove(token)
        if pendingTiledHandoffs.isEmpty { onPendingTiledHandoffsChanged?(false) }
    }

    func rekey(from oldToken: WindowToken, to newToken: WindowToken) {
        if tokens.remove(oldToken) != nil { tokens.insert(newToken) }
        guard !pendingTiledHandoffs.isEmpty else { return }
        if pendingTiledHandoffs.remove(oldToken) != nil { pendingTiledHandoffs.insert(newToken) }
    }

    func queueTiledHandoff(_ token: WindowToken) {
        let wasEmpty = pendingTiledHandoffs.isEmpty
        pendingTiledHandoffs.insert(token)
        if wasEmpty { onPendingTiledHandoffsChanged?(true) }
    }

    func finishTiledHandoff(_ token: WindowToken) {
        guard !pendingTiledHandoffs.isEmpty else { return }
        pendingTiledHandoffs.remove(token)
        if pendingTiledHandoffs.isEmpty { onPendingTiledHandoffsChanged?(false) }
    }

    func noteRaiseRequest(excludingPid pid: pid_t?) -> Bool {
        let needsScheduling = scheduledRaiseExcludedPid == nil
        scheduledRaiseExcludedPid = .some(pid)
        return needsScheduling
    }

    func takeScheduledRaise() -> pid_t?? {
        defer { scheduledRaiseExcludedPid = nil }
        return scheduledRaiseExcludedPid
    }
}
