// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

// Runtime pin state for floating windows. Not persisted: pins end with the session.
//
// `tokens` holds the pinned floats. `pendingTiledHandoffs` holds former pinned floats that were
// tiled on a Niri workspace and still wait for the layout pass that inserts them, which then pins
// their column with them as traveler. A pending re-raise pass coalesces every activation and
// focus confirmation of one run-loop turn into a single AX raise per pinned float.
@MainActor
final class PinnedFloatingWindows {
    private(set) var tokens: Set<WindowToken> = []
    private(set) var pendingTiledHandoffs: Set<WindowToken> = []
    // `nil` when no raise pass is scheduled; otherwise the pid whose activation scheduled it last.
    private(set) var scheduledRaiseExcludedPid: pid_t??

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
        pendingTiledHandoffs.remove(token)
    }

    func rekey(from oldToken: WindowToken, to newToken: WindowToken) {
        if tokens.remove(oldToken) != nil { tokens.insert(newToken) }
        if pendingTiledHandoffs.remove(oldToken) != nil { pendingTiledHandoffs.insert(newToken) }
    }

    func queueTiledHandoff(_ token: WindowToken) {
        pendingTiledHandoffs.insert(token)
    }

    func finishTiledHandoff(_ token: WindowToken) {
        pendingTiledHandoffs.remove(token)
    }

    // Returns true when the caller must schedule the pass; later calls in the same turn only
    // update the excluded pid so the most recently activated app is the one skipped.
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
