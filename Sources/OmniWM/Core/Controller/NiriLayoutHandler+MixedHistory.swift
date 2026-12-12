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
}
