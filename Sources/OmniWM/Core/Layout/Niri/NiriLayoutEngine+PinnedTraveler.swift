// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics

// A pinned column's traveler follows workspace switches on its monitor. The traveler is stored on
// the pin intent and validated lazily: a token whose window has left the pinned column (expelled,
// moved to another workspace or monitor by a user command, or closed) is dropped, so explicit user
// moves never drag the pin along. Nothing here runs unless `hasPinnedCanvases` is true.
extension NiriLayoutEngine {
    // Workspaces whose pin intent names a traveler, without validating it.
    func pinnedTravelerWorkspaceIds() -> [WorkspaceDescriptor.ID] {
        guard hasPinnedCanvases else { return [] }
        return states.compactMap { $0.value.pinnedCanvas?.travelerToken == nil ? nil : $0.key }
    }

    // The validated traveler of the workspace's pinned column, dropping a stale token.
    func pinnedTraveler(in workspaceId: WorkspaceDescriptor.ID) -> NiriWindow? {
        guard let intent = pinnedCanvasIntent(in: workspaceId),
              let token = intent.travelerToken,
              let workspace = states[workspaceId]
        else { return nil }
        if let window = workspace.nodesByToken[token],
           let column = column(of: window),
           column.id == intent.primaryColumnId,
           workspace.root.columns.first === column
        {
            return window
        }
        workspace.pinnedCanvas?.travelerToken = nil
        return nil
    }

    // Moves the traveler of `sourceWorkspaceId`'s pinned column into `target`'s pinned lane,
    // honouring `pinnedWindowPolicy.followScope` and `.followConflict`. The target's selection is
    // left exactly as it was so the move never steals focus. Returns the moved tokens, or nil when
    // nothing moved (no valid traveler, or `stayHome` against an existing pin).
    func rehomePinnedTraveler(
        from sourceWorkspaceId: WorkspaceDescriptor.ID,
        to target: NiriInteractionContext,
        sourceState: inout ViewportState,
        targetState: inout ViewportState
    ) -> [WindowToken]? {
        assertSanctionedMutation()
        guard sourceWorkspaceId != target.workspaceId,
              let traveler = pinnedTraveler(in: sourceWorkspaceId),
              let sourceWorkspace = states[sourceWorkspaceId],
              let sourceIntent = sourceWorkspace.pinnedCanvas,
              let sourceColumn = column(of: traveler)
        else { return nil }
        let scope = pinnedWindowPolicy.followScope
        let targetIntent = pinnedCanvasIntent(in: target.workspaceId)
        if targetIntent != nil, pinnedWindowPolicy.followConflict == .stayHome { return nil }

        var sizing: NiriContainerSizingState?
        switch scope {
        case .column:
            guard detachColumnForTransfer(sourceColumn, from: sourceWorkspaceId, sourceState: &sourceState) != nil
            else { return nil }
        case .window:
            guard let detached = detachWindowForTransfer(traveler, from: sourceWorkspaceId, sourceState: &sourceState)
            else { return nil }
            sizing = detached
        }
        let moved = scope == .column ? sourceColumn.windowNodes : [traveler]
        if scope == .column || sourceColumn.windowNodes.isEmpty {
            clearPinnedCanvas(sourceWorkspace)
        } else {
            // Windows stacked below the traveler stay home as an ordinary local pin.
            sourceWorkspace.pinnedCanvas?.travelerToken = nil
        }
        restoreSuspendedPin(in: sourceWorkspaceId, state: &sourceState)

        let landing = PinnedTravelerLanding(
            target: target, targetIntent: targetIntent, traveler: traveler, ratio: sourceIntent.primaryRatio
        )
        let selection = targetState.selectedNodeId
        if !stackTravelers(moved, landing: landing, state: &targetState) {
            let column = scope == .column ? sourceColumn : nil
            openTravelerLane(column, sizing: sizing, landing: landing, state: &targetState)
        }
        targetState.selectedNodeId = selection
        hasPinnedCanvases = states.values.contains { $0.pinnedCanvas != nil }
        return moved.map(\.token)
    }

    private struct PinnedTravelerLanding {
        let target: NiriInteractionContext
        let targetIntent: NiriPinnedCanvasIntent?
        let traveler: NiriWindow
        let ratio: CGFloat

        var workspaceId: WorkspaceDescriptor.ID {
            target.workspaceId
        }
    }

    // `stack`: append the moved windows below the target's pinned column, which keeps its pin and
    // takes over the traveler so only the traveler leaves again.
    private func stackTravelers(
        _ windows: [NiriWindow],
        landing: PinnedTravelerLanding,
        state: inout ViewportState
    ) -> Bool {
        let workspaceId = landing.workspaceId
        guard let targetIntent = landing.targetIntent, pinnedWindowPolicy.followConflict == .stack,
              let pinned = root(for: workspaceId)?.columns.first(where: { $0.id == targetIntent.primaryColumnId }),
              var anchor = pinned.windowNodes.last
        else { return false }
        for window in windows {
            window.detach()
            attachTransferredWindow(window, stackedWith: anchor, after: true, in: workspaceId, state: &state)
            anchor = window
        }
        setTravelerPin(on: workspaceId, columnId: targetIntent.primaryColumnId, landing: landing)
        return true
    }

    // No pin, or `replace`: the moved column (or a new column holding the traveler) becomes the
    // target's lane at durable index 0. Under `replace` the target's own pin is suspended.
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
                NiriTransferredColumn(windows: [landing.traveler], activeIndex: 0, sizing: sizing),
                atDurableColumnIndex: 0,
                in: workspaceId,
                state: &state
            )
        }
        guard let column = column(of: landing.traveler) else { return }
        if let targetIntent = landing.targetIntent, workspace.suspendedPinnedColumn == nil {
            workspace.suspendedPinnedColumn = NiriSuspendedPinnedColumn(
                columnId: targetIntent.primaryColumnId,
                primaryRatio: targetIntent.primaryRatio
            )
        }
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

    private func setTravelerPin(
        on workspaceId: WorkspaceDescriptor.ID,
        columnId: NodeId,
        landing: PinnedTravelerLanding
    ) {
        ensureState(for: workspaceId).pinnedCanvas = NiriPinnedCanvasIntent(
            primaryColumnId: columnId,
            primaryRatio: landing.ratio.clamped(to: NiriPinnedCanvasIntent.primaryRatioRange),
            travelerToken: landing.traveler.token
        )
        hasPinnedCanvases = true
    }

    // Re-pins the column a traveler displaced under `replace`, if it still holds windows.
    private func restoreSuspendedPin(in workspaceId: WorkspaceDescriptor.ID, state: inout ViewportState) {
        guard let workspace = states[workspaceId], let suspended = workspace.suspendedPinnedColumn else { return }
        workspace.suspendedPinnedColumn = nil
        let root = workspace.root
        guard let index = root.columns.firstIndex(where: { $0.id == suspended.columnId }),
              !root.columns[index].windowNodes.isEmpty
        else { return }
        let column = root.columns[index]
        if index != 0 {
            root.insertChild(column, at: 0)
            if state.activeColumnIndex < index {
                state.activeColumnIndex += 1
            } else if state.activeColumnIndex == index {
                state.activeColumnIndex = 0
            }
        }
        workspace.pinnedCanvas = NiriPinnedCanvasIntent(
            primaryColumnId: column.id,
            primaryRatio: suspended.primaryRatio
        )
        hasPinnedCanvases = true
    }
}
