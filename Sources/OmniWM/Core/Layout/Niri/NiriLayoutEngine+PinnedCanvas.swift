// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics

extension NiriLayoutEngine {
    func pinnedCanvasIntent(in workspaceId: WorkspaceDescriptor.ID) -> NiriPinnedCanvasIntent? {
        guard hasPinnedCanvases, let workspace = states[workspaceId], let intent = workspace.pinnedCanvas else {
            return nil
        }
        guard !isPinnedCanvasInteractionActive(in: workspaceId, pinnedColumnId: intent.primaryColumnId) else {
            return workspace.root.columns.contains { $0.id == intent.primaryColumnId } ? intent : nil
        }
        guard workspace.root.columns.first?.id == intent.primaryColumnId else {
            clearPinnedCanvas(workspace)
            return workspace.pinnedCanvas
        }
        return intent
    }

    func clearPinnedCanvas(_ workspace: NiriWorkspaceState) {
        workspace.pinnedCanvas = nil
        if let suspended = workspace.suspendedPinnedCanvas,
           let first = workspace.root.columns.first,
           first.id == suspended.primaryColumnId,
           !first.windowNodes.isEmpty
        {
            workspace.pinnedCanvas = suspended
            workspace.suspendedPinnedCanvas = nil
        }
        hasPinnedCanvases = states.values.contains { $0.pinnedCanvas != nil }
        hasSuspendedPinnedCanvases = states.values.contains { $0.suspendedPinnedCanvas != nil }
    }

    @inline(__always)
    func pinnedCanvasPrimaryColumn(in workspaceId: WorkspaceDescriptor.ID) -> NiriContainer? {
        guard hasPinnedCanvases, !isAccordion(in: workspaceId),
              let intent = pinnedCanvasIntent(in: workspaceId),
              !isPinnedCanvasInteractionActive(in: workspaceId, pinnedColumnId: intent.primaryColumnId)
        else { return nil }
        return root(for: workspaceId)?.columns.first
    }

    func isPinnedCanvasInteractionActive(
        in workspaceId: WorkspaceDescriptor.ID,
        pinnedColumnId: NodeId
    ) -> Bool {
        if let move = liveColumnMove,
           move.workspaceId == workspaceId || move.homeColumnId == pinnedColumnId
           || move.originalColumnOrder.contains(pinnedColumnId)
        {
            return true
        }
        if let drop = liveStackDrop, drop.workspaceId == workspaceId || drop.homeColumnId == pinnedColumnId {
            return true
        }
        return interactiveMove?.workspaceId == workspaceId
    }

    func pinnedCanvasLanes(
        in workspaceId: WorkspaceDescriptor.ID,
        projection: [NiriProjectedColumn]? = nil,
        workingFrame: CGRect,
        gap: CGFloat,
        orientation: Monitor.Orientation,
        scale: CGFloat
    ) -> NiriPinnedCanvasLanes? {
        guard let primary = pinnedCanvasPrimaryColumn(in: workspaceId),
              let ratio = states[workspaceId]?.pinnedCanvas?.primaryRatio,
              !projectedWindows(in: primary, workspaceId: workspaceId).isEmpty
        else { return nil }
        let canvas = (projection ?? projectedColumns(in: workspaceId)).filter { $0.column !== primary }
        guard canvas.contains(where: { !$0.windows.isEmpty }),
              let geometry = NiriPinnedCanvasGeometry(
                  workingFrame: workingFrame,
                  gap: gap,
                  primaryRatio: ratio,
                  orientation: orientation,
                  scale: scale,
                  laneSide: pinnedWindowPolicy.laneSide
              )
        else { return nil }
        return NiriPinnedCanvasLanes(workspaceId: workspaceId, primary: primary, canvas: canvas, geometry: geometry)
    }

    func pinnedCanvasLanes(for context: NiriInteractionContext) -> NiriPinnedCanvasLanes? {
        guard hasPinnedCanvases else { return nil }
        return pinnedCanvasLanes(
            in: context.workspaceId,
            workingFrame: context.sizingWorkingFrame ?? context.workingFrame,
            gap: context.gaps,
            orientation: context.orientation,
            scale: displayScale(in: context.workspaceId)
        )
    }

    func viewportProjectedColumns(in workspaceId: WorkspaceDescriptor.ID) -> [NiriProjectedColumn] {
        let projected = projectedColumns(in: workspaceId)
        guard let primary = pinnedCanvasPrimaryColumn(in: workspaceId),
              projected.contains(where: { $0.column !== primary && !$0.windows.isEmpty })
        else { return projected }
        return projected.filter { $0.column !== primary }
    }

    func viewportProjection(
        context: NiriInteractionContext,
        state: inout ViewportState
    ) -> (columns: [NiriProjectedColumn], context: NiriInteractionContext) {
        guard let lanes = pinnedCanvasLanes(for: context) else {
            return (projectedColumns(in: context.workspaceId), context)
        }
        let sizingFrame = context.sizingWorkingFrame ?? context.workingFrame
        cachePinnedCanvasSpans(lanes, workingWidth: sizingFrame.width, gap: context.gaps)
        normalizePinnedCanvasAnchor(&state, lanes: lanes, gap: context.gaps)
        let canvasContext = NiriInteractionContext(
            workspaceId: context.workspaceId,
            motion: context.motion,
            workingFrame: lanes.geometry.canvasWorkingFrame,
            gaps: context.gaps,
            orientation: context.orientation,
            sizingWorkingFrame: sizingFrame
        )
        return (lanes.canvas, canvasContext)
    }

    func rebasedViewportProjection(
        context: NiriInteractionContext,
        state: inout ViewportState
    ) -> (projection: (columns: [NiriProjectedColumn], context: NiriInteractionContext), rebase: Double) {
        let offsetBefore = state.viewOffset
        let projection = viewportProjection(context: context, state: &state)
        return (projection, Double(state.viewOffset - offsetBefore))
    }

    func normalizePinnedCanvasAnchor(
        _ state: inout ViewportState,
        lanes: NiriPinnedCanvasLanes,
        gap: CGFloat
    ) {
        let shift = pinnedCanvasAnchorShift(state, lanes: lanes, gap: gap)
        guard let anchor = shift.anchor else { return }
        state.rebaseOffset(by: shift.delta)
        state.activeColumnIndex = anchor
    }

    private func pinnedCanvasAnchorShift(
        _ state: ViewportState,
        lanes: NiriPinnedCanvasLanes,
        gap: CGFloat
    ) -> (anchor: Int?, delta: CGFloat) {
        guard state.activeColumnIndex <= 0, let first = lanes.canvas.first else { return (nil, 0) }
        let stripSpan = lanes.canvas.reduce(-gap) { $0 + $1.column.cachedWidth + gap }
        let latestStart = max(-gap, stripSpan - lanes.geometry.canvasWorkingFrame.width + gap)
        let viewStart = (state.viewOffset - lanes.primary.cachedWidth - gap).clamped(to: -gap ... latestStart)
        return (first.durableIndex, viewStart - state.viewOffset)
    }

    private func cachePinnedCanvasSpans(_ lanes: NiriPinnedCanvasLanes, workingWidth: CGFloat, gap: CGFloat) {
        for column in [lanes.primary] + lanes.canvas.map(\.column) where column.cachedWidth <= 0 {
            column.resolveAndCacheWidth(
                workingAreaWidth: workingWidth,
                gaps: gap,
                contentInset: tabContentInset(for: column)
            )
        }
    }

    func layoutPinnedCanvas(
        _ projectedColumns: [NiriProjectedColumn],
        _ selection: NiriViewportSelection,
        _ context: NiriCalculationContext,
        _ sampling: NiriViewportSampling,
        into result: inout LayoutResult
    ) -> Bool {
        guard hasPinnedCanvases, let lanes = pinnedCanvasLanes(
            in: selection.workspaceId, projection: projectedColumns, workingFrame: context.area.workingFrame,
            gap: context.primaryGap, orientation: context.orientation, scale: context.area.scale
        ) else { return false }
        layoutPinnedCanvas(lanes, selection: selection, context: context, sampling: sampling, result: &result)
        return true
    }

    private func layoutPinnedCanvas(
        _ lanes: NiriPinnedCanvasLanes,
        selection: NiriViewportSelection,
        context: NiriCalculationContext,
        sampling: NiriViewportSampling,
        result: inout LayoutResult
    ) {
        let area = context.area
        cachePinnedCanvasSpans(lanes, workingWidth: area.workingFrame.width, gap: context.primaryGap)
        let shift = pinnedCanvasAnchorShift(selection.state, lanes: lanes, gap: context.primaryGap)
        var canvasState = selection.state
        if let anchor = shift.anchor { canvasState.activeColumnIndex = anchor }
        let canvasArea = WorkingAreaContext(
            workingFrame: lanes.geometry.canvasWorkingFrame,
            singleWindowFrame: area.singleWindowFrame,
            borderSafeFillFrame: area.borderSafeFillFrame,
            fullscreenLayoutFrame: area.fullscreenLayoutFrame,
            viewFrame: area.viewFrame,
            scale: area.scale
        )
        let canvasContext = NiriCalculationContext(
            geometry: NiriLayoutGeometry(
                workingArea: canvasArea, gaps: context.geometry.gaps, orientation: context.orientation
            ),
            time: context.time,
            hiddenPlacementMonitor: context.hiddenPlacementMonitor,
            hiddenPlacementMonitors: context.hiddenPlacementMonitors,
            edgePictures: context.edgePictures,
            recordsPresentationGeometry: context.recordsPresentationGeometry
        )
        layoutProjectedColumns(
            lanes.canvas,
            selection: NiriViewportSelection(state: canvasState, workspaceId: selection.workspaceId),
            context: canvasContext,
            sampling: NiriViewportSampling(
                viewOffset: sampling.viewOffset + shift.delta,
                settledVisibilityOffset: sampling.settledVisibilityOffset.map { $0 + shift.delta },
                isSettled: sampling.isSettled,
                tucksStationaryEdges: sampling.tucksStationaryEdges
            ),
            result: &result
        )
        parkCanvasColumnsOverlappingPrimary(lanes, context: canvasContext, result: &result)
        layoutPinnedPrimary(lanes, workspaceId: selection.workspaceId, context: context, result: &result)
    }

    private func layoutPinnedPrimary(
        _ lanes: NiriPinnedCanvasLanes,
        workspaceId: WorkspaceDescriptor.ID,
        context: NiriCalculationContext,
        result: inout LayoutResult
    ) {
        let primary = lanes.primary
        let windows = projectedWindows(in: primary, workspaceId: workspaceId)
        let rect = lanes.geometry.primaryFrame.roundedToPhysicalPixels(scale: context.area.scale)
        if context.recordsPresentationGeometry {
            primary.edgeHiddenFrame = nil
            primary.isParked = false
        }
        layoutContainer(
            container: primary,
            windows: windows,
            placement: NiriContainerPlacement(canonicalRect: rect, renderedRect: rect, secondarySpanOverride: nil),
            context: NiriContainerLayoutContext(
                frames: context.frames,
                secondaryGap: context.secondaryGap,
                time: context.time
            ),
            result: &result.frames
        )
        guard primary.isTabbed, windows.count > 1 else { return }
        let activeWindow = projectedActiveWindow(in: primary, workspaceId: workspaceId)
        let hideSide = lanes.geometry.laneEdge.encodedHideSide
        for window in windows where window !== activeWindow {
            result.hiddenHandles[window.token] = hideSide
        }
    }

    private func parkCanvasColumnsOverlappingPrimary(
        _ lanes: NiriPinnedCanvasLanes,
        context: NiriCalculationContext,
        result: inout LayoutResult
    ) {
        let edge = lanes.geometry.laneEdge
        let canvasFrame = lanes.geometry.canvasWorkingFrame
        for projected in lanes.canvas {
            guard let rendered = projected.column.renderedFrame,
                  let canonical = projected.column.frame,
                  edge == .minimum ? rendered.minX < canvasFrame.minX - 0.5 : rendered.maxX > canvasFrame.maxX + 0.5,
                  !projected.windows.allSatisfy({ result.hiddenHandles[$0.token] != nil })
            else { continue }
            let parked = context.area.hiddenRenderedContainerRect(
                canonicalRect: canonical,
                edge: edge,
                orientation: context.orientation,
                hiddenPlacementMonitor: context.hiddenPlacementMonitor,
                hiddenPlacementMonitors: context.hiddenPlacementMonitors
            )
            let dx = parked.minX - rendered.minX
            let dy = parked.minY - rendered.minY
            projected.column.renderedFrame = parked
            if context.recordsPresentationGeometry {
                projected.column.isParked = true
                projected.column.edgeHiddenFrame = nil
            }
            for window in projected.windows {
                result.hiddenHandles[window.token] = edge.encodedHideSide
                result.edgeHiddenFrames.removeValue(forKey: window.token)
                guard let frame = result.frames[window.token] else { continue }
                let parkedFrame = frame.offsetBy(dx: dx, dy: dy)
                result.frames[window.token] = parkedFrame
                window.renderedFrame = parkedFrame
            }
        }
    }

    func pinnedCanvasNeighbor(
        steps: Int,
        currentSelection: NiriNode,
        lanes: NiriPinnedCanvasLanes,
        state: inout ViewportState,
        targetRowIndex: Int?
    ) -> NiriNode? {
        let workspaceId = lanes.workspaceId
        guard steps != 0, let currentColumn = column(of: currentSelection) else { return nil }
        if let currentWindow = currentSelection as? NiriWindow,
           !isExcludedFromProjection(currentWindow.token, in: workspaceId)
        {
            updateActiveTileIdx(for: currentSelection.id, in: currentColumn)
        }
        let canvas = lanes.canvas
        let towardCanvas = lanes.geometry.laneSide == .left ? 1 : -1
        if currentColumn === lanes.primary {
            guard steps * towardCanvas > 0 else { return nil }
            let anchor = canvas.firstIndex { $0.durableIndex == state.activeColumnIndex }
                ?? (towardCanvas > 0 ? 0 : canvas.count - 1)
            let target = anchor + steps - towardCanvas
            guard canvas.indices.contains(target) else { return nil }
            return projectedRow(in: canvas[target], targetRowIndex: targetRowIndex)
        }
        guard let currentIndex = canvas.firstIndex(where: { $0.column === currentColumn }) else { return nil }
        let target = currentIndex + steps
        if towardCanvas > 0 ? target < 0 : target >= canvas.count {
            let primary = NiriProjectedColumn(
                column: lanes.primary,
                windows: projectedWindows(in: lanes.primary, workspaceId: workspaceId),
                durableIndex: columnIndex(of: lanes.primary, in: workspaceId) ?? 0
            )
            return projectedRow(in: primary, targetRowIndex: targetRowIndex)
        }
        guard let wrapped = wrapIndex(target, total: canvas.count, in: workspaceId) else { return nil }
        return projectedRow(in: canvas[wrapped], targetRowIndex: targetRowIndex)
    }

    func pinnedCanvasLeadingSpanLimit(
        for column: NiriContainer,
        state: ViewportState,
        workingFrame: CGRect,
        gap: CGFloat
    ) -> CGFloat {
        guard let workspaceId = column.findRoot()?.workspaceId,
              let lanes = pinnedCanvasLanes(
                  in: workspaceId, workingFrame: workingFrame, gap: gap,
                  orientation: .horizontal, scale: displayScale(in: workspaceId)
              ),
              let columnIndex = lanes.canvas.firstIndex(where: { $0.column === column })
        else { return .infinity }
        var state = state
        normalizePinnedCanvasAnchor(&state, lanes: lanes, gap: gap)
        let anchorIndex = projectedActiveColumnIndex(state: state, columns: lanes.canvas, in: workspaceId)
        let leftEdge = lanes.geometry.canvasWorkingFrame.minX + canvasPosition(of: columnIndex, in: lanes, gap: gap)
            - (canvasPosition(of: anchorIndex, in: lanes, gap: gap) + state.viewOffset)
        if lanes.geometry.laneSide == .right {
            guard anchorIndex <= columnIndex else { return .infinity }
            let rightEdge = leftEdge + projectedPrimarySpan(
                for: lanes.canvas[columnIndex], workingFrame: lanes.geometry.canvasWorkingFrame,
                gap: gap, orientation: .horizontal
            )
            return column.cachedWidth + max(0, lanes.geometry.canvasWorkingFrame.maxX - gap - rightEdge)
        }
        let edgeTravel: CGFloat = anchorIndex > columnIndex ? 2 : 1
        let room = (leftEdge - lanes.geometry.canvasWorkingFrame.minX - gap) / edgeTravel
        return column.cachedWidth + max(0, room)
    }

    func canvasPosition(of index: Int, in lanes: NiriPinnedCanvasLanes, gap: CGFloat) -> CGFloat {
        lanes.canvas[..<index].reduce(0) { position, projected in
            position + projectedPrimarySpan(
                for: projected, workingFrame: lanes.geometry.canvasWorkingFrame, gap: gap, orientation: .horizontal
            ) + gap
        }
    }

    func rebasePinnedCanvasAnchor(
        to column: NiriContainer,
        lanes: NiriPinnedCanvasLanes,
        state: inout ViewportState,
        gap: CGFloat
    ) {
        normalizePinnedCanvasAnchor(&state, lanes: lanes, gap: gap)
        guard let target = lanes.canvas.firstIndex(where: { $0.column === column }) else { return }
        let current = projectedActiveColumnIndex(state: state, columns: lanes.canvas, in: lanes.workspaceId)
        state.rebaseOffset(
            by: canvasPosition(of: current, in: lanes, gap: gap) - canvasPosition(of: target, in: lanes, gap: gap)
        )
        state.activeColumnIndex = lanes.canvas[target].durableIndex
    }

    func pinColumn(
        _ column: NiriContainer,
        context: NiriInteractionContext,
        state: inout ViewportState,
        traveler: WindowToken? = nil
    ) -> Bool {
        assertSanctionedMutation()
        let workspaceId = context.workspaceId
        guard let root = root(for: workspaceId),
              let currentIndex = columnIndex(of: column, in: workspaceId),
              !column.windowNodes.isEmpty
        else { return false }
        let workspace = ensureState(for: workspaceId)
        if pinnedCanvasIntent(in: workspaceId)?.primaryColumnId == column.id { return false }

        let columns = root.columns
        let anchor = columns.indices.contains(currentIndex + 1)
            ? columns[currentIndex + 1]
            : currentIndex > 0 ? columns[currentIndex - 1] : nil
        let members = column.windowNodes
        let travelerToken = traveler.flatMap { token in members.contains { $0.token == token } ? token : nil }
            ?? members.first { $0.id == state.selectedNodeId }?.token
            ?? (column.activeWindow ?? members.first)?.token
        workspace.pinnedCanvas = NiriPinnedCanvasIntent(
            primaryColumnId: column.id,
            primaryRatio: workspace.pinnedCanvas?.primaryRatio ?? NiriPinnedCanvasIntent.defaultPrimaryRatio,
            travelerTokens: travelerToken.map { [$0] } ?? []
        )
        workspace.suspendedPinnedCanvas = nil
        hasPinnedCanvases = true
        hasSuspendedPinnedCanvases = states.values.contains { $0.suspendedPinnedCanvas != nil }
        if currentIndex != 0 {
            if interactiveResize?.workspaceId == workspaceId { clearInteractiveResize() }
            root.insertChild(column, at: 0)
        }
        state.activatePrevColumnOnRemoval = nil
        state.fullscreenViewportRestore = nil
        guard let anchor, let anchorIndex = columnIndex(of: anchor, in: workspaceId) else {
            state.activeColumnIndex = 0
            return true
        }
        state.activeColumnIndex = anchorIndex
        state.rebaseOffset(by: -state.viewOffset)
        if pinnedCanvasLanes(for: context) != nil,
           let anchorWindow = projectedActiveWindow(in: anchor, workspaceId: workspaceId)
        {
            ensureProjectedSelectionVisible(
                node: anchorWindow,
                context: context,
                state: &state,
                animationConfig: nil,
                fromContainerIndex: nil
            )
        }
        return true
    }

    func unpinCanvas(context: NiriInteractionContext, state: inout ViewportState) -> Bool {
        assertSanctionedMutation()
        guard let workspace = states[context.workspaceId], workspace.pinnedCanvas != nil else { return false }
        let wasPinned = pinnedCanvasIntent(in: context.workspaceId) != nil
        if let lanes = pinnedCanvasLanes(for: context) {
            normalizePinnedCanvasAnchor(&state, lanes: lanes, gap: context.gaps)
        }
        workspace.suspendedPinnedCanvas = nil
        clearPinnedCanvas(workspace)
        if wasPinned, let selected = state.selectedNodeId.flatMap({ findNode(by: $0, in: context.workspaceId) }) {
            ensureSelectionVisible(node: selected, context: context, state: &state)
        }
        return wasPinned
    }

    func adjustPinnedCanvasRatio(by delta: CGFloat, in workspaceId: WorkspaceDescriptor.ID) -> Bool {
        assertSanctionedMutation()
        guard pinnedCanvasIntent(in: workspaceId) != nil,
              let workspace = states[workspaceId],
              var intent = workspace.pinnedCanvas,
              intent.adjustPrimaryRatio(by: delta)
        else { return false }
        workspace.pinnedCanvas = intent
        return true
    }
}
