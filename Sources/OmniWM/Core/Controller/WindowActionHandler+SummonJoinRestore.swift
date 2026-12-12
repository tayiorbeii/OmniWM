// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation

extension WindowActionHandler {
    struct SummonJoinTarget {
        let liveHandle: WindowHandle
        let targetEntry: WindowState
        let engine: NiriLayoutEngine
        let adjacentColumn: NiriContainer?
    }

    struct SummonJoinExecutionRequest {
        let controller: WMController
        let side: WindowSummonSide
        let anchorToken: WindowToken
        let anchorWorkspaceId: WorkspaceDescriptor.ID
        let options: SummonJoinOptions
    }

    struct SummonJoinFocusHistory: Equatable {
        let tiledToken: WindowToken?
        let floatingToken: WindowToken?
        let lastToken: WindowToken?

        @MainActor
        init(workspaceId: WorkspaceDescriptor.ID, manager: WorkspaceManager) {
            tiledToken = manager.lastFocusedToken(in: workspaceId)
            floatingToken = manager.lastFloatingFocusedToken(in: workspaceId)
            lastToken = manager.focusSessionSnapshot.lastFocusedByWorkspace[workspaceId]
        }
    }

    struct SummonJoinSourcePlacement {
        let columnIndex: Int?
        let tileIndex: Int?
        let survivingColumn: NiriContainer?
        let columnDisplayMode: ColumnDisplay?
        let columnActiveTileIdx: Int?
        let windowHeight: WeightedSize?
        let windowSizingMode: SizingMode?
        let pinnedCanvasState: NiriPinnedCanvasRollbackState?
        let dwindleSnapshot: DwindleLayoutSnapshot?
        let viewport: ViewportState
        let focusHistory: SummonJoinFocusHistory
    }

    struct SummonJoinSnapshot {
        let sourceWorkspaceId: WorkspaceDescriptor.ID
        let anchorViewport: ViewportState
        let anchorFocusHistory: SummonJoinFocusHistory
        let sourcePlacement: SummonJoinSourcePlacement?
        let mixedHistoryCapture: MixedLayoutHistoryCapture?
        let niriLayoutStart: NiriLayoutChangeStart?
    }

    func captureSummonJoinSnapshot(
        target: SummonJoinTarget,
        request: SummonJoinExecutionRequest
    ) -> SummonJoinSnapshot {
        let controller = request.controller
        let manager = controller.workspaceManager
        let anchorWorkspaceId = request.anchorWorkspaceId
        let sourceWorkspaceId = target.targetEntry.workspaceId
        let sourceIsDwindle = sourceWorkspaceId != anchorWorkspaceId
            && manager.activeLayoutKind(for: sourceWorkspaceId) == .dwindle
        let mixedHistoryCapture: MixedLayoutHistoryCapture? =
            if sourceIsDwindle,
            controller.dwindleEngine?.findNode(for: target.liveHandle.id, in: sourceWorkspaceId) != nil {
                manager.withEngineMutationScope(in: sourceWorkspaceId) {
                    controller.mixedLayoutHistoryStart(from: sourceWorkspaceId, to: anchorWorkspaceId)
                }
            } else {
                nil
            }
        let niriLayoutStart: NiriLayoutChangeStart? = if sourceWorkspaceId == anchorWorkspaceId {
            controller.niriLayoutHandler.layoutChangeStart(in: anchorWorkspaceId)
        } else if !sourceIsDwindle {
            controller.niriLayoutHandler.layoutChangeStartCoveringEveryNiriWorkspace(in: anchorWorkspaceId)
        } else {
            nil
        }
        let sourcePlacement: SummonJoinSourcePlacement? = if sourceWorkspaceId != anchorWorkspaceId {
            captureSourcePlacement(
                token: target.liveHandle.id,
                sourceWorkspaceId: sourceWorkspaceId,
                engine: target.engine,
                controller: controller
            )
        } else {
            nil
        }
        return SummonJoinSnapshot(
            sourceWorkspaceId: sourceWorkspaceId,
            anchorViewport: manager.niriViewportState(for: anchorWorkspaceId),
            anchorFocusHistory: SummonJoinFocusHistory(workspaceId: anchorWorkspaceId, manager: manager),
            sourcePlacement: sourcePlacement,
            mixedHistoryCapture: mixedHistoryCapture,
            niriLayoutStart: niriLayoutStart
        )
    }

    private func captureSourcePlacement(
        token: WindowToken,
        sourceWorkspaceId: WorkspaceDescriptor.ID,
        engine: NiriLayoutEngine,
        controller: WMController
    ) -> SummonJoinSourcePlacement {
        let manager = controller.workspaceManager
        let viewport = manager.niriViewportState(for: sourceWorkspaceId)
        let focusHistory = SummonJoinFocusHistory(workspaceId: sourceWorkspaceId, manager: manager)
        if manager.activeLayoutKind(for: sourceWorkspaceId) == .dwindle,
           let dwindleEngine = controller.dwindleEngine,
           dwindleEngine.findNode(for: token, in: sourceWorkspaceId) != nil
        {
            let dwindleSnapshot = manager.withEngineMutationScope(in: sourceWorkspaceId) {
                dwindleEngine.layoutSnapshot(in: sourceWorkspaceId)
            }
            return SummonJoinSourcePlacement(
                columnIndex: nil, tileIndex: nil, survivingColumn: nil, columnDisplayMode: nil,
                columnActiveTileIdx: nil, windowHeight: nil, windowSizingMode: nil,
                pinnedCanvasState: nil, dwindleSnapshot: dwindleSnapshot,
                viewport: viewport, focusHistory: focusHistory
            )
        }
        guard manager.activeLayoutKind(for: sourceWorkspaceId) == .niri,
              let node = engine.findNode(for: token, in: sourceWorkspaceId),
              let col = engine.findColumn(containing: node, in: sourceWorkspaceId)
        else {
            return SummonJoinSourcePlacement(
                columnIndex: nil, tileIndex: nil, survivingColumn: nil, columnDisplayMode: nil,
                columnActiveTileIdx: nil, windowHeight: nil, windowSizingMode: nil,
                pinnedCanvasState: nil, dwindleSnapshot: nil,
                viewport: viewport, focusHistory: focusHistory
            )
        }
        return SummonJoinSourcePlacement(
            columnIndex: engine.columnIndex(of: col, in: sourceWorkspaceId),
            tileIndex: col.windowNodes.firstIndex(where: { $0.id == node.id }),
            survivingColumn: col.windowNodes.count > 1 ? col : nil,
            columnDisplayMode: col.displayMode,
            columnActiveTileIdx: col.activeTileIdx,
            windowHeight: node.height,
            windowSizingMode: node.sizingMode,
            pinnedCanvasState: engine.pinnedCanvasRollbackState(for: col, in: sourceWorkspaceId),
            dwindleSnapshot: nil,
            viewport: viewport,
            focusHistory: focusHistory
        )
    }

    func niriInteractionContextForSummonJoin(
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

    @discardableResult
    func rollbackFailedCrossWorkspaceJoin(
        target: SummonJoinTarget,
        request: SummonJoinExecutionRequest,
        snapshot: SummonJoinSnapshot
    ) -> Bool {
        let controller = request.controller
        let anchorWorkspaceId = request.anchorWorkspaceId
        let sourceWorkspaceId = snapshot.sourceWorkspaceId
        var reversed = true

        if sourceWorkspaceId != anchorWorkspaceId {
            let outcome = controller.workspaceNavigationHandler.moveWindow(
                handle: target.liveHandle,
                toWorkspaceId: sourceWorkspaceId,
                placement: nil,
                focusUpdate: .none,
                recordsLayoutHistory: false
            )
            if case .changed = outcome {
                if let sourcePlacement = snapshot.sourcePlacement {
                    restoreSourceWorkspaceAfterRollback(
                        target: target,
                        sourceWorkspaceId: sourceWorkspaceId,
                        placement: sourcePlacement,
                        controller: controller
                    )
                }
            } else {
                reversed = false
            }
        }

        restorePreservedAnchorState(
            snapshot: snapshot,
            request: request,
            engine: target.engine,
            preserveExactViewport: reversed
        )
        let affectedWorkspaces: Set<WorkspaceDescriptor.ID> = sourceWorkspaceId == anchorWorkspaceId
            ? [anchorWorkspaceId]
            : [anchorWorkspaceId, sourceWorkspaceId]
        controller.layoutRefreshController.requestLayoutCommandRelayout(affectedWorkspaceIds: affectedWorkspaces)
        return reversed
    }

    private func restoreSourceWorkspaceAfterRollback(
        target: SummonJoinTarget,
        sourceWorkspaceId: WorkspaceDescriptor.ID,
        placement: SummonJoinSourcePlacement,
        controller: WMController
    ) {
        switch controller.workspaceManager.activeLayoutKind(for: sourceWorkspaceId) {
        case .niri:
            let engine = target.engine
            controller.workspaceManager.withNiriViewportState(
                for: sourceWorkspaceId,
                committingIf: { _ in true },
                { state in
                    restoreNiriSourceColumnPlacement(
                        token: target.liveHandle.id,
                        sourceWorkspaceId: sourceWorkspaceId,
                        placement: placement,
                        engine: engine
                    )
                    restoreExactViewportForSummonJoinRollback(
                        placement.viewport, in: sourceWorkspaceId,
                        engine: engine, state: &state
                    )
                }
            )
        case .dwindle:
            if let dwindleSnapshot = placement.dwindleSnapshot,
               let dwindleEngine = controller.dwindleEngine
            {
                controller.workspaceManager.withEngineMutationScope(in: sourceWorkspaceId) {
                    dwindleEngine.restoreLayoutSnapshot(dwindleSnapshot, in: sourceWorkspaceId)
                }
            }
        }
        restoreSummonJoinFocusHistory(
            placement.focusHistory,
            in: sourceWorkspaceId,
            manager: controller.workspaceManager
        )
    }

    private func restoreNiriSourceColumnPlacement(
        token: WindowToken,
        sourceWorkspaceId: WorkspaceDescriptor.ID,
        placement: SummonJoinSourcePlacement,
        engine: NiriLayoutEngine
    ) {
        guard let restoredNode = engine.findNode(for: token, in: sourceWorkspaceId),
              let restoredColumn = engine.findColumn(containing: restoredNode, in: sourceWorkspaceId)
        else {
            return
        }
        let targetColumn: NiriContainer
        if let survivingColumn = placement.survivingColumn,
           engine.columnIndex(of: survivingColumn, in: sourceWorkspaceId) != nil,
           survivingColumn !== restoredColumn
        {
            let insertIdx = max(0, min(
                placement.tileIndex ?? survivingColumn.windowNodes.count,
                survivingColumn.windowNodes.count
            ))
            survivingColumn.insertChild(restoredNode, at: insertIdx)
            if restoredColumn.children.isEmpty {
                restoredColumn.remove()
            }
            targetColumn = survivingColumn
        } else {
            if let root = engine.root(for: sourceWorkspaceId),
               let durableIndex = placement.columnIndex,
               engine.columnIndex(of: restoredColumn, in: sourceWorkspaceId) != durableIndex
            {
                root.insertChild(restoredColumn, at: durableIndex)
            }
            targetColumn = restoredColumn
        }
        if let displayMode = placement.columnDisplayMode {
            targetColumn.displayMode = displayMode
        }
        if let activeTileIdx = placement.columnActiveTileIdx {
            targetColumn.setActiveTileIdx(activeTileIdx)
        }
        engine.updateTabbedColumnVisibility(column: targetColumn)
        if let pinnedCanvasState = placement.pinnedCanvasState {
            engine.restorePinnedCanvasRollbackState(pinnedCanvasState, for: targetColumn, in: sourceWorkspaceId)
        }
        if let windowHeight = placement.windowHeight {
            restoredNode.height = windowHeight
        }
        if let windowSizingMode = placement.windowSizingMode {
            restoredNode.sizingMode = windowSizingMode
        }
    }

    func restorePreservedAnchorState(
        snapshot: SummonJoinSnapshot,
        request: SummonJoinExecutionRequest,
        engine: NiriLayoutEngine,
        preserveExactViewport: Bool = false
    ) {
        let controller = request.controller
        let anchorWorkspaceId = request.anchorWorkspaceId
        if preserveExactViewport {
            controller.workspaceManager.withNiriViewportState(
                for: anchorWorkspaceId,
                committingIf: { _ in true },
                { state in
                    restoreExactViewportForSummonJoinRollback(
                        snapshot.anchorViewport, in: anchorWorkspaceId,
                        engine: engine, state: &state
                    )
                }
            )
        } else if let context = niriInteractionContextForSummonJoin(
            controller: controller, engine: engine, workspaceId: anchorWorkspaceId
        ) {
            controller.workspaceManager.withNiriViewportState(
                for: anchorWorkspaceId,
                committingIf: { _ in true },
                { state in
                    restorePreservedViewportForSummonJoin(
                        snapshot.anchorViewport, in: anchorWorkspaceId,
                        engine: engine, context: context, state: &state
                    )
                }
            )
        }
        restoreSummonJoinFocusHistory(
            snapshot.anchorFocusHistory,
            in: anchorWorkspaceId,
            manager: controller.workspaceManager
        )
    }

    func restoreExactViewportForSummonJoinRollback(
        _ previousViewport: ViewportState,
        in workspaceId: WorkspaceDescriptor.ID,
        engine: NiriLayoutEngine,
        state: inout ViewportState
    ) {
        state = previousViewport
        let cols = engine.columns(in: workspaceId)
        guard let preservedId = previousViewport.selectedNodeId else {
            state.activeColumnIndex = cols.isEmpty ? 0 : max(0, min(previousViewport.activeColumnIndex, cols.count - 1))
            return
        }
        if let preservedNode = engine.findNode(by: preservedId, in: workspaceId) as? NiriWindow,
           let preservedColumn = engine.findColumn(containing: preservedNode, in: workspaceId),
           let preservedIndex = engine.columnIndex(of: preservedColumn, in: workspaceId)
        {
            if !cols.indices.contains(state.activeColumnIndex) {
                state.activeColumnIndex = preservedIndex
            }
            return
        }
        state.activeColumnIndex = cols.isEmpty ? 0 : max(0, min(previousViewport.activeColumnIndex, cols.count - 1))
        state.selectedNodeId = cols.isEmpty ? nil : cols[state.activeColumnIndex].activeWindow?.id
    }

    func restorePreservedViewportForSummonJoin(
        _ previousViewport: ViewportState,
        in workspaceId: WorkspaceDescriptor.ID,
        engine: NiriLayoutEngine,
        context: NiriInteractionContext,
        state: inout ViewportState
    ) {
        state = previousViewport
        if let preservedId = previousViewport.selectedNodeId,
           let preservedNode = engine.findNode(by: preservedId, in: workspaceId) as? NiriWindow,
           let preservedColumn = engine.findColumn(containing: preservedNode, in: workspaceId),
           let preservedIndex = engine.columnIndex(of: preservedColumn, in: workspaceId)
        {
            if preservedNode.isHiddenInTabbedMode {
                engine.activateWindow(preservedNode.id, in: workspaceId)
            }
            state.selectedNodeId = preservedNode.id
            state.activeColumnIndex = preservedIndex
            engine.ensureSelectionVisible(node: preservedNode, context: context, state: &state)
            return
        }
        let cols = engine.columns(in: workspaceId)
        state.activeColumnIndex = cols.isEmpty ? 0 : max(0, min(previousViewport.activeColumnIndex, cols.count - 1))
        state.selectedNodeId = cols.isEmpty ? nil : cols[state.activeColumnIndex].activeWindow?.id
    }

    func restoreSummonJoinFocusHistory(
        _ history: SummonJoinFocusHistory,
        in workspaceId: WorkspaceDescriptor.ID,
        manager: WorkspaceManager
    ) {
        guard SummonJoinFocusHistory(workspaceId: workspaceId, manager: manager) != history else { return }
        manager.forgetRememberedFocus(in: workspaceId)
        if let lastToken = history.lastToken {
            _ = manager.rememberFocus(lastToken, in: workspaceId)
        }
        for token in [history.tiledToken, history.floatingToken].compactMap(\.self) {
            _ = manager.applySessionPatch(.init(
                workspaceId: workspaceId,
                viewportState: nil,
                rememberedFocusToken: token,
                plannedSeq: manager.worldSeq
            ))
        }
    }

    func finishSummonJoinPresentation(
        snapshot: SummonJoinSnapshot,
        token: WindowToken,
        request: SummonJoinExecutionRequest
    ) {
        let controller = request.controller
        let anchorWorkspaceId = request.anchorWorkspaceId
        let focusOrigin = request.options.focusOrigin
        let affectedWorkspaces: Set<WorkspaceDescriptor.ID> = snapshot.sourceWorkspaceId == anchorWorkspaceId
            ? [anchorWorkspaceId]
            : [anchorWorkspaceId, snapshot.sourceWorkspaceId]
        if request.options.commitsFocus {
            _ = controller.workspaceManager.applySessionPatch(.init(
                workspaceId: anchorWorkspaceId,
                viewportState: nil,
                rememberedFocusToken: token,
                plannedSeq: controller.workspaceManager.worldSeq
            ))
            controller.layoutRefreshController.requestLayoutCommandRelayout(
                affectedWorkspaceIds: affectedWorkspaces
            ) { [weak controller] in
                controller?.focusWindow(token, origin: focusOrigin)
            }
            controller.layoutRefreshController.startScrollAnimation(for: anchorWorkspaceId)
        } else {
            controller.layoutRefreshController.requestLayoutCommandRelayout(
                affectedWorkspaceIds: affectedWorkspaces
            )
            if controller.workspaceManager.niriViewportState(for: anchorWorkspaceId).hasPendingOffsetAnimation {
                controller.layoutRefreshController.startScrollAnimation(for: anchorWorkspaceId)
            }
        }
    }
}
