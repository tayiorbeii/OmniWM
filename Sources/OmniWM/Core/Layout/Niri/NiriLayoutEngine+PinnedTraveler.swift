// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics

extension NiriLayoutEngine {
    func pinnedTravelers(in workspaceId: WorkspaceDescriptor.ID) -> [NiriWindow] {
        guard let intent = pinnedCanvasIntent(in: workspaceId), !intent.travelerTokens.isEmpty,
              let workspace = states[workspaceId]
        else { return [] }
        let travelers = intent.travelerTokens.compactMap { token -> NiriWindow? in
            guard let window = workspace.nodesByToken[token],
                  column(of: window)?.id == intent.primaryColumnId
            else { return nil }
            return window
        }
        if travelers.count != intent.travelerTokens.count {
            workspace.pinnedCanvas?.travelerTokens = travelers.map(\.token)
        }
        return travelers
    }

    func pinnedTraveler(in workspaceId: WorkspaceDescriptor.ID) -> NiriWindow? {
        pinnedTravelers(in: workspaceId).first
    }

    func rehomePinnedTraveler(
        from sourceWorkspaceId: WorkspaceDescriptor.ID,
        to target: NiriInteractionContext,
        sourceState: inout ViewportState,
        targetState: inout ViewportState
    ) -> [WindowToken]? {
        assertSanctionedMutation()
        let travelers = pinnedTravelers(in: sourceWorkspaceId)
        guard sourceWorkspaceId != target.workspaceId,
              let primary = travelers.first,
              let sourceWorkspace = states[sourceWorkspaceId],
              let sourceIntent = sourceWorkspace.pinnedCanvas,
              let sourceColumn = column(of: primary)
        else { return nil }
        let targetIntent = pinnedCanvasIntent(in: target.workspaceId)
        if targetIntent != nil, pinnedWindowPolicy.followConflict == .stayHome { return nil }

        let group = travelerGroup(travelers, column: sourceColumn, intent: sourceIntent, in: sourceWorkspace)
        var sizing: NiriContainerSizingState?
        if group.movesColumn {
            guard detachColumnForTransfer(sourceColumn, from: sourceWorkspaceId, sourceState: &sourceState) != nil
            else { return nil }
        } else {
            for window in group.windows {
                let detached = detachWindowForTransfer(window, from: sourceWorkspaceId, sourceState: &sourceState)
                sizing = sizing ?? detached
            }
        }
        let movedTokens = group.windows.map(\.token)
        if group.movesColumn || sourceColumn.windowNodes.isEmpty {
            clearPinnedCanvas(sourceWorkspace)
        } else {
            sourceWorkspace.pinnedCanvas?.travelerTokens.removeAll { movedTokens.contains($0) }
        }
        restoreSuspendedPinnedCanvas(in: sourceWorkspaceId, state: &sourceState)

        let landing = PinnedTravelerLanding(
            target: target,
            targetIntent: targetIntent,
            windows: group.windows,
            ratio: sourceIntent.primaryRatio
        )
        let selection = targetState.selectedNodeId
        if !stackTravelers(landing: landing, state: &targetState) {
            openTravelerLane(
                group.movesColumn ? sourceColumn : nil,
                sizing: sizing,
                landing: landing,
                state: &targetState
            )
        }
        targetState.selectedNodeId = selection
        hasPinnedCanvases = states.values.contains { $0.pinnedCanvas != nil }
        return movedTokens
    }

    func restoreSuspendedPinnedCanvas(in workspaceId: WorkspaceDescriptor.ID, state: inout ViewportState) {
        guard let workspace = states[workspaceId], let pending = workspace.suspendedPinnedCanvas,
              !isPinnedCanvasInteractionActive(in: workspaceId, pinnedColumnId: pending.primaryColumnId),
              pinnedTravelers(in: workspaceId).isEmpty,
              let suspended = workspace.suspendedPinnedCanvas
        else { return }
        workspace.suspendedPinnedCanvas = nil
        hasSuspendedPinnedCanvases = states.values.contains { $0.suspendedPinnedCanvas != nil }
        let root = workspace.root
        guard let index = root.columns.firstIndex(where: { $0.id == suspended.primaryColumnId }),
              !root.columns[index].windowNodes.isEmpty
        else { return }
        if index != 0 {
            if interactiveResize?.workspaceId == workspaceId { clearInteractiveResize() }
            root.insertChild(root.columns[index], at: 0)
            if state.activeColumnIndex < index {
                state.activeColumnIndex += 1
            } else if state.activeColumnIndex == index {
                state.activeColumnIndex = 0
            }
        }
        workspace.pinnedCanvas = suspended
        hasPinnedCanvases = true
    }

    private struct PinnedTravelerGroup {
        let windows: [NiriWindow]
        let movesColumn: Bool
    }

    private func travelerGroup(
        _ travelers: [NiriWindow],
        column: NiriContainer,
        intent: NiriPinnedCanvasIntent,
        in workspace: NiriWorkspaceState
    ) -> PinnedTravelerGroup {
        let primary = travelers[0]
        switch pinnedWindowPolicy.followScope {
        case .window:
            return PinnedTravelerGroup(windows: [primary], movesColumn: false)
        case .column:
            let members = column.windowNodes
            let hosted = workspace.suspendedPinnedCanvas?.primaryColumnId == intent.primaryColumnId
            guard hosted, travelers.count < members.count else {
                return PinnedTravelerGroup(windows: [primary] + members.filter { $0 !== primary }, movesColumn: true)
            }
            return PinnedTravelerGroup(windows: travelers, movesColumn: false)
        }
    }

    private struct PinnedTravelerLanding {
        let target: NiriInteractionContext
        let targetIntent: NiriPinnedCanvasIntent?
        let windows: [NiriWindow]
        let ratio: CGFloat

        var workspaceId: WorkspaceDescriptor.ID {
            target.workspaceId
        }

        var primary: NiriWindow {
            windows[0]
        }
    }

    private func stackTravelers(landing: PinnedTravelerLanding, state: inout ViewportState) -> Bool {
        let workspaceId = landing.workspaceId
        guard let targetIntent = landing.targetIntent, pinnedWindowPolicy.followConflict == .stack,
              let pinned = root(for: workspaceId)?.columns.first(where: { $0.id == targetIntent.primaryColumnId }),
              var anchor = pinned.windowNodes.last
        else { return false }
        for window in landing.windows {
            window.detach()
            attachTransferredWindow(window, stackedWith: anchor, after: true, in: workspaceId, state: &state)
            anchor = window
        }
        suspendTargetPin(targetIntent, in: workspaceId)
        setTravelerPin(on: workspaceId, columnId: targetIntent.primaryColumnId, landing: landing)
        return true
    }

    private func openTravelerLane(
        _ movedColumn: NiriContainer?,
        sizing: NiriContainerSizingState?,
        landing: PinnedTravelerLanding,
        state: inout ViewportState
    ) {
        let workspaceId = landing.workspaceId
        let workspace = ensureState(for: workspaceId)
        let shiftsColumns = !workspace.root.allWindows.isEmpty
        let selection = state.selectedNodeId
        if let movedColumn {
            let windows = movedColumn.windowNodes
            removeStaleNodes(for: windows, in: workspaceId)
            removeEmptyColumnsIfWorkspaceEmpty(in: workspace.root)
            workspace.root.insertChild(movedColumn, at: 0)
            movedColumn.invalidateCachedPrimarySpan(orientation: landing.target.orientation)
            for window in windows { workspace.index(window) }
        } else {
            attachTransferredColumn(
                NiriTransferredColumn(windows: landing.windows, activeIndex: 0, sizing: sizing),
                atDurableColumnIndex: 0,
                in: workspaceId,
                state: &state
            )
        }
        guard let column = column(of: landing.primary) else { return }
        if let targetIntent = landing.targetIntent { suspendTargetPin(targetIntent, in: workspaceId) }
        if shiftsColumns { state.activeColumnIndex += 1 }
        setTravelerPin(on: workspaceId, columnId: column.id, landing: landing)
        state.selectedNodeId = selection
        guard let selection,
              let selected = findNode(by: selection, in: workspaceId),
              self.column(of: selected) !== column,
              pinnedCanvasLanes(for: landing.target) != nil
        else { return }
        ensureProjectedSelectionVisible(
            node: selected,
            context: landing.target,
            state: &state,
            animationConfig: nil,
            fromContainerIndex: nil
        )
    }

    private func suspendTargetPin(_ intent: NiriPinnedCanvasIntent, in workspaceId: WorkspaceDescriptor.ID) {
        let workspace = ensureState(for: workspaceId)
        if workspace.suspendedPinnedCanvas == nil {
            workspace.suspendedPinnedCanvas = intent
            hasSuspendedPinnedCanvases = true
        }
    }

    private func setTravelerPin(
        on workspaceId: WorkspaceDescriptor.ID,
        columnId: NodeId,
        landing: PinnedTravelerLanding
    ) {
        ensureState(for: workspaceId).pinnedCanvas = NiriPinnedCanvasIntent(
            primaryColumnId: columnId,
            primaryRatio: landing.ratio.clamped(to: NiriPinnedCanvasIntent.primaryRatioRange),
            travelerTokens: landing.windows.map(\.token)
        )
        hasPinnedCanvases = true
    }

    func pinnedCanvasRollbackState(
        for column: NiriContainer,
        in workspaceId: WorkspaceDescriptor.ID
    ) -> NiriPinnedCanvasRollbackState? {
        guard let workspace = states[workspaceId],
              workspace.pinnedCanvas != nil || workspace.suspendedPinnedCanvas != nil
        else {
            return nil
        }
        return NiriPinnedCanvasRollbackState(
            activeIntent: workspace.pinnedCanvas,
            suspendedIntent: workspace.suspendedPinnedCanvas,
            rebindActiveToRestoredColumn: workspace.pinnedCanvas?.primaryColumnId == column.id,
            rebindSuspendedToRestoredColumn: workspace.suspendedPinnedCanvas?.primaryColumnId == column.id
        )
    }

    func restorePinnedCanvasRollbackState(
        _ saved: NiriPinnedCanvasRollbackState,
        for column: NiriContainer,
        in workspaceId: WorkspaceDescriptor.ID
    ) {
        assertSanctionedMutation()
        let workspace = ensureState(for: workspaceId)
        var active = saved.activeIntent
        if saved.rebindActiveToRestoredColumn {
            active?.primaryColumnId = column.id
        }
        var suspended = saved.suspendedIntent
        if saved.rebindSuspendedToRestoredColumn {
            suspended?.primaryColumnId = column.id
        }
        workspace.pinnedCanvas = active
        workspace.suspendedPinnedCanvas = suspended
        hasPinnedCanvases = states.values.contains { $0.pinnedCanvas != nil }
        hasSuspendedPinnedCanvases = states.values.contains { $0.suspendedPinnedCanvas != nil }
    }
}

struct NiriPinnedCanvasRollbackState {
    let activeIntent: NiriPinnedCanvasIntent?
    let suspendedIntent: NiriPinnedCanvasIntent?
    let rebindActiveToRestoredColumn: Bool
    let rebindSuspendedToRestoredColumn: Bool
}
