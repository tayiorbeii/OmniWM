// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation

struct SummonWindowOptions: Sendable {
    var focusOrigin: ManagedFocusOrigin = .keyboardOrProgrammatic
    var commitsFocus: Bool = true
    var recordsLayoutHistory: Bool = true
    var reconcilesTargetViewport: Bool = true
}

enum WindowSummonSide: Equatable, Sendable {
    case left
    case right
}

extension WindowActionHandler {
    @discardableResult
    func summonWindowRight(handle: WindowHandle) -> Bool {
        summonWindow(handle: handle, side: .right)
    }

    @discardableResult
    func summonWindow(handle: WindowHandle, side: WindowSummonSide) -> Bool {
        guard let controller,
              let currentWorkspace = controller.activeWorkspace(),
              let focusedToken = controller.workspaceManager.selectedManagedToken,
              let focusedEntry = controller.workspaceManager.entry(for: focusedToken),
              focusedEntry.workspaceId == currentWorkspace.id
        else {
            return false
        }

        return summonWindow(
            handle: handle,
            side: side,
            anchorToken: focusedToken,
            anchorWorkspaceId: currentWorkspace.id
        )
    }

    @discardableResult
    func summonWindowRight(
        handle: WindowHandle,
        anchorToken: WindowToken,
        anchorWorkspaceId: WorkspaceDescriptor.ID,
        focusOrigin: ManagedFocusOrigin = .keyboardOrProgrammatic,
        commitsFocus: Bool = true
    ) -> Bool {
        summonWindow(
            handle: handle,
            side: .right,
            anchorToken: anchorToken,
            anchorWorkspaceId: anchorWorkspaceId,
            focusOrigin: focusOrigin,
            commitsFocus: commitsFocus
        )
    }

    @discardableResult
    func summonWindow(
        handle: WindowHandle,
        side: WindowSummonSide,
        anchorToken: WindowToken,
        anchorWorkspaceId: WorkspaceDescriptor.ID,
        focusOrigin: ManagedFocusOrigin = .keyboardOrProgrammatic,
        commitsFocus: Bool = true
    ) -> Bool {
        summonWindow(
            handle: handle,
            side: side,
            anchorToken: anchorToken,
            anchorWorkspaceId: anchorWorkspaceId,
            options: SummonWindowOptions(focusOrigin: focusOrigin, commitsFocus: commitsFocus)
        )
    }

    @discardableResult
    func summonWindow(
        handle: WindowHandle,
        side: WindowSummonSide,
        anchorToken: WindowToken,
        anchorWorkspaceId: WorkspaceDescriptor.ID,
        options: SummonWindowOptions
    ) -> Bool {
        guard let controller,
              let anchorEntry = controller.workspaceManager.entry(for: anchorToken),
              anchorEntry.workspaceId == anchorWorkspaceId,
              !controller.workspaceManager.isWindowSuppressedByMacOS(anchorEntry.token),
              let targetEntry = controller.workspaceManager.entry(for: handle),
              targetEntry.mode == .tiling,
              !controller.workspaceManager.isWindowSuppressedByMacOS(targetEntry.token)
        else {
            return false
        }

        let token = handle.id
        guard token != anchorToken else { return false }

        let targetWorkspaceId = anchorWorkspaceId
        let request = SummonPlacementRequest(
            token: token,
            side: side,
            sourceWorkspaceId: targetEntry.workspaceId,
            targetWorkspaceId: targetWorkspaceId,
            focusedToken: anchorToken,
            focusOrigin: options.commitsFocus ? options.focusOrigin : nil,
            recordsLayoutHistory: options.recordsLayoutHistory,
            reconcilesTargetViewport: options.reconcilesTargetViewport
        )
        switch layoutType(for: targetWorkspaceId) {
        case .dwindle:
            return summonWindowInDwindle(request)
        case .niri,
             .defaultLayout:
            return summonWindowInNiri(request)
        }
    }

    private struct SummonPlacementRequest {
        let token: WindowToken
        let side: WindowSummonSide
        let sourceWorkspaceId: WorkspaceDescriptor.ID
        let targetWorkspaceId: WorkspaceDescriptor.ID
        let focusedToken: WindowToken
        let focusOrigin: ManagedFocusOrigin?
        let recordsLayoutHistory: Bool
        let reconcilesTargetViewport: Bool
    }

    @discardableResult
    private func summonWindowInNiri(_ request: SummonPlacementRequest) -> Bool {
        let sideOffset = request.side == .left ? 0 : 1
        guard let controller,
              let handle = controller.workspaceManager.handle(for: request.token),
              let engine = controller.niriEngine,
              let focusedNode = engine.findNode(for: request.focusedToken, in: request.targetWorkspaceId),
              let focusedColumn = engine.findColumn(containing: focusedNode, in: request.targetWorkspaceId),
              let focusedColumnIndex = engine.columnIndex(of: focusedColumn, in: request.targetWorkspaceId)
        else {
            return false
        }

        let sourceLayoutType = layoutType(for: request.sourceWorkspaceId)

        if request.sourceWorkspaceId == request.targetWorkspaceId {
            guard controller.niriLayoutHandler.insertWindowInNewColumn(
                handle: handle, insertIndex: focusedColumnIndex + sideOffset, in: request.targetWorkspaceId
            ) else {
                return false
            }
            finishNiriSummon(request, rememberedFocusToken: nil)
            return true
        }

        guard let focusedSlot = engine.projectedSlot(
                  of: focusedColumn, in: request.targetWorkspaceId,
                  membership: engine.projectionMembership(in: request.targetWorkspaceId)
              ),
              controller.workspaceNavigationHandler.moveWindow(
                  handle: handle, toWorkspaceId: request.targetWorkspaceId,
                  placement: .position(focusedSlot.index + sideOffset),
                  focusUpdate: request.focusOrigin == nil ? .sourceOnly : .all,
                  recordsLayoutHistory: request.recordsLayoutHistory,
                  reconcilesTargetViewport: request.reconcilesTargetViewport
              ).didMutate
        else {
            return false
        }

        finishNiriSummon(request, rememberedFocusToken: sourceLayoutType == .dwindle ? request.focusedToken : nil)
        return true
    }

    private func finishNiriSummon(
        _ request: SummonPlacementRequest,
        rememberedFocusToken: WindowToken?
    ) {
        guard let focusOrigin = request.focusOrigin else {
            requestSummonRelayout(in: request.targetWorkspaceId, scrollsNiri: true)
            return
        }
        commitSummonedWindowFocus(
            request.token,
            in: request.targetWorkspaceId,
            origin: focusOrigin,
            rememberedFocusToken: rememberedFocusToken,
            scrollsNiri: true
        )
    }

    @discardableResult
    private func summonWindowInDwindle(_ request: SummonPlacementRequest) -> Bool {
        guard let controller,
              let engine = controller.dwindleEngine,
              let focusedNode = engine.findNode(for: request.focusedToken, in: request.targetWorkspaceId),
              focusedNode.isLeaf
        else {
            return false
        }

        if request.sourceWorkspaceId == request.targetWorkspaceId {
            guard controller.workspaceManager.withEngineMutationScope(label: "summon_window", {
                engine.summonWindow(
                    request.token,
                    beside: request.focusedToken,
                    side: request.side,
                    in: request.targetWorkspaceId
                )
            }) else {
                return false
            }
            controller.workspaceManager.recordLayoutOperation(
                .windowInserted(token: request.token),
                in: request.targetWorkspaceId
            )
            guard let focusOrigin = request.focusOrigin else {
                requestSummonRelayout(in: request.targetWorkspaceId)
                return true
            }
            commitSummonedWindowFocus(request.token, in: request.targetWorkspaceId, origin: focusOrigin)
            return true
        }

        _ = controller.dwindleLayoutHandler.activateWindow(
            request.focusedToken,
            in: request.targetWorkspaceId,
            layoutRefresh: false,
            focusAfterLayout: false
        )
        controller.workspaceManager.withEngineMutationScope {
            engine.setPreselection(request.side == .left ? .left : .right, in: request.targetWorkspaceId)
        }

        guard controller.workspaceNavigationHandler.moveWindow(
            handle: WindowHandle(id: request.token),
            toWorkspaceId: request.targetWorkspaceId
        ).didMutate else {
            return false
        }

        guard let focusOrigin = request.focusOrigin else {
            requestSummonRelayout(in: request.targetWorkspaceId)
            return true
        }
        commitCrossWorkspaceDwindleSummonFocus(
            request.token,
            in: request.targetWorkspaceId,
            origin: focusOrigin
        )
        return true
    }

    private func commitSummonedWindowFocus(
        _ token: WindowToken,
        in workspaceId: WorkspaceDescriptor.ID,
        origin focusOrigin: ManagedFocusOrigin,
        rememberedFocusToken: WindowToken? = nil,
        scrollsNiri startNiriScrollAnimation: Bool = false
    ) {
        guard let controller else { return }

        _ = controller.workspaceManager.applySessionPatch(
            .init(
                workspaceId: workspaceId,
                viewportState: nil,
                rememberedFocusToken: rememberedFocusToken ?? token,
                plannedSeq: controller.workspaceManager.worldSeq
            )
        )
        controller.layoutRefreshController.requestLayoutCommandRelayout(
            affectedWorkspaceIds: [workspaceId]
        ) { [weak controller] in
            controller?.focusWindow(token, origin: focusOrigin)
        }
        if startNiriScrollAnimation {
            controller.layoutRefreshController.startScrollAnimation(for: workspaceId)
        }
    }

    private func requestSummonRelayout(in workspaceId: WorkspaceDescriptor.ID, scrollsNiri: Bool = false) {
        guard let controller else { return }
        controller.layoutRefreshController.requestLayoutCommandRelayout(affectedWorkspaceIds: [workspaceId])
        if scrollsNiri {
            controller.layoutRefreshController.startScrollAnimation(for: workspaceId)
        }
    }

    private func commitCrossWorkspaceDwindleSummonFocus(
        _ token: WindowToken,
        in workspaceId: WorkspaceDescriptor.ID,
        origin focusOrigin: ManagedFocusOrigin
    ) {
        guard let controller else { return }

        _ = controller.workspaceManager.applySessionPatch(
            .init(
                workspaceId: workspaceId,
                viewportState: nil,
                rememberedFocusToken: token,
                plannedSeq: controller.workspaceManager.worldSeq
            )
        )

        let newestFocusIntentId = controller.intentLedger.newestFocusIntentId()
        controller.layoutRefreshController.requestLayoutCommandRelayout(
            affectedWorkspaceIds: [workspaceId],
            postLayout: { [weak controller] in
                guard let controller,
                      controller.intentLedger.newestFocusIntentId() == newestFocusIntentId
                else {
                    return
                }
                _ = controller.dwindleLayoutHandler.activateWindow(
                    token,
                    in: workspaceId,
                    layoutRefresh: false,
                    focusAfterLayout: false
                )
                controller.focusWindow(token, origin: focusOrigin)
            },
            postLayoutDomains: .layoutCommit
        )
    }

    private func layoutType(for workspaceId: WorkspaceDescriptor.ID) -> LayoutType {
        guard let controller,
              let workspaceName = controller.workspaceManager.descriptor(for: workspaceId)?.name
        else {
            return .defaultLayout
        }
        return controller.settings.workspaces.layoutType(for: workspaceName)
    }
}
