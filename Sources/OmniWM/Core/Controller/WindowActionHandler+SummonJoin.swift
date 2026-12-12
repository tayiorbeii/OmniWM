// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation

extension WindowActionHandler {
    private struct SummonJoinTarget {
        let liveHandle: WindowHandle
        let targetEntry: WindowState
        let engine: NiriLayoutEngine
        let adjacentColumn: NiriContainer?
    }

    private struct SummonJoinColumnRequest {
        let controller: WMController
        let engine: NiriLayoutEngine
        let handle: WindowHandle
        let adjacentColumn: NiriContainer
        let side: WindowSummonSide
        let workspaceId: WorkspaceDescriptor.ID
        let commitsFocus: Bool
    }

    @discardableResult
    func summonAndJoinSideColumnOutcome(handle: WindowHandle, side: WindowSummonSide) -> WindowSummonRightOutcome {
        guard let controller,
              let workspace = controller.activeWorkspace(),
              let anchorToken = controller.workspaceManager.selectedManagedToken,
              let anchorEntry = controller.workspaceManager.entry(for: anchorToken),
              anchorEntry.workspaceId == workspace.id,
              controller.workspaceManager.handle(for: anchorToken) != nil,
              !controller.workspaceManager.isAppHidden(pid: anchorEntry.pid)
        else {
            return .noAnchor
        }
        return summonAndJoinSideColumnOutcome(
            handle: handle,
            side: side,
            anchorToken: anchorToken,
            anchorWorkspaceId: workspace.id
        )
    }

    @discardableResult
    func summonAndJoinSideColumnOutcome(
        handle: WindowHandle,
        side: WindowSummonSide,
        anchorToken: WindowToken,
        anchorWorkspaceId: WorkspaceDescriptor.ID,
        focusOrigin: ManagedFocusOrigin = .keyboardOrProgrammatic,
        commitsFocus: Bool = true
    ) -> WindowSummonRightOutcome {
        guard let controller else { return .noAnchor }
        guard let target = validateSummonJoinTarget(
            controller: controller,
            handle: handle,
            side: side,
            anchorToken: anchorToken,
            anchorWorkspaceId: anchorWorkspaceId
        ) else {
            return failureOutcomeForSummonJoin(
                controller: controller,
                handle: handle,
                anchorToken: anchorToken,
                anchorWorkspaceId: anchorWorkspaceId
            )
        }

        return applySummonJoinTarget(
            target,
            controller: controller,
            side: side,
            anchorToken: anchorToken,
            anchorWorkspaceId: anchorWorkspaceId,
            focusOrigin: focusOrigin,
            commitsFocus: commitsFocus
        )
    }

    private func applySummonJoinTarget(
        _ target: SummonJoinTarget,
        controller: WMController,
        side: WindowSummonSide,
        anchorToken: WindowToken,
        anchorWorkspaceId: WorkspaceDescriptor.ID,
        focusOrigin: ManagedFocusOrigin,
        commitsFocus: Bool
    ) -> WindowSummonRightOutcome {
        if target.targetEntry.workspaceId == anchorWorkspaceId, let adjacentColumn = target.adjacentColumn {
            let request = SummonJoinColumnRequest(
                controller: controller, engine: target.engine, handle: target.liveHandle,
                adjacentColumn: adjacentColumn, side: side, workspaceId: anchorWorkspaceId,
                commitsFocus: commitsFocus
            )
            guard joinTargetIntoSideColumn(request) else { return .actionFailed }
            finishSummonJoinPresentation(
                controller: controller, token: target.liveHandle.id, workspaceId: anchorWorkspaceId,
                focusOrigin: focusOrigin, commitsFocus: commitsFocus
            )
            return .summoned
        }

        guard summonWindow(
            handle: target.liveHandle, side: side, anchorToken: anchorToken,
            anchorWorkspaceId: anchorWorkspaceId, focusOrigin: focusOrigin, commitsFocus: false
        ) else {
            return .actionFailed
        }

        if let adjacentColumn = target.adjacentColumn,
           target.engine.columnIndex(of: adjacentColumn, in: anchorWorkspaceId) != nil
        {
            _ = joinTargetIntoSideColumn(SummonJoinColumnRequest(
                controller: controller, engine: target.engine, handle: target.liveHandle,
                adjacentColumn: adjacentColumn, side: side, workspaceId: anchorWorkspaceId,
                commitsFocus: commitsFocus
            ))
        } else {
            controller.niriLayoutHandler.resetWindowSecondarySpan(target: .window(target.liveHandle))
        }

        finishSummonJoinPresentation(
            controller: controller, token: target.liveHandle.id, workspaceId: anchorWorkspaceId,
            focusOrigin: focusOrigin, commitsFocus: commitsFocus
        )
        return .summoned
    }

    private func validateSummonJoinTarget(
        controller: WMController,
        handle: WindowHandle,
        side: WindowSummonSide,
        anchorToken: WindowToken,
        anchorWorkspaceId: WorkspaceDescriptor.ID
    ) -> SummonJoinTarget? {
        guard let anchorEntry = controller.workspaceManager.entry(for: anchorToken),
              anchorEntry.workspaceId == anchorWorkspaceId,
              controller.workspaceManager.handle(for: anchorToken) != nil,
              !controller.workspaceManager.isAppHidden(pid: anchorEntry.pid),
              let targetEntry = controller.workspaceManager.entry(for: handle.id),
              let liveHandle = controller.workspaceManager.handle(for: handle.id),
              liveHandle === handle,
              !controller.workspaceManager.isAppHidden(pid: targetEntry.pid),
              handle.id != anchorToken,
              targetEntry.layoutReason == .standard,
              targetEntry.mode == .tiling,
              targetEntry.hiddenState?.isScratchpad != true,
              controller.workspaceManager.scratchpadIndex(for: targetEntry.token) == nil,
              !controller.workspaceManager.isWindowSuppressedByMacOS(targetEntry.token),
              controller.workspaceManager.activeLayoutKind(for: anchorWorkspaceId) == .niri,
              let engine = controller.niriEngine,
              let anchorNode = engine.findNode(for: anchorToken, in: anchorWorkspaceId),
              let anchorColumn = engine.findColumn(containing: anchorNode, in: anchorWorkspaceId)
        else {
            return nil
        }

        let projectedColumns = engine.projectedColumns(in: anchorWorkspaceId)
        let adjacentColumn: NiriContainer? = projectedColumns
            .firstIndex(where: { $0.column === anchorColumn })
            .flatMap { anchorProjectedIndex in
                let adjacentIndex = side == .left ? anchorProjectedIndex - 1 : anchorProjectedIndex + 1
                return projectedColumns.indices.contains(adjacentIndex)
                    ? projectedColumns[adjacentIndex].column
                    : nil
            }
        return SummonJoinTarget(
            liveHandle: liveHandle,
            targetEntry: targetEntry,
            engine: engine,
            adjacentColumn: adjacentColumn
        )
    }

    private func failureOutcomeForSummonJoin(
        controller: WMController,
        handle: WindowHandle,
        anchorToken: WindowToken,
        anchorWorkspaceId: WorkspaceDescriptor.ID
    ) -> WindowSummonRightOutcome {
        guard let anchorEntry = controller.workspaceManager.entry(for: anchorToken),
              anchorEntry.workspaceId == anchorWorkspaceId,
              controller.workspaceManager.handle(for: anchorToken) != nil,
              !controller.workspaceManager.isAppHidden(pid: anchorEntry.pid)
        else {
            return .noAnchor
        }
        guard controller.workspaceManager.entry(for: handle.id) != nil,
              let liveHandle = controller.workspaceManager.handle(for: handle.id),
              liveHandle === handle
        else {
            return .staleTarget
        }
        guard !controller.workspaceManager.isAppHidden(pid: handle.id.pid) else { return .hiddenTarget }
        guard handle.id != anchorToken else { return .selfSummon }
        guard controller.workspaceManager.activeLayoutKind(for: anchorWorkspaceId) == .niri,
              controller.niriEngine != nil
        else {
            return .unsupportedLayout
        }
        return .actionFailed
    }

    private func joinTargetIntoSideColumn(_ request: SummonJoinColumnRequest) -> Bool {
        let workspaceId = request.workspaceId
        guard let monitor = request.controller.workspaceManager.monitor(for: workspaceId) else { return false }
        let geometry = request.controller.niriInteractionGeometry(for: monitor)
        let orientation = request.controller.niriLayoutHandler.resolvedOrientation(
            for: workspaceId,
            monitor: monitor,
            engine: request.engine
        )
        let context = NiriInteractionContext(
            workspaceId: workspaceId,
            motion: request.controller.motionPolicy.snapshot(),
            workingFrame: geometry.workingFrame,
            gaps: geometry.innerGap,
            orientation: orientation
        )
        let joined = request.controller.workspaceManager.withNiriViewportState(
            for: workspaceId,
            committingIf: { $0 },
            { state in
                performJoinIntoColumnMutation(request: request, context: context, state: &state)
            }
        )
        if joined {
            request.controller.niriLayoutHandler.recordLayoutOperation(
                .windowConsumedOrExpelled(token: request.handle.id),
                in: workspaceId
            )
        }
        return joined
    }

    private func performJoinIntoColumnMutation(
        request: SummonJoinColumnRequest,
        context: NiriInteractionContext,
        state: inout ViewportState
    ) -> Bool {
        let workspaceId = request.workspaceId
        let engine = request.engine
        let adjacentColumn = request.adjacentColumn
        guard let targetNode = engine.findNode(for: request.handle, in: workspaceId),
              let currentColumn = engine.findColumn(containing: targetNode, in: workspaceId)
        else {
            return false
        }
        let savedSelectedNodeId = state.selectedNodeId
        if currentColumn.id == adjacentColumn.id {
            activateTargetInsideAdjacentColumn(
                targetNode: targetNode, adjacentColumn: adjacentColumn,
                engine: engine, context: context, state: &state
            )
        } else {
            guard consumeTargetIntoAdjacentColumn(
                targetNode: targetNode, adjacentColumn: adjacentColumn,
                enteringFrom: .down, engine: engine, context: context, state: &state
            ) else {
                return false
            }
        }
        if !request.commitsFocus {
            state.selectedNodeId = savedSelectedNodeId
        }
        return true
    }

    private func activateTargetInsideAdjacentColumn(
        targetNode: NiriWindow,
        adjacentColumn: NiriContainer,
        engine: NiriLayoutEngine,
        context: NiriInteractionContext,
        state: inout ViewportState
    ) {
        if adjacentColumn.windowNodes.count > 1, !adjacentColumn.isTabbed {
            _ = engine.toggleColumnTabbed(
                adjacentColumn, in: context.workspaceId,
                motion: context.motion, orientation: context.orientation,
                animateWindowMovement: false
            )
        }
        if let idx = adjacentColumn.windowNodes.firstIndex(where: { $0.id == targetNode.id }) {
            adjacentColumn.setActiveTileIdx(idx)
        }
        engine.resetWindowSecondarySpan(targetNode, in: context.workspaceId, orientation: context.orientation)
        state.selectedNodeId = targetNode.id
        engine.ensureSelectionVisible(node: targetNode, context: context, state: &state)
    }

    private func consumeTargetIntoAdjacentColumn(
        targetNode: NiriWindow,
        adjacentColumn: NiriContainer,
        enteringFrom: Direction,
        engine: NiriLayoutEngine,
        context: NiriInteractionContext,
        state: inout ViewportState
    ) -> Bool {
        let wasTabbed = adjacentColumn.isTabbed
        if !wasTabbed {
            _ = engine.toggleColumnTabbed(
                adjacentColumn, in: context.workspaceId,
                motion: context.motion, orientation: context.orientation,
                animateWindowMovement: false
            )
        }
        guard engine.consumeWindow(
            targetNode, into: adjacentColumn, enteringFrom: enteringFrom,
            context: context, state: &state
        ) else {
            if !wasTabbed {
                _ = engine.toggleColumnTabbed(
                    adjacentColumn, in: context.workspaceId,
                    motion: context.motion, orientation: context.orientation,
                    animateWindowMovement: false
                )
            }
            return false
        }
        engine.resetWindowSecondarySpan(targetNode, in: context.workspaceId, orientation: context.orientation)
        return true
    }

    private func finishSummonJoinPresentation(
        controller: WMController,
        token: WindowToken,
        workspaceId: WorkspaceDescriptor.ID,
        focusOrigin: ManagedFocusOrigin,
        commitsFocus: Bool
    ) {
        if commitsFocus {
            _ = controller.workspaceManager.applySessionPatch(
                .init(
                    workspaceId: workspaceId,
                    viewportState: nil,
                    rememberedFocusToken: token,
                    plannedSeq: controller.workspaceManager.worldSeq
                )
            )
            controller.layoutRefreshController.requestLayoutCommandRelayout(
                affectedWorkspaceIds: [workspaceId]
            ) { [weak controller] in
                controller?.focusWindow(token, origin: focusOrigin)
            }
        } else {
            controller.layoutRefreshController.requestLayoutCommandRelayout(affectedWorkspaceIds: [workspaceId])
        }
        controller.layoutRefreshController.startScrollAnimation(for: workspaceId)
    }
}
