// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics

extension NiriLayoutHandler {
    func togglePinnedCanvas() {
        guard let controller, let engine = controller.niriEngine,
              let workspaceId = controller.activeWorkspace()?.id
        else { return }
        if engine.pinnedCanvasIntent(in: workspaceId) != nil {
            unpinCanvas()
        } else {
            pinFocusedColumn()
        }
    }

    func pinFocusedColumn() {
        guard let handle = selectedWindowHandleInActiveWorkspace() else { return }
        commitNormalStructuralMutation(pinColumn(containing: handle))
    }

    func pinColumn(containing handle: WindowHandle) -> StructuralMutationOutcome {
        performStructuralMutation(handle: handle) { ctx, state in
            guard let column = ctx.engine.column(of: ctx.windowNode),
                  ctx.engine.pinColumn(
                      column,
                      context: ctx.interactionContext(motion: ctx.motion),
                      state: &state,
                      traveler: ctx.windowNode.token
                  )
            else { return nil }
            return NiriStructuralMutation(operation: .columnMoved)
        }
    }

    func unpinCanvas() {
        updatePinnedCanvas { engine, context, state in
            engine.unpinCanvas(context: context, state: &state)
        }
    }

    func adjustPinnedLane(by delta: CGFloat) {
        updatePinnedCanvas { engine, context, _ in
            engine.adjustPinnedCanvasRatio(by: delta, in: context.workspaceId)
        }
    }

    private func updatePinnedCanvas(
        _ update: (NiriLayoutEngine, NiriInteractionContext, inout ViewportState) -> Bool
    ) {
        guard let controller else { return }
        withNiriWindowContext(.focused) { engine, _, context, state in
            guard update(engine, context, &state) else { return }
            recordLayoutOperation(.containerPrimarySpanChanged, in: context.workspaceId)
            controller.layoutRefreshController.requestLayoutCommandRelayout(
                affectedWorkspaceIds: [context.workspaceId]
            )
        }
    }
}
