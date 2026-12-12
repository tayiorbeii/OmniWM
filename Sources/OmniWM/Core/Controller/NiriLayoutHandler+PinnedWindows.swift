// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

extension NiriLayoutHandler {
    @inline(__always)
    func reconcilePinnedWindows(pass: borrowing NiriLayoutPass, state: inout ViewportState) {
        if pass.engine.hasSuspendedPinnedCanvases,
           pass.engine.states[pass.wsId]?.suspendedPinnedCanvas != nil
        {
            pass.engine.restoreSuspendedPinnedCanvas(in: pass.wsId, state: &state)
        }
        guard hasPendingPinnedTiledHandoffs,
              let pinnedFloats = controller?.pinnedFloats,
              !pinnedFloats.pendingTiledHandoffs.isEmpty
        else { return }
        for token in pinnedFloats.pendingTiledHandoffs {
            guard let node = pass.engine.findNode(for: token, in: pass.wsId),
                  let column = pass.engine.column(of: node)
            else { continue }
            pinnedFloats.finishTiledHandoff(token)
            _ = pass.engine.pinColumn(column, context: pass.interactionContext, state: &state, traveler: token)
        }
    }
}
