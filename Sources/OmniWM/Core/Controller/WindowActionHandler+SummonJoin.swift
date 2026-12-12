// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation

struct SummonJoinOptions: Sendable {
    var focusOrigin: ManagedFocusOrigin = .keyboardOrProgrammatic
    var commitsFocus: Bool = true
}

extension WindowActionHandler {
    private struct SummonJoinColumnRequest {
        let controller: WMController
        let engine: NiriLayoutEngine
        let handle: WindowHandle
        let adjacentColumn: NiriContainer
        let workspaceId: WorkspaceDescriptor.ID
        let commitsFocus: Bool
        let previousViewport: ViewportState
        var reconcilesBeforeMutation: Bool = true
    }

    @discardableResult
    func summonAndJoinSideColumnOutcome(handle: WindowHandle, side: WindowSummonSide) -> WindowSummonRightOutcome {
        guard let controller,
              let workspace = controller.activeWorkspace(),
              let anchorToken = controller.workspaceManager.selectedManagedToken,
              controller.isSummonJoinAnchorEligible(anchorToken, in: workspace.id)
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
        let snapshot = captureSummonJoinSnapshot(target: target, request: request)
        guard hasCompleteSummonJoinHistory(
            snapshot: snapshot, anchorWorkspaceId: anchorWorkspaceId, controller: controller
        ) else {
            return .actionFailed
        }

        if snapshot.sourceWorkspaceId == anchorWorkspaceId, let adjacentColumn = target.adjacentColumn {
            let joinRequest = SummonJoinColumnRequest(
                controller: controller, engine: target.engine, handle: target.liveHandle,
                adjacentColumn: adjacentColumn, workspaceId: anchorWorkspaceId,
                commitsFocus: commitsFocus, previousViewport: snapshot.anchorViewport
            )
            guard joinTargetIntoSideColumn(joinRequest) else { return .actionFailed }
            if !commitsFocus {
                restoreSummonJoinFocusHistory(
                    snapshot.anchorFocusHistory,
                    in: anchorWorkspaceId,
                    manager: controller.workspaceManager
                )
            }
            controller.niriLayoutHandler.recordLayoutChange(since: snapshot.niriLayoutStart)
            finishSummonJoinPresentation(
                snapshot: snapshot, token: target.liveHandle.id, request: request
            )
            return .summoned
        }

        guard summonWindow(
            handle: target.liveHandle, side: request.side, anchorToken: request.anchorToken,
            anchorWorkspaceId: anchorWorkspaceId,
            options: SummonWindowOptions(
                focusOrigin: request.options.focusOrigin,
                commitsFocus: false,
                recordsLayoutHistory: false,
                reconcilesTargetViewport: target.adjacentColumn == nil
            )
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
                    commitsFocus: commitsFocus, previousViewport: snapshot.anchorViewport,
                    reconcilesBeforeMutation: false
                ))
            guard canJoin else {
                rollbackFailedCrossWorkspaceJoin(target: target, request: request, snapshot: snapshot)
                return .actionFailed
            }
            if !commitsFocus {
                restoreSummonJoinFocusHistory(
                    snapshot.anchorFocusHistory,
                    in: anchorWorkspaceId,
                    manager: controller.workspaceManager
                )
            }
        } else {
            controller.niriLayoutHandler.resetWindowSecondarySpan(target: .window(target.liveHandle))
            if commitsFocus {
                commitSummonJoinSelection(
                    token: target.liveHandle.id,
                    in: anchorWorkspaceId,
                    engine: target.engine,
                    controller: controller
                )
            } else {
                restorePreservedAnchorState(snapshot: snapshot, request: request, engine: target.engine)
            }
        }

        if let mixedHistoryCapture = snapshot.mixedHistoryCapture {
            controller.workspaceManager.withEngineMutationScope {
                controller.recordMixedLayoutTransfer(mixedHistoryCapture)
            }
        } else {
            controller.niriLayoutHandler.recordLayoutChange(since: snapshot.niriLayoutStart)
        }
        finishSummonJoinPresentation(snapshot: snapshot, token: target.liveHandle.id, request: request)
        return .summoned
    }

    private func commitSummonJoinSelection(
        token: WindowToken,
        in workspaceId: WorkspaceDescriptor.ID,
        engine: NiriLayoutEngine,
        controller: WMController
    ) {
        guard let targetNode = engine.findNode(for: token, in: workspaceId) else { return }
        let context = niriInteractionContextForSummonJoin(
            controller: controller,
            engine: engine,
            workspaceId: workspaceId
        )
        controller.workspaceManager.withNiriViewportState(
            for: workspaceId,
            committingIf: { _ in true },
            { state in
                state.selectedNodeId = targetNode.id
                if let col = engine.findColumn(containing: targetNode, in: workspaceId),
                   let colIndex = engine.columnIndex(of: col, in: workspaceId)
                {
                    state.activeColumnIndex = colIndex
                }
                if let context {
                    engine.ensureSelectionVisible(node: targetNode, context: context, state: &state)
                }
            }
        )
    }

    private func validateSummonJoinTarget(
        controller: WMController,
        handle: WindowHandle,
        side: WindowSummonSide,
        anchorToken: WindowToken,
        anchorWorkspaceId: WorkspaceDescriptor.ID
    ) -> SummonJoinTarget? {
        guard controller.isSummonJoinAnchorEligible(anchorToken, in: anchorWorkspaceId),
              controller.workspaceManager.monitor(for: anchorWorkspaceId) != nil,
              controller.isSummonJoinTargetEligible(handle.id, expectedHandle: handle),
              handle.id != anchorToken,
              let targetEntry = controller.workspaceManager.entry(for: handle.id),
              let liveHandle = controller.workspaceManager.handle(for: handle.id),
              controller.workspaceManager.activeLayoutKind(for: anchorWorkspaceId) == .niri,
              let engine = controller.niriEngine,
              !engine.hasLiveDragPlaceholders(in: anchorWorkspaceId),
              controller.workspaceManager.activeLayoutKind(for: targetEntry.workspaceId) != .niri
              || !engine.hasLiveDragPlaceholders(in: targetEntry.workspaceId),
              let anchorNode = engine.findNode(for: anchorToken, in: anchorWorkspaceId),
              !anchorNode.isFullscreen,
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

    private func hasCompleteSummonJoinHistory(
        snapshot: SummonJoinSnapshot,
        anchorWorkspaceId: WorkspaceDescriptor.ID,
        controller: WMController
    ) -> Bool {
        let sourceWorkspaceId = snapshot.sourceWorkspaceId
        if sourceWorkspaceId == anchorWorkspaceId {
            return snapshot.niriLayoutStart?.snapshots[anchorWorkspaceId] != nil
        }
        switch controller.workspaceManager.activeLayoutKind(for: sourceWorkspaceId) {
        case .dwindle:
            return snapshot.mixedHistoryCapture != nil
        case .niri:
            return snapshot.niriLayoutStart?.snapshots[anchorWorkspaceId] != nil
                && snapshot.niriLayoutStart?.snapshots[sourceWorkspaceId] != nil
        }
    }

    private func failureOutcomeForSummonJoin(
        controller: WMController,
        handle: WindowHandle,
        anchorToken: WindowToken,
        anchorWorkspaceId: WorkspaceDescriptor.ID
    ) -> WindowSummonRightOutcome {
        guard controller.isSummonJoinAnchorEligible(anchorToken, in: anchorWorkspaceId) else {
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
        if let override = joinTargetIntoSideColumnOverride {
            return override(request.handle, request.workspaceId)
        }
        let workspaceId = request.workspaceId
        guard let context = niriInteractionContextForSummonJoin(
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
            restorePreservedViewportForSummonJoin(
                request.previousViewport, in: workspaceId, engine: engine, context: context, state: &state
            )
        }
        return true
    }

    private func toggleTabbedWithoutAnimationForSummonJoin(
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
            toggleTabbedWithoutAnimationForSummonJoin(adjacentColumn, engine: engine, context: context)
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
            toggleTabbedWithoutAnimationForSummonJoin(adjacentColumn, engine: engine, context: context)
        }
        guard engine.consumeWindow(
            targetNode, into: adjacentColumn, enteringFrom: .down, context: context, state: &state,
            reconcilesBeforeMutation: request.reconcilesBeforeMutation
        ) else {
            if !wasTabbed {
                toggleTabbedWithoutAnimationForSummonJoin(adjacentColumn, engine: engine, context: context)
            }
            return false
        }
        engine.resetWindowSecondarySpan(targetNode, in: context.workspaceId, orientation: context.orientation)
        return true
    }
}
