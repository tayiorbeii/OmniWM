// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

extension NiriLayoutHandler {
    func stepMixedLayoutHistory(
        _ direction: NiriLayoutHistoryDirection,
        in workspaceId: WorkspaceDescriptor.ID,
        keepingFocus: Bool,
        engine: NiriLayoutEngine,
        controller: WMController
    ) -> Bool? {
        while engine.hasForeignLayoutHistory(direction, in: workspaceId) {
            let focused = focusedToken(in: workspaceId)
            let drawn = engine.drawnLayout(in: workspaceId)
            guard let result = controller.stepMixedLayoutHistory(
                direction == .undo ? .undo : .redo, in: workspaceId, keepingFocus: keepingFocus
            ) else { return false }
            if result.changed {
                return applyLayoutHistoryStep(
                    in: workspaceId, drawn: drawn, focusedBefore: focused, keepingFocus: keepingFocus,
                    frontsRestoredWindow: !keepingFocus && !result.followed
                ) { _, _, _ in NiriLayoutHistoryStep(focused: result.focused) }
            }
            if applyLayoutHistoryStep(
                in: workspaceId, keepingFocus: keepingFocus, frontsRestoredWindow: !keepingFocus,
                step: { engine, id, focused in engine.stepLayoutHistory(direction, in: id, focused: focused) }
            ) { return true }
        }
        return nil
    }

    func finishTransferredHistoryStep(
        stepped: Bool,
        transfers: NiriLayoutTransfers,
        followed: (token: WindowToken, workspaceId: WorkspaceDescriptor.ID)?,
        engine: NiriLayoutEngine,
        controller: WMController
    ) {
        let isExcluded: (WindowToken) -> Bool = { controller.workspaceManager.isWindowSuppressedByMacOS($0) }
        for other in Set(transfers.sendAway.map(\.workspaceId) + transfers.bringIn.map(\.from)) {
            controller.workspaceManager.withNiriViewportState(for: other) { state in
                state.selectedNodeId = engine.validateVisibleSelection(
                    state.selectedNodeId,
                    in: other,
                    isExcluded: isExcluded
                )
            }
            reconcileRememberedFocusAfterHistoryReplay(
                in: other,
                engine: engine,
                controller: controller,
                preservesRememberedSelection: true
            )
            requestLayoutCommandRelayout(in: other)
        }
        if stepped,
           let followed,
           let found = engine.findNode(for: followed.token, in: followed.workspaceId),
           let window = engine.visibleRestoredWindow(
               for: found,
               in: followed.workspaceId,
               isExcluded: isExcluded
           )
        {
            controller.workspaceManager
                .withNiriViewportState(for: followed.workspaceId) { $0.selectedNodeId = window.id }
            frontRestoredWindow(window, in: followed.workspaceId, controller: controller)
        }
    }

    func reconcileGatheredWorkspaces(
        for plan: NiriGatherPlan,
        controller: WMController
    ) {
        guard let engine = controller.niriEngine else { return }
        let isExcluded: (WindowToken) -> Bool = { controller.workspaceManager.isWindowSuppressedByMacOS($0) }
        let destinationId = plan.destinationWorkspaceId
        controller.workspaceManager.withNiriViewportState(for: destinationId) { state in
            state.selectedNodeId = engine.validateVisibleSelection(
                state.selectedNodeId,
                in: destinationId,
                isExcluded: isExcluded
            )
        }
        for sourceId in plan.affectedWorkspaceIds where sourceId != destinationId {
            controller.workspaceManager.withNiriViewportState(for: sourceId) { state in
                state.selectedNodeId = engine.validateVisibleSelection(
                    state.selectedNodeId,
                    in: sourceId,
                    isExcluded: isExcluded
                )
            }
            reconcileRememberedFocusAfterHistoryReplay(
                in: sourceId,
                engine: engine,
                controller: controller,
                preservesRememberedSelection: true
            )
        }
    }

    func applyRestoredHistorySelection(
        token: WindowToken?,
        focused: WindowToken?,
        engine: NiriLayoutEngine,
        context: NiriInteractionContext,
        state: inout ViewportState
    ) -> NiriWindow? {
        guard let controller else { return nil }
        let isExcluded: (WindowToken) -> Bool = { controller.workspaceManager.isWindowSuppressedByMacOS($0) }
        if let token,
           let found = engine.findNode(for: token, in: context.workspaceId),
           let window = engine.visibleRestoredWindow(
               for: found,
               in: context.workspaceId,
               isExcluded: isExcluded
           )
        {
            selectRestoredWindow(window, engine: engine, context: context, state: &state)
            return window.token != focused ? window : nil
        }
        state.selectedNodeId = engine.validateVisibleSelection(
            state.selectedNodeId,
            in: context.workspaceId,
            isExcluded: isExcluded
        )
        return nil
    }

    func finishAppliedLayoutHistoryStep(
        _ fronted: NiriWindow?,
        stepped: Bool,
        in workspaceId: WorkspaceDescriptor.ID
    ) {
        guard let controller else { return }
        if let fronted {
            frontRestoredWindow(fronted, in: workspaceId, controller: controller)
        }
        if stepped, let niriEngine = controller.niriEngine {
            reconcileRememberedFocusAfterHistoryReplay(
                in: workspaceId,
                engine: niriEngine,
                controller: controller
            )
        }
    }

    private struct ReconciledRememberedFocus: Equatable {
        let primary: WindowToken?
        let tiled: WindowToken?
        let floating: WindowToken?

        func clearsAnyField(to desired: ReconciledRememberedFocus) -> Bool {
            (primary != nil && desired.primary == nil)
                || (tiled != nil && desired.tiled == nil)
                || (floating != nil && desired.floating == nil)
        }
    }

    func reconcileRememberedFocusAfterHistoryReplay(
        in workspaceId: WorkspaceDescriptor.ID,
        engine: NiriLayoutEngine,
        controller: WMController,
        preservesRememberedSelection: Bool = false
    ) {
        let manager = controller.workspaceManager
        guard manager.activeLayoutKind(for: workspaceId) == .niri else { return }

        let fallbackTiled = selectedVisibleTiledToken(
            in: workspaceId,
            engine: engine,
            manager: manager
        )
        let desired = resolvedRememberedFocus(
            in: workspaceId,
            fallbackTiled: fallbackTiled,
            engine: engine,
            manager: manager
        )
        if preservesRememberedSelection {
            syncViewportSelectionWithReconciledFocus(desired, in: workspaceId, engine: engine, manager: manager)
        }
        normalizeTransientHiddenStateForFocusResolution(desired.primary, in: workspaceId, manager: manager)
        normalizeTransientHiddenStateForFocusResolution(desired.tiled, in: workspaceId, manager: manager)
        applyReconciledRememberedFocus(desired, in: workspaceId, manager: manager)
    }

    private func syncViewportSelectionWithReconciledFocus(
        _ desired: ReconciledRememberedFocus,
        in workspaceId: WorkspaceDescriptor.ID,
        engine: NiriLayoutEngine,
        manager: WorkspaceManager
    ) {
        let preferredNodeId = desired.tiled.flatMap { engine.findNode(for: $0, in: workspaceId)?.id }
        guard manager.niriViewportState(for: workspaceId).selectedNodeId != preferredNodeId else { return }

        manager.withNiriViewportState(for: workspaceId) { state in
            state.selectedNodeId = preferredNodeId
        }
    }

    private func resolvedRememberedFocus(
        in workspaceId: WorkspaceDescriptor.ID,
        fallbackTiled: WindowToken?,
        engine: NiriLayoutEngine,
        manager: WorkspaceManager
    ) -> ReconciledRememberedFocus {
        let desiredTiled = resolvedTiledRememberedFocus(
            in: workspaceId,
            fallbackTiled: fallbackTiled,
            engine: engine,
            manager: manager
        )
        let desiredFloating = resolvedFloatingRememberedFocus(in: workspaceId, manager: manager)
        let desiredPrimary = resolvedPrimaryRememberedFocus(
            in: workspaceId,
            fallbackTiled: desiredTiled,
            engine: engine,
            manager: manager
        )
        return ReconciledRememberedFocus(
            primary: desiredPrimary,
            tiled: desiredTiled,
            floating: desiredFloating
        )
    }

    private func resolvedPrimaryRememberedFocus(
        in workspaceId: WorkspaceDescriptor.ID,
        fallbackTiled: WindowToken?,
        engine: NiriLayoutEngine,
        manager: WorkspaceManager
    ) -> WindowToken? {
        guard let currentPrimary = manager.focusSessionSnapshot.lastFocusedByWorkspace[workspaceId] else {
            return nil
        }
        if manager.eligibleFocusCandidate(currentPrimary, in: workspaceId, mode: .floating) != nil
            || isValidRememberedTiledToken(currentPrimary, in: workspaceId, engine: engine, manager: manager)
        {
            return currentPrimary
        }
        return fallbackTiled ?? manager.preferredFloatingFocusToken(in: workspaceId)
    }

    private func resolvedTiledRememberedFocus(
        in workspaceId: WorkspaceDescriptor.ID,
        fallbackTiled: WindowToken?,
        engine: NiriLayoutEngine,
        manager: WorkspaceManager
    ) -> WindowToken? {
        if let currentTiled = manager.focusSessionSnapshot.lastTiledFocusedByWorkspace[workspaceId],
           isValidRememberedTiledToken(currentTiled, in: workspaceId, engine: engine, manager: manager)
        {
            return currentTiled
        }
        return fallbackTiled
    }

    private func resolvedFloatingRememberedFocus(
        in workspaceId: WorkspaceDescriptor.ID,
        manager: WorkspaceManager
    ) -> WindowToken? {
        guard let currentFloating = manager.focusSessionSnapshot.lastFloatingFocusedByWorkspace[workspaceId] else {
            return nil
        }
        if manager.eligibleFocusCandidate(currentFloating, in: workspaceId, mode: .floating) != nil {
            return currentFloating
        }
        return manager.preferredFloatingFocusToken(in: workspaceId)
    }

    private func applyReconciledRememberedFocus(
        _ desired: ReconciledRememberedFocus,
        in workspaceId: WorkspaceDescriptor.ID,
        manager: WorkspaceManager
    ) {
        let snapshot = manager.focusSessionSnapshot
        let current = ReconciledRememberedFocus(
            primary: snapshot.lastFocusedByWorkspace[workspaceId],
            tiled: snapshot.lastTiledFocusedByWorkspace[workspaceId],
            floating: snapshot.lastFloatingFocusedByWorkspace[workspaceId]
        )
        guard desired != current else { return }

        if current.clearsAnyField(to: desired) {
            manager.forgetRememberedFocus(in: workspaceId)
        }
        if let primary = desired.primary,
           manager.focusSessionSnapshot.lastFocusedByWorkspace[workspaceId] != primary
        {
            _ = manager.rememberFocus(primary, in: workspaceId)
        }
        syncRememberedFocusFallback(
            desired.tiled,
            current: manager.focusSessionSnapshot.lastTiledFocusedByWorkspace[workspaceId],
            in: workspaceId,
            manager: manager
        )
        syncRememberedFocusFallback(
            desired.floating,
            current: manager.focusSessionSnapshot.lastFloatingFocusedByWorkspace[workspaceId],
            in: workspaceId,
            manager: manager
        )
    }

    private func syncRememberedFocusFallback(
        _ desired: WindowToken?,
        current: WindowToken?,
        in workspaceId: WorkspaceDescriptor.ID,
        manager: WorkspaceManager
    ) {
        guard let desired, current != desired else { return }
        _ = manager.rememberFocusFallback(desired, in: workspaceId)
    }

    func normalizeTransientHiddenStateForFocusResolution(
        _ token: WindowToken?,
        in workspaceId: WorkspaceDescriptor.ID,
        manager: WorkspaceManager
    ) {
        guard !isShownOnADisplay(workspaceId),
              let token,
              let entry = manager.entry(for: token),
              entry.workspaceId == workspaceId,
              entry.mode == .tiling,
              let hiddenState = entry.hiddenState,
              hiddenState.offscreenSide != nil
        else {
            return
        }
        manager.setHiddenState(
            HiddenState(
                proportionalPosition: hiddenState.proportionalPosition,
                referenceMonitorId: hiddenState.referenceMonitorId,
                reason: .workspaceInactive
            ),
            for: token
        )
    }

    private func selectedVisibleTiledToken(
        in workspaceId: WorkspaceDescriptor.ID,
        engine: NiriLayoutEngine,
        manager: WorkspaceManager
    ) -> WindowToken? {
        let isExcluded: (WindowToken) -> Bool = { manager.isWindowSuppressedByMacOS($0) }
        let currentSelection = manager.niriViewportState(for: workspaceId).selectedNodeId
        guard let visibleNodeId = engine.validateVisibleSelection(
                  currentSelection,
                  in: workspaceId,
                  isExcluded: isExcluded
              ),
              let visibleWindow = engine.findNode(by: visibleNodeId, in: workspaceId) as? NiriWindow
        else {
            return nil
        }
        return isEligibleTiledEntry(visibleWindow.token, in: workspaceId, manager: manager)
            ? visibleWindow.token
            : nil
    }

    private func isValidRememberedTiledToken(
        _ token: WindowToken,
        in workspaceId: WorkspaceDescriptor.ID,
        engine: NiriLayoutEngine,
        manager: WorkspaceManager
    ) -> Bool {
        guard isEligibleTiledEntry(token, in: workspaceId, manager: manager),
              let node = engine.findNode(for: token, in: workspaceId)
        else {
            return false
        }
        return engine.visibleRestoredWindow(
            for: node,
            in: workspaceId,
            isExcluded: { manager.isWindowSuppressedByMacOS($0) }
        )?.id == node.id
    }

    private func isEligibleTiledEntry(
        _ token: WindowToken,
        in workspaceId: WorkspaceDescriptor.ID,
        manager: WorkspaceManager
    ) -> Bool {
        guard let entry = manager.entry(for: token) else { return false }
        return entry.workspaceId == workspaceId
            && entry.mode == .tiling
            && !manager.isWindowSuppressedByMacOS(token)
            && entry.hiddenState?.isScratchpad != true
    }
}
