// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation

struct CommandPaletteChromeTabActionRequest {
    let controller: WMController
    let tab: CommandPaletteBrowserTabItem
    let trigger: CommandPaletteSelectionTrigger
    let summonAnchor: CommandPaletteSummonAnchor?
    let emptyWorkspaceId: WorkspaceDescriptor.ID?
}

@MainActor
extension CommandPaletteActionExecutor {
    func performChromeTabSelection(_ request: CommandPaletteChromeTabActionRequest) {
        let controller = request.controller
        let environment = self.environment
        Task { @MainActor in
            do {
                let selection = try await environment.selectChromeTab(controller, request.tab.id)
                guard let handle = Self.resolveChromeWindowHandle(
                    for: selection.chromeWindowId,
                    fallbackToken: request.tab.windowToken,
                    in: controller
                ) else {
                    if request.trigger.joinsSideColumn {
                        environment.presentCommandFailure(
                            CommandPaletteController.summonJoinFeedback(
                                for: .staleTarget,
                                side: request.trigger.summonSide
                            )
                        )
                    }
                    return
                }
                Self.completeChromeTabWindowPlacement(
                    handle: handle,
                    request: request,
                    environment: environment
                )
            } catch {
                environment.presentCommandFailure(error.localizedDescription)
            }
        }
    }

    private static func resolveChromeWindowHandle(
        for chromeWindowId: String,
        fallbackToken: WindowToken?,
        in controller: WMController
    ) -> WindowHandle? {
        if let associatedToken = controller.chromeTabRegistry.associatedWindowToken(for: chromeWindowId),
           let handle = controller.workspaceManager.handle(for: associatedToken)
        {
            return handle
        }
        if let fallbackToken,
           let handle = controller.workspaceManager.handle(for: fallbackToken)
        {
            controller.chromeTabRegistry.recordAssociation(token: fallbackToken, chromeWindowId: chromeWindowId)
            return handle
        }
        if let focusedToken = controller.workspaceManager.nativeManagedFocusToken,
           controller.appInfoCache.bundleId(for: focusedToken.pid) == ChromeAppleScriptBridge.googleChromeBundleId,
           let handle = controller.workspaceManager.handle(for: focusedToken)
        {
            controller.chromeTabRegistry.recordAssociation(token: focusedToken, chromeWindowId: chromeWindowId)
            return handle
        }
        return nil
    }

    private static func completeChromeTabWindowPlacement(
        handle: WindowHandle,
        request: CommandPaletteChromeTabActionRequest,
        environment: CommandPaletteEnvironment
    ) {
        let controller = request.controller
        guard let side = request.trigger.summonSide else {
            environment.navigateToWindow(controller, handle)
            return
        }
        if request.trigger.joinsSideColumn {
            completeChromeTabSummonJoin(
                handle: handle,
                side: side,
                request: request,
                environment: environment
            )
            return
        }
        if let workspaceId = request.emptyWorkspaceId {
            if !environment.moveWindowToWorkspace(controller, handle, workspaceId) {
                environment.navigateToWindow(controller, handle)
            }
            return
        }
        if let summonAnchor = request.summonAnchor,
           controller.workspaceManager.entry(for: summonAnchor.token) != nil
        {
            if side == .left {
                environment.summonWindowLeft(controller, handle, summonAnchor.token, summonAnchor.workspaceId)
            } else {
                environment.summonWindowRight(controller, handle, summonAnchor.token, summonAnchor.workspaceId)
            }
            return
        }
        environment.navigateToWindow(controller, handle)
    }

    private static func completeChromeTabSummonJoin(
        handle: WindowHandle,
        side: WindowSummonSide,
        request: CommandPaletteChromeTabActionRequest,
        environment: CommandPaletteEnvironment
    ) {
        let controller = request.controller
        if let workspaceId = request.emptyWorkspaceId {
            if !environment.moveWindowToWorkspace(controller, handle, workspaceId) {
                environment.presentCommandFailure(
                    CommandPaletteController.summonJoinFeedback(for: .moveFailed, side: side)
                )
            }
            return
        }
        guard let summonAnchor = request.summonAnchor,
              controller.workspaceManager.entry(for: summonAnchor.token) != nil
        else {
            environment.presentCommandFailure(
                CommandPaletteController.summonJoinFeedback(for: .noAnchor, side: side)
            )
            return
        }
        let outcome = side == .left
            ? environment.summonJoinWindowLeftOutcome(controller, handle, summonAnchor)
            : environment.summonJoinWindowRightOutcome(controller, handle, summonAnchor)
        if outcome != .summoned && outcome != .movedToWorkspace {
            environment.presentCommandFailure(
                CommandPaletteController.summonJoinFeedback(for: outcome, side: side)
            )
        }
    }
}
