// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import ApplicationServices
import Foundation

extension WMController {
    func toggleFocusedWindowPinned() -> ExternalCommandResult {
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
              let column = engine.column(of: node)
        else { return .notFound }
        if engine.pinnedCanvasIntent(in: workspaceId)?.primaryColumnId == column.id {
            niriLayoutHandler.unpinCanvas()
        } else {
            niriLayoutHandler.pinFocusedColumn()
        }
        return .executed
    }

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

    func rehomePinnedFloats(_ departures: [StickyPinDeparture]) {
        let manager = workspaceManager
        for token in pinnedFloats.tokens {
            guard let entry = manager.entry(for: token), entry.mode == .floating else {
                pinnedFloats.forget(token)
                continue
            }
            guard let departure = departures.first(where: { $0.sourceWorkspaceId == entry.workspaceId }),
                  !manager.isWindowSuppressedByMacOS(token),
                  !manager.isScratchpadToken(token),
                  manager.hiddenState(for: token)?.isScratchpad != true
            else { continue }
            reassignManagedWindow(token, to: departure.targetWorkspaceId)
        }
    }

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

    func flushPinnedFloatRaise() {
        guard let excludedPid = pinnedFloats.takeScheduledRaise(),
              !pinnedFloats.isEmpty, settings.workspaces.floatingPinnedKeepRaised
        else { return }
        let visibleWorkspaceIds = workspaceManager.visibleWorkspaceIds()
        var elements: [AXUIElement] = []
        for token in pinnedFloats.tokens where token.pid != excludedPid {
            guard let entry = workspaceManager.entry(for: token),
                  visibleWorkspaceIds.contains(entry.workspaceId),
                  workspaceManager.isFloatingWindowDisplayable(entry),
                  workspaceManager.hiddenState(for: token) == nil,
                  let axRef = entry.axRef
            else { continue }
            elements.append(axRef.element)
        }
        guard !elements.isEmpty else { return }
        windowActionHandler.raisePinnedFloatingWindows(elements)
    }
}
