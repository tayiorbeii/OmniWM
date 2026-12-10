// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

extension WMController {
    // Moves each pinned column's traveler from an inactive workspace into the active workspace on
    // the same monitor, so a pinned window follows workspace switches.
    //
    // Called from effect application before inactive workspaces are hidden, so a traveler is never
    // parked. It runs synchronously there, like the scratchpad rehome: every mutation goes through
    // `withBatchedWorkspaceMove` (a nested-safe WorldStore commit), the frame-job cancellation that a
    // workspace invalidation would trigger is suppressed by the caller, and the hide pass that
    // follows snapshots membership after the move. Deferring would hide the traveler first and
    // then pop it back. The destination's selection and remembered focus are left untouched, so
    // the focus the workspace switch resolved still wins.
    func rehomePinnedTravelers(activeWorkspaceIds: Set<WorkspaceDescriptor.ID>) {
        guard let engine = niriEngine, engine.hasPinnedCanvases, engine.pinnedWindowPolicy.followsWorkspaces
        else { return }
        let sources = engine.pinnedTravelerWorkspaceIds().filter { !activeWorkspaceIds.contains($0) }
        guard !sources.isEmpty else { return }
        let manager = workspaceManager
        var destinations: Set<WorkspaceDescriptor.ID> = []
        for sourceId in sources.sorted(by: { $0.uuidString < $1.uuidString }) {
            guard let traveler = engine.pinnedTraveler(in: sourceId),
                  !manager.isWindowSuppressedByMacOS(traveler.token),
                  let monitor = manager.monitor(for: sourceId),
                  let targetId = manager.activeWorkspaceOrFirst(on: monitor.id)?.id,
                  targetId != sourceId,
                  activeWorkspaceIds.contains(targetId),
                  !destinations.contains(targetId),
                  manager.activeLayoutKind(for: sourceId) == .niri,
                  manager.activeLayoutKind(for: targetId) == .niri
            else { continue }
            let target = NiriInteractionContext(
                workspaceId: targetId,
                motion: motionPolicy.snapshot(),
                workingFrame: niriWorkingFrame(for: monitor),
                gaps: innerGap(for: monitor),
                orientation: settings.monitors.effectiveOrientation(for: monitor)
            )
            let moved = manager.withBatchedWorkspaceMove(sourceWorkspaceId: sourceId, targetWorkspaceId: targetId) {
                sourceState, targetState in
                guard let tokens = engine.rehomePinnedTraveler(
                    from: sourceId, to: target, sourceState: &sourceState, targetState: &targetState
                ) else { return nil }
                let result = NiriLayoutEngine.WorkspaceMoveResult(
                    newFocusNodeId: sourceState.selectedNodeId,
                    movedToken: traveler.token,
                    targetWorkspaceId: targetId
                )
                return (result, tokens)
            }
            if moved != nil { destinations.insert(targetId) }
        }
        guard !destinations.isEmpty else { return }
        layoutRefreshController.requestLayoutCommandRelayout(affectedWorkspaceIds: destinations)
    }
}
