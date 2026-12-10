// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
import Foundation

extension WMController {
    // MARK: - Toggle

    // "Toggle Pinned Window": a floating focus toggles its float pin; a tiled Niri focus pins its
    // column with the focused window as traveler, or unpins that column when it is the pinned one.
    func togglePinnedWindow() -> ExternalCommandResult {
        guard let token = focusedManagedTokenForCommand(),
              let entry = workspaceManager.entry(for: token)
        else { return .notFound }
        switch entry.mode {
        case .floating:
            toggleFloatingPin(token)
            return .executed
        case .tiling:
            return toggleTiledPin(token, in: entry.workspaceId)
        }
    }

    // Returns whether `token` is pinned afterwards.
    @discardableResult
    func toggleFloatingPin(_ token: WindowToken) -> Bool {
        if pinnedFloats.remove(token) { return false }
        guard workspaceManager.entry(for: token)?.mode == .floating else { return false }
        pinnedFloats.insert(token)
        return true
    }

    private func toggleTiledPin(_ token: WindowToken, in workspaceId: WorkspaceDescriptor.ID) -> ExternalCommandResult {
        guard workspaceManager.activeLayoutKind(for: workspaceId) == .niri, let engine = niriEngine else {
            return .ignoredLayoutMismatch
        }
        guard let node = engine.findNode(for: token, in: workspaceId),
              let column = engine.column(of: node),
              let handle = workspaceManager.handle(for: token)
        else { return .notFound }
        if engine.pinnedCanvasIntent(in: workspaceId)?.primaryColumnId == column.id {
            niriLayoutHandler.unpinCanvas()
        } else {
            niriLayoutHandler.commitNormalStructuralMutation(niriLayoutHandler.pinColumn(containing: handle))
        }
        return .executed
    }

    // MARK: - Lifecycle

    // A pinned float that becomes tiled hands its pin to the tiled lane: on a Niri workspace the
    // next layout pass that inserts it pins its column with it as traveler.
    func notePinnedWindowModeChange(_ token: WindowToken, to mode: TrackedWindowMode) {
        switch mode {
        case .floating:
            pinnedFloats.finishTiledHandoff(token)
        case .tiling:
            guard pinnedFloats.remove(token),
                  let workspaceId = workspaceManager.workspace(for: token),
                  workspaceManager.activeLayoutKind(for: workspaceId) == .niri
            else { return }
            pinnedFloats.queueTiledHandoff(token)
        }
    }

    func forgetPinnedWindow(_ token: WindowToken) {
        pinnedFloats.forget(token)
    }

    // MARK: - Follow

    // Moves each pinned float on an inactive workspace to the active workspace on its monitor, as
    // the revealed scratchpad does. Runs in effect application before inactive workspaces are
    // hidden, so the float keeps its frame and is never parked.
    func rehomePinnedFloats(activeWorkspaceIds: Set<WorkspaceDescriptor.ID>) {
        guard !pinnedFloats.isEmpty, settings.workspaces.floatingPinnedFollowsWorkspaces else { return }
        let manager = workspaceManager
        for token in pinnedFloats.tokens {
            guard let entry = manager.entry(for: token), entry.mode == .floating else {
                pinnedFloats.forget(token)
                continue
            }
            guard !activeWorkspaceIds.contains(entry.workspaceId),
                  !manager.isWindowSuppressedByMacOS(token),
                  !manager.isScratchpadToken(token),
                  manager.hiddenState(for: token)?.isScratchpad != true,
                  let monitor = manager.monitor(for: entry.workspaceId),
                  let target = manager.activeWorkspaceOrFirst(on: monitor.id)?.id,
                  target != entry.workspaceId,
                  activeWorkspaceIds.contains(target)
            else { continue }
            reassignManagedWindow(token, to: target)
        }
    }

    // MARK: - Keep raised

    // Coalesces activations and focus confirmations into one AX raise pass on the next run-loop
    // turn. `pid` is the app that just became active; its own pinned floats are left alone.
    func schedulePinnedFloatRaise(excludingPid pid: pid_t?) {
        guard !pinnedFloats.isEmpty, settings.workspaces.floatingPinnedKeepRaised,
              pinnedFloats.noteRaiseRequest(excludingPid: pid)
        else { return }
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                self?.flushPinnedFloatRaise()
            }
        }
    }

    // Raises pinned floats on visible workspaces with kAXRaiseAction only: no app activation and
    // no focus change. With SIP on this cannot lift a window above the active app's own windows.
    func flushPinnedFloatRaise() {
        guard let excludedPid = pinnedFloats.takeScheduledRaise(),
              !pinnedFloats.isEmpty, settings.workspaces.floatingPinnedKeepRaised
        else { return }
        let visibleWorkspaceIds = workspaceManager.visibleWorkspaceIds()
        for token in pinnedFloats.tokens where token.pid != excludedPid {
            guard let entry = workspaceManager.entry(for: token),
                  visibleWorkspaceIds.contains(entry.workspaceId),
                  workspaceManager.isFloatingWindowDisplayable(entry),
                  workspaceManager.hiddenState(for: token) == nil,
                  let axRef = entry.axRef
            else { continue }
            windowFocusOperations.raiseWindow(axRef.element)
        }
    }

    // A tile that a visible pinned float overlaps is focused without being raised, whatever the
    // current stacking order, so OmniWM's own focus never buries the pin.
    func pinnedFloatOverlapsTile(_ entry: borrowing WindowState) -> Bool {
        guard !pinnedFloats.isEmpty, settings.workspaces.floatingPinnedKeepRaised,
              let tileFrame = preferredKeyboardFocusFrame(for: entry.token)
        else { return false }
        let visibleWorkspaceIds = workspaceManager.visibleWorkspaceIds()
        for token in pinnedFloats.tokens where token != entry.token {
            guard let pinned = workspaceManager.entry(for: token),
                  visibleWorkspaceIds.contains(pinned.workspaceId),
                  workspaceManager.isFloatingWindowDisplayable(pinned),
                  let frame = workspaceManager.floatingState(for: token)?.lastFrame
            else { continue }
            let overlap = tileFrame.intersection(frame)
            if !overlap.isNull, overlap.width > 4, overlap.height > 4 { return true }
        }
        return false
    }
}

extension NiriLayoutHandler {
    // Pins the column of each former pinned float that this pass just inserted, with it as traveler.
    func applyPinnedFloatHandoffs(pass: borrowing NiriLayoutPass, state: inout ViewportState) {
        guard let pinnedFloats = controller?.pinnedFloats, !pinnedFloats.pendingTiledHandoffs.isEmpty else { return }
        for token in pinnedFloats.pendingTiledHandoffs {
            guard let node = pass.engine.findNode(for: token, in: pass.wsId),
                  let column = pass.engine.column(of: node)
            else { continue }
            pinnedFloats.finishTiledHandoff(token)
            _ = pass.engine.pinColumn(column, context: pass.interactionContext, state: &state, traveler: token)
        }
    }
}
