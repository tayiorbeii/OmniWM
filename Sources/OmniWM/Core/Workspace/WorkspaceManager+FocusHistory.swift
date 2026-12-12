// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation
import QuartzCore

extension WorkspaceManager {
    @discardableResult
    func rememberFocus(_ token: WindowToken, in workspaceId: WorkspaceDescriptor.ID) -> Bool {
        let mode = windowMode(for: token) ?? .tiling
        let changed = focusSessionSnapshot.lastFocusedByWorkspace[workspaceId] != token
            || focusSessionSnapshot.focusFallbackToken(in: workspaceId, mode: mode) != token
        guard changed else { return false }
        recordReconcileEvent(
            .focusRemembered(
                token: token,
                workspaceId: workspaceId,
                mode: mode,
                source: .workspaceManager
            )
        )
        return true
    }

    @discardableResult
    func rememberFocusFallback(_ token: WindowToken, in workspaceId: WorkspaceDescriptor.ID) -> Bool {
        let mode = windowMode(for: token) ?? .tiling
        guard focusSessionSnapshot.focusFallbackToken(in: workspaceId, mode: mode) != token else { return false }
        recordReconcileEvent(
            .focusFallbackRemembered(
                token: token,
                workspaceId: workspaceId,
                mode: mode,
                source: .workspaceManager
            )
        )
        return true
    }

    func forgetRememberedFocus(in workspaceId: WorkspaceDescriptor.ID) {
        recordReconcileEvent(
            .focusForgotten(
                workspaceIds: [workspaceId],
                source: .workspaceManager
            )
        )
    }

    @discardableResult
    func commitWorkspaceSelection(
        nodeId: NodeId?,
        focusedToken: WindowToken?,
        in workspaceId: WorkspaceDescriptor.ID,
        onMonitor _: Monitor.ID? = nil
    ) -> Bool {
        var changed = false

        if let nodeId {
            let currentSelection = niriViewportState(for: workspaceId).selectedNodeId
            if currentSelection != nodeId {
                recordReconcileEvent(
                    .selectionChanged(
                        workspaceId: workspaceId,
                        nodeId: nodeId,
                        source: .workspaceManager
                    )
                )
                changed = true
            }
        }

        if let focusedToken {
            changed = rememberFocus(focusedToken, in: workspaceId) || changed
        }

        return changed
    }

    @discardableResult
    func applySessionPatch(_ patch: WorkspaceSessionPatch) -> Bool {
        guard isSeqCurrent(
            patch.plannedSeq,
            for: patch.workspaceId,
            domains: .layoutCommit
        ) else {
            return false
        }

        var changed = false

        if var viewportState = patch.viewportState {
            normalizeNiriRefreshRate(&viewportState, for: patch.workspaceId)
            recordReconcileEvent(
                .viewportCommitted(
                    workspaceId: patch.workspaceId,
                    state: viewportState,
                    source: .workspaceManager
                )
            )
            changed = true
        }

        if let rememberedFocusToken = patch.rememberedFocusToken {
            if isSeqCurrent(
                patch.plannedSeq,
                for: patch.workspaceId,
                domains: .focusCommit
            ) {
                changed = rememberFocusFallback(rememberedFocusToken, in: patch.workspaceId) || changed
            }
        }

        return changed
    }

    func lastFocusedToken(in workspaceId: WorkspaceDescriptor.ID) -> WindowToken? {
        focusSessionSnapshot.lastTiledFocusedByWorkspace[workspaceId]
    }

    func lastFloatingFocusedToken(in workspaceId: WorkspaceDescriptor.ID) -> WindowToken? {
        focusSessionSnapshot.lastFloatingFocusedByWorkspace[workspaceId]
    }

    func rememberedTiledFocusToken(in workspaceId: WorkspaceDescriptor.ID) -> WindowToken? {
        if let pendingToken = eligibleFocusCandidate(
               focusSessionSnapshot.pendingManagedFocus.token,
               in: workspaceId,
               mode: .tiling
           ),
           focusSessionSnapshot.pendingManagedFocus.workspaceId == workspaceId
        {
            return pendingToken
        }

        if let remembered = eligibleFocusCandidate(
            focusSessionSnapshot.lastTiledFocusedByWorkspace[workspaceId],
            in: workspaceId,
            mode: .tiling
        ) {
            return remembered
        }

        return eligibleFocusCandidate(
            focusSessionSnapshot.selectedManagedToken,
            in: workspaceId,
            mode: .tiling
        )
    }

    func preferredFocusToken(in workspaceId: WorkspaceDescriptor.ID) -> WindowToken? {
        if let remembered = rememberedTiledFocusToken(in: workspaceId) {
            return remembered
        }

        return windowQueries.firstToken(in: workspaceId, mode: .tiling) {
            isFocusResolutionEligible($0, in: workspaceId, mode: .tiling)
        }
    }

    func preferredVisibleTiledFocusToken(in workspaceId: WorkspaceDescriptor.ID) -> WindowToken? {
        if focusSessionSnapshot.pendingManagedFocus.workspaceId == workspaceId,
           let pendingToken = eligibleFocusCandidate(
               focusSessionSnapshot.pendingManagedFocus.token,
               in: workspaceId,
               mode: .tiling
           )
        {
            return pendingToken
        }

        if let remembered = eligibleFocusCandidate(
               focusSessionSnapshot.lastTiledFocusedByWorkspace[workspaceId],
               in: workspaceId,
               mode: .tiling
           ),
           let visibleRemembered = visibleTiledFocusCandidate(remembered, in: workspaceId)
        {
            return visibleRemembered
        }

        if let selected = eligibleFocusCandidate(
               focusSessionSnapshot.selectedManagedToken,
               in: workspaceId,
               mode: .tiling
           ),
           let visibleSelected = visibleTiledFocusCandidate(selected, in: workspaceId)
        {
            return visibleSelected
        }

        if let visibleNiriToken = preferredVisibleNiriFocusToken(in: workspaceId) {
            return visibleNiriToken
        }

        return windowQueries.firstToken(in: workspaceId, mode: .tiling) {
            isFocusResolutionEligible($0, in: workspaceId, mode: .tiling)
        }
    }

    private func isPendingTiledFocus(_ token: WindowToken, in workspaceId: WorkspaceDescriptor.ID) -> Bool {
        focusSessionSnapshot.pendingManagedFocus.workspaceId == workspaceId
            && focusSessionSnapshot.pendingManagedFocus.token == token
    }

    private func isDirectlyVisibleNiriWindow(
        _ window: NiriWindow,
        in workspaceId: WorkspaceDescriptor.ID,
        engine: NiriLayoutEngine
    ) -> Bool {
        !window.isHiddenInTabbedMode && !engine.isExcludedFromProjection(window.token, in: workspaceId)
    }

    private func visibleTiledFocusCandidate(
        _ candidate: WindowToken,
        in workspaceId: WorkspaceDescriptor.ID
    ) -> WindowToken? {
        if isPendingTiledFocus(candidate, in: workspaceId) {
            return candidate
        }
        guard activeLayoutKind(for: workspaceId) == .niri,
              let engine = niriEngine,
              let node = engine.findNode(for: candidate, in: workspaceId)
        else {
            return candidate
        }
        if isDirectlyVisibleNiriWindow(node, in: workspaceId, engine: engine) {
            return candidate
        }
        guard let visible = engine.visibleRestoredWindow(
            for: node,
            in: workspaceId,
            isExcluded: { self.eligibleFocusCandidate($0, in: workspaceId, mode: .tiling) == nil }
        ) else {
            return nil
        }
        return eligibleFocusCandidate(visible.token, in: workspaceId, mode: .tiling)
    }

    private func preferredVisibleNiriFocusToken(in workspaceId: WorkspaceDescriptor.ID) -> WindowToken? {
        guard activeLayoutKind(for: workspaceId) == .niri,
              let engine = niriEngine
        else {
            return nil
        }

        let selectedNodeId = niriViewportState(for: workspaceId).selectedNodeId
        if let selectedWindow = selectedNodeId.flatMap({ engine.findNode(by: $0, in: workspaceId) as? NiriWindow }),
           isDirectlyVisibleNiriWindow(selectedWindow, in: workspaceId, engine: engine),
           let token = eligibleFocusCandidate(selectedWindow.token, in: workspaceId, mode: .tiling)
        {
            return token
        }

        guard let visibleNodeId = engine.validateVisibleSelection(
                  selectedNodeId,
                  in: workspaceId,
                  isExcluded: { self.eligibleFocusCandidate($0, in: workspaceId, mode: .tiling) == nil }
              ),
              let window = engine.findNode(by: visibleNodeId, in: workspaceId) as? NiriWindow
        else {
            return nil
        }
        return eligibleFocusCandidate(window.token, in: workspaceId, mode: .tiling)
    }

    func resolveWorkspaceFocusToken(in workspaceId: WorkspaceDescriptor.ID) -> WindowToken? {
        if let mostRecent = focusSessionSnapshot.lastFocusedByWorkspace[workspaceId],
           let mode = windowMode(for: mostRecent),
           let remembered = eligibleFocusCandidate(mostRecent, in: workspaceId, mode: mode)
        {
            if mode == .floating {
                return remembered
            }
            if let visible = visibleTiledFocusCandidate(remembered, in: workspaceId) {
                return visible
            }
        }

        if let remembered = eligibleFocusCandidate(
               focusSessionSnapshot.lastTiledFocusedByWorkspace[workspaceId],
               in: workspaceId,
               mode: .tiling
           ),
           let visible = visibleTiledFocusCandidate(remembered, in: workspaceId)
        {
            return visible
        }
        if let preferredTiled = preferredVisibleTiledFocusToken(in: workspaceId) {
            return preferredTiled
        }
        return preferredFloatingFocusToken(in: workspaceId)
    }

    func preferredFloatingFocusToken(in workspaceId: WorkspaceDescriptor.ID) -> WindowToken? {
        if let rememberedFloating = eligibleFocusCandidate(
            focusSessionSnapshot.lastFloatingFocusedByWorkspace[workspaceId],
            in: workspaceId,
            mode: .floating
        ) {
            return rememberedFloating
        }
        if let confirmed = eligibleFocusCandidate(
            focusSessionSnapshot.selectedManagedToken,
            in: workspaceId,
            mode: .floating
        ) {
            return confirmed
        }
        return windowQueries.firstToken(in: workspaceId, mode: .floating) {
            isFocusResolutionEligible($0, in: workspaceId, mode: .floating)
        }
    }

    @discardableResult
    func resolveAndSetWorkspaceFocusToken(
        in workspaceId: WorkspaceDescriptor.ID,
        onMonitor _: Monitor.ID? = nil
    ) -> WindowToken? {
        if let token = resolveWorkspaceFocusToken(in: workspaceId) {
            _ = rememberFocus(token, in: workspaceId)
            return token
        }

        clearWorkspaceFocus(in: workspaceId)
        return nil
    }

    func clearWorkspaceFocus(in workspaceId: WorkspaceDescriptor.ID) {
        let focus = focusSessionSnapshot
        let clearsPending = focus.pendingManagedFocus != .empty
            && focus.pendingManagedFocus.workspaceId == workspaceId
        let clearsFocused = focus.selectedManagedToken.flatMap { entry(for: $0)?.workspaceId } == workspaceId
        if clearsPending || clearsFocused,
           applyFocusReconcileEvent(.workspaceFocusCleared(workspaceId: workspaceId, source: .workspaceManager))
        {
            notifySessionStateChanged()
        }
    }

    var suppressedFocusToken: WindowToken? {
        focusSessionSnapshot.suppressedFocusToken
    }

    var systemModalFocusToken: WindowToken? {
        focusSessionSnapshot.systemModalFocusToken
    }

    var renderableFocusToken: WindowToken? {
        nativeManagedFocusToken
    }

    func focusInvalidationWorkspaceId(for focus: FocusSessionSnapshot) -> WorkspaceDescriptor.ID? {
        focus.pendingManagedFocus.workspaceId
            ?? focus.selectedManagedToken.flatMap { windowQueries.entry(for: $0)?.workspaceId }
    }

    func noteFocusInvalidation(
        previousWorkspaceId: WorkspaceDescriptor.ID?,
        currentWorkspaceId: WorkspaceDescriptor.ID?,
        surfaceScope: SessionSurfaceInvalidationScope = .full
    ) {
        if let currentWorkspaceId {
            noteInvalidation(
                workspaceId: currentWorkspaceId,
                domains: .focus,
                surfaceScope: surfaceScope
            )
        }
        if let previousWorkspaceId, previousWorkspaceId != currentWorkspaceId {
            noteInvalidation(
                workspaceId: previousWorkspaceId,
                domains: .focus,
                surfaceScope: surfaceScope
            )
        }
        if previousWorkspaceId == nil, currentWorkspaceId == nil {
            noteInvalidation(workspaceId: nil, domains: .focus, surfaceScope: surfaceScope)
        }
    }
}
