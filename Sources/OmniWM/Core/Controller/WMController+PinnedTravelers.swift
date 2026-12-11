// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

struct StickyPinDeparture {
    let sourceWorkspaceId: WorkspaceDescriptor.ID
    let targetWorkspaceId: WorkspaceDescriptor.ID
    let monitor: Monitor
}

extension WMController {
    func rehomeStickyPins(activeWorkspaceIds: Set<WorkspaceDescriptor.ID>) {
        let travelersFollow = niriEngine
            .map { $0.hasPinnedCanvases && $0.pinnedWindowPolicy.followsWorkspaces } ?? false
        let floatsFollow = !pinnedFloats.isEmpty && settings.workspaces.floatingPinnedFollowsWorkspaces
        guard travelersFollow || floatsFollow else {
            if !lastActiveWorkspaceByMonitor.isEmpty { lastActiveWorkspaceByMonitor.removeAll() }
            return
        }
        let departures = stickyPinDepartures(activeWorkspaceIds: activeWorkspaceIds)
        guard !departures.isEmpty else { return }
        if travelersFollow { rehomePinnedTravelers(departures) }
        if floatsFollow { rehomePinnedFloats(departures) }
    }

    private func stickyPinDepartures(activeWorkspaceIds: Set<WorkspaceDescriptor.ID>) -> [StickyPinDeparture] {
        let manager = workspaceManager
        var departures: [StickyPinDeparture] = []
        for monitor in manager.monitors {
            guard let targetId = manager.activeWorkspaceOrFirst(on: monitor.id)?.id,
                  activeWorkspaceIds.contains(targetId)
            else { continue }
            let sourceId = lastActiveWorkspaceByMonitor.updateValue(targetId, forKey: monitor.id)
                ?? manager.previousVisibleWorkspaceId(on: monitor.id)
            guard let sourceId, sourceId != targetId, manager.monitor(for: sourceId)?.id == monitor.id else { continue }
            departures.append(StickyPinDeparture(
                sourceWorkspaceId: sourceId,
                targetWorkspaceId: targetId,
                monitor: monitor
            ))
        }
        return departures
    }

    private func rehomePinnedTravelers(_ departures: [StickyPinDeparture]) {
        guard let engine = niriEngine else { return }
        let manager = workspaceManager
        var destinations: Set<WorkspaceDescriptor.ID> = []
        for departure in departures {
            let sourceId = departure.sourceWorkspaceId
            let targetId = departure.targetWorkspaceId
            guard let traveler = engine.pinnedTraveler(in: sourceId),
                  !manager.isWindowSuppressedByMacOS(traveler.token),
                  manager.activeLayoutKind(for: sourceId) == .niri,
                  manager.activeLayoutKind(for: targetId) == .niri
            else { continue }
            let monitor = departure.monitor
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
