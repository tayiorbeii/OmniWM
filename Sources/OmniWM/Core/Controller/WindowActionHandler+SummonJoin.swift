// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation

struct SummonJoinOptions: Sendable {
    var focusOrigin: ManagedFocusOrigin = .keyboardOrProgrammatic
    var commitsFocus: Bool = true
}

extension WindowActionHandler {
    private struct SummonJoinTarget {
        let liveHandle: WindowHandle
        let targetEntry: WindowState
        let engine: NiriLayoutEngine
        let adjacentColumn: NiriContainer?
    }

    private struct SummonJoinExecutionRequest {
        let controller: WMController
        let side: WindowSummonSide
        let anchorToken: WindowToken
        let anchorWorkspaceId: WorkspaceDescriptor.ID
        let options: SummonJoinOptions
    }

    private struct SummonJoinSnapshot {
        let sourceWorkspaceId: WorkspaceDescriptor.ID
        let previousViewport: ViewportState
        let previousRememberedFocus: WindowToken?

        func fallbackFocusToken(request: SummonJoinExecutionRequest) -> WindowToken? {
            previousRememberedFocus
                ?? (sourceWorkspaceId != request.anchorWorkspaceId ? request.anchorToken : nil)
        }
    }

    private struct SummonJoinColumnRequest {
        let controller: WMController
        let engine: NiriLayoutEngine
        let handle: WindowHandle
        let adjacentColumn: NiriContainer
        let workspaceId: WorkspaceDescriptor.ID
        let commitsFocus: Bool
        let previousViewport: ViewportState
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
        options: SummonJoinOptions = .init()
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

        let request = SummonJoinExecutionRequest(
            controller: controller,
            side: side,
            anchorToken: anchorToken,
            anchorWorkspaceId: anchorWorkspaceId,
            options: options
        )
        return applySummonJoinTarget(target, request: request)
    }

    private func applySummonJoinTarget(
        _ target: SummonJoinTarget,
        request: SummonJoinExecutionRequest
    ) -> WindowSummonRightOutcome {
        let controller = request.controller
        let anchorWorkspaceId = request.anchorWorkspaceId
        let commitsFocus = request.options.commitsFocus
        let snapshot = SummonJoinSnapshot(
            sourceWorkspaceId: target.targetEntry.workspaceId,
            previousViewport: controller.workspaceManager.niriViewportState(for: anchorWorkspaceId),
            previousRememberedFocus: controller.workspaceManager.lastFocusedToken(in: anchorWorkspaceId)
        )

        if snapshot.sourceWorkspaceId == anchorWorkspaceId, let adjacentColumn = target.adjacentColumn {
            let joinRequest = SummonJoinColumnRequest(
                controller: controller, engine: target.engine, handle: target.liveHandle,
                adjacentColumn: adjacentColumn, workspaceId: anchorWorkspaceId,
                commitsFocus: commitsFocus, previousViewport: snapshot.previousViewport
            )
            guard joinTargetIntoSideColumn(joinRequest) else { return .actionFailed }
            if !commitsFocus {
                restorePreservedRememberedFocus(snapshot.fallbackFocusToken(request: request), request: request)
            }
            finishSummonJoinPresentation(
                controller: controller, token: target.liveHandle.id,
                workspaceId: anchorWorkspaceId, options: request.options
            )
            return .summoned
        }

        guard summonWindow(
            handle: target.liveHandle, side: request.side, anchorToken: request.anchorToken,
            anchorWorkspaceId: anchorWorkspaceId, focusOrigin: request.options.focusOrigin, commitsFocus: false
        ) else {
            return .actionFailed
        }
        return completeCrossWorkspaceSummonJoin(target: target, request: request, snapshot: snapshot)
    }

    private func completeCrossWorkspaceSummonJoin(
        target: SummonJoinTarget,
        request: SummonJoinExecutionRequest,
        snapshot: SummonJoinSnapshot
    ) -> WindowSummonRightOutcome {
        let controller = request.controller
        let anchorWorkspaceId = request.anchorWorkspaceId
        let commitsFocus = request.options.commitsFocus

        if let adjacentColumn = target.adjacentColumn {
            let canJoin = target.engine.columnIndex(of: adjacentColumn, in: anchorWorkspaceId) != nil
                && joinTargetIntoSideColumn(SummonJoinColumnRequest(
                    controller: controller, engine: target.engine, handle: target.liveHandle,
                    adjacentColumn: adjacentColumn, workspaceId: anchorWorkspaceId,
                    commitsFocus: commitsFocus, previousViewport: snapshot.previousViewport
                ))
            guard canJoin else {
                rollbackFailedCrossWorkspaceJoin(target: target, request: request, snapshot: snapshot)
                return .actionFailed
            }
            if !commitsFocus {
                restorePreservedRememberedFocus(snapshot.fallbackFocusToken(request: request), request: request)
            }
        } else {
            controller.niriLayoutHandler.resetWindowSecondarySpan(target: .window(target.liveHandle))
            if !commitsFocus {
                restorePreservedViewportState(snapshot: snapshot, request: request, engine: target.engine)
            }
        }

        finishSummonJoinPresentation(
            controller: controller, token: target.liveHandle.id,
            workspaceId: anchorWorkspaceId, options: request.options
        )
        return .summoned
    }

    private func rollbackFailedCrossWorkspaceJoin(
        target: SummonJoinTarget,
        request: SummonJoinExecutionRequest,
        snapshot: SummonJoinSnapshot
    ) {
        let controller = request.controller
        let anchorWorkspaceId = request.anchorWorkspaceId
        let sourceWorkspaceId = snapshot.sourceWorkspaceId
        if sourceWorkspaceId != anchorWorkspaceId {
            _ = controller.workspaceNavigationHandler.moveWindow(
                handle: target.liveHandle,
                toWorkspaceId: sourceWorkspaceId
            )
        }
        restorePreservedViewportState(snapshot: snapshot, request: request, engine: target.engine)
        let affectedWorkspaces: Set<WorkspaceDescriptor.ID> = sourceWorkspaceId == anchorWorkspaceId
            ? [anchorWorkspaceId]
            : [anchorWorkspaceId, sourceWorkspaceId]
        controller.layoutRefreshController.requestLayoutCommandRelayout(affectedWorkspaceIds: affectedWorkspaces)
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
              controller.workspaceManager.monitor(for: anchorWorkspaceId) != nil,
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

    private func niriInteractionContext(
        controller: WMController,
        engine: NiriLayoutEngine,
        workspaceId: WorkspaceDescriptor.ID
    ) -> NiriInteractionContext? {
        guard let monitor = controller.workspaceManager.monitor(for: workspaceId) else { return nil }
        let geometry = controller.niriInteractionGeometry(for: monitor)
        let orientation = controller.niriLayoutHandler.resolvedOrientation(
            for: workspaceId, monitor: monitor, engine: engine
        )
        return NiriInteractionContext(
            workspaceId: workspaceId,
            motion: controller.motionPolicy.snapshot(),
            workingFrame: geometry.workingFrame,
            gaps: geometry.innerGap,
            orientation: orientation
        )
    }

    private func joinTargetIntoSideColumn(_ request: SummonJoinColumnRequest) -> Bool {
        if let override = joinTargetIntoSideColumnOverride {
            return override(request.handle, request.workspaceId)
        }
        let workspaceId = request.workspaceId
        guard let context = niriInteractionContext(
            controller: request.controller, engine: request.engine, workspaceId: workspaceId
        ) else {
            return false
        }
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
        guard let targetNode = engine.findNode(for: request.handle, in: workspaceId),
              let currentColumn = engine.findColumn(containing: targetNode, in: workspaceId)
        else {
            return false
        }
        if currentColumn.id == request.adjacentColumn.id {
            activateTargetInsideAdjacentColumn(
                targetNode: targetNode,
                request: request,
                context: context,
                state: &state
            )
        } else {
            guard consumeTargetIntoAdjacentColumn(
                targetNode: targetNode, request: request, context: context, state: &state
            ) else {
                return false
            }
        }
        if !request.commitsFocus {
            restorePreservedViewport(
                request.previousViewport, in: workspaceId, engine: engine, context: context, state: &state
            )
        }
        return true
    }

    private func toggleTabbedWithoutAnimation(
        _ column: NiriContainer, engine: NiriLayoutEngine, context: NiriInteractionContext
    ) {
        _ = engine.toggleColumnTabbed(
            column, in: context.workspaceId, motion: context.motion,
            orientation: context.orientation, animateWindowMovement: false
        )
    }

    private func activateTargetInsideAdjacentColumn(
        targetNode: NiriWindow,
        request: SummonJoinColumnRequest,
        context: NiriInteractionContext,
        state: inout ViewportState
    ) {
        let engine = request.engine
        let adjacentColumn = request.adjacentColumn
        if adjacentColumn.windowNodes.count > 1, !adjacentColumn.isTabbed {
            toggleTabbedWithoutAnimation(adjacentColumn, engine: engine, context: context)
        }
        engine.activateWindow(targetNode.id, in: context.workspaceId)
        engine.resetWindowSecondarySpan(targetNode, in: context.workspaceId, orientation: context.orientation)
        if request.commitsFocus {
            state.selectedNodeId = targetNode.id
            engine.ensureSelectionVisible(node: targetNode, context: context, state: &state)
        }
    }

    private func consumeTargetIntoAdjacentColumn(
        targetNode: NiriWindow,
        request: SummonJoinColumnRequest,
        context: NiriInteractionContext,
        state: inout ViewportState
    ) -> Bool {
        let engine = request.engine
        let adjacentColumn = request.adjacentColumn
        let wasTabbed = adjacentColumn.isTabbed
        if !wasTabbed {
            toggleTabbedWithoutAnimation(adjacentColumn, engine: engine, context: context)
        }
        guard engine.consumeWindow(
            targetNode, into: adjacentColumn, enteringFrom: .down, context: context, state: &state
        ) else {
            if !wasTabbed {
                toggleTabbedWithoutAnimation(adjacentColumn, engine: engine, context: context)
            }
            return false
        }
        engine.resetWindowSecondarySpan(targetNode, in: context.workspaceId, orientation: context.orientation)
        return true
    }

    private func restorePreservedViewportState(
        snapshot: SummonJoinSnapshot, request: SummonJoinExecutionRequest, engine: NiriLayoutEngine
    ) {
        let anchorWorkspaceId = request.anchorWorkspaceId
        if let context = niriInteractionContext(
            controller: request.controller,
            engine: engine,
            workspaceId: anchorWorkspaceId
        ) {
            request.controller.workspaceManager.withNiriViewportState(
                for: anchorWorkspaceId,
                committingIf: { _ in true },
                { state in
                    restorePreservedViewport(
                        snapshot.previousViewport, in: anchorWorkspaceId, engine: engine, context: context,
                        state: &state
                    )
                }
            )
        }
        restorePreservedRememberedFocus(snapshot.fallbackFocusToken(request: request), request: request)
    }

    private func restorePreservedViewport(
        _ previousViewport: ViewportState, in workspaceId: WorkspaceDescriptor.ID,
        engine: NiriLayoutEngine, context: NiriInteractionContext, state: inout ViewportState
    ) {
        state = previousViewport
        if let preservedId = previousViewport.selectedNodeId,
           let preservedNode = engine.findNode(by: preservedId, in: workspaceId) as? NiriWindow,
           let preservedColumn = engine.findColumn(containing: preservedNode, in: workspaceId),
           let preservedIndex = engine.columnIndex(of: preservedColumn, in: workspaceId)
        {
            state.selectedNodeId = preservedNode.id
            state.activeColumnIndex = preservedIndex
            engine.ensureSelectionVisible(node: preservedNode, context: context, state: &state)
            return
        }
        let cols = engine.columns(in: workspaceId)
        state.activeColumnIndex = cols.isEmpty ? 0 : max(0, min(previousViewport.activeColumnIndex, cols.count - 1))
        state.selectedNodeId = cols.isEmpty ? nil : cols[state.activeColumnIndex].activeWindow?.id
    }

    private func restorePreservedRememberedFocus(
        _ rememberedFocusToken: WindowToken?,
        request: SummonJoinExecutionRequest
    ) {
        guard let rememberedFocusToken else { return }
        _ = request.controller.workspaceManager.applySessionPatch(.init(
            workspaceId: request.anchorWorkspaceId, viewportState: nil,
            rememberedFocusToken: rememberedFocusToken, plannedSeq: request.controller.workspaceManager.worldSeq
        ))
    }

    private func finishSummonJoinPresentation(
        controller: WMController, token: WindowToken,
        workspaceId: WorkspaceDescriptor.ID, options: SummonJoinOptions
    ) {
        if options.commitsFocus {
            _ = controller.workspaceManager.applySessionPatch(.init(
                workspaceId: workspaceId, viewportState: nil,
                rememberedFocusToken: token, plannedSeq: controller.workspaceManager.worldSeq
            ))
            controller.layoutRefreshController.requestLayoutCommandRelayout(
                affectedWorkspaceIds: [workspaceId]
            ) { [weak controller] in
                controller?.focusWindow(token, origin: options.focusOrigin)
            }
            controller.layoutRefreshController.startScrollAnimation(for: workspaceId)
        } else {
            controller.layoutRefreshController.requestLayoutCommandRelayout(affectedWorkspaceIds: [workspaceId])
            if controller.workspaceManager.niriViewportState(for: workspaceId).hasPendingOffsetAnimation {
                controller.layoutRefreshController.startScrollAnimation(for: workspaceId)
            }
        }
    }
}
