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
                let activateInAppleScript = !Self.hasKnownChromeWindowHandle(for: request)
                var selection = try await environment.performSelectChromeTab(
                    controller,
                    tabId: request.tab.id,
                    activateWindow: activateInAppleScript
                )
                var handle = Self.resolveChromeWindowHandle(
                    for: selection.chromeWindowId,
                    request: request
                )
                if handle == nil, !activateInAppleScript, !request.trigger.joinsSideColumn {
                    selection = try await environment.performSelectChromeTab(
                        controller,
                        tabId: request.tab.id,
                        activateWindow: true
                    )
                    handle = Self.resolveChromeWindowHandle(
                        for: selection.chromeWindowId,
                        request: request
                    )
                }
                guard let handle else {
                    if request.trigger.joinsSideColumn {
                        environment.presentCommandFailure(
                            CommandPaletteController.asyncSummonJoinFailureFeedback(for: .staleTarget)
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

    private static func hasKnownChromeWindowHandle(for request: CommandPaletteChromeTabActionRequest) -> Bool {
        let controller = request.controller
        if let associatedToken = controller.chromeTabRegistry.associatedWindowToken(for: request.tab.chromeWindowId),
           controller.workspaceManager.handle(for: associatedToken) != nil
        {
            return true
        }
        if let fallbackToken = request.tab.windowToken,
           controller.workspaceManager.handle(for: fallbackToken) != nil
        {
            let existingAssociation = controller.chromeTabRegistry.associatedChromeWindowId(for: fallbackToken)
            return existingAssociation == nil || existingAssociation == request.tab.chromeWindowId
        }
        return false
    }

    private static func resolveChromeWindowHandle(
        for chromeWindowId: String,
        request: CommandPaletteChromeTabActionRequest
    ) -> WindowHandle? {
        let controller = request.controller
        if let associatedToken = controller.chromeTabRegistry.associatedWindowToken(for: chromeWindowId),
           let handle = controller.workspaceManager.handle(for: associatedToken)
        {
            return handle
        }
        if let fallbackToken = request.tab.windowToken,
           chromeWindowId == request.tab.chromeWindowId,
           let handle = controller.workspaceManager.handle(for: fallbackToken)
        {
            let existingAssociation = controller.chromeTabRegistry.associatedChromeWindowId(for: fallbackToken)
            if existingAssociation == nil || existingAssociation == chromeWindowId {
                controller.chromeTabRegistry.recordAssociation(token: fallbackToken, chromeWindowId: chromeWindowId)
                return handle
            }
        }
        guard !request.trigger.joinsSideColumn else { return nil }
        if let focusedToken = controller.workspaceManager.nativeManagedFocusToken,
           controller.appInfoCache.bundleId(for: focusedToken.pid) == ChromeAppleScriptBridge.googleChromeBundleId,
           let handle = controller.workspaceManager.handle(for: focusedToken)
        {
            let existingAssociation = controller.chromeTabRegistry.associatedChromeWindowId(for: focusedToken)
            if existingAssociation == nil || existingAssociation == chromeWindowId {
                controller.chromeTabRegistry.recordAssociation(token: focusedToken, chromeWindowId: chromeWindowId)
                return handle
            }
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
        guard controller.isSummonJoinTargetEligible(handle.id, expectedHandle: handle) else {
            let outcome: WindowSummonRightOutcome = controller.workspaceManager.isAppHidden(pid: handle.id.pid)
                ? .hiddenTarget
                : .actionFailed
            environment.presentCommandFailure(
                CommandPaletteController.asyncSummonJoinFailureFeedback(for: outcome)
            )
            return
        }
        if let workspaceId = request.emptyWorkspaceId {
            guard controller.workspaceManager.activeLayoutKind(for: workspaceId) == .niri else {
                environment.presentCommandFailure(
                    CommandPaletteController.asyncSummonJoinFailureFeedback(for: .unsupportedLayout)
                )
                return
            }
            if !environment.moveWindowToWorkspace(controller, handle, workspaceId) {
                environment.presentCommandFailure(
                    CommandPaletteController.asyncSummonJoinFailureFeedback(for: .moveFailed)
                )
            }
            return
        }
        guard let summonAnchor = request.summonAnchor,
              controller.isSummonJoinAnchorEligible(summonAnchor.token, in: summonAnchor.workspaceId)
        else {
            environment.presentCommandFailure(
                CommandPaletteController.asyncSummonJoinFailureFeedback(for: .noAnchor)
            )
            return
        }
        let outcome = side == .left
            ? environment.summonJoinWindowLeftOutcome(controller, handle, summonAnchor)
            : environment.summonJoinWindowRightOutcome(controller, handle, summonAnchor)
        if outcome != .summoned && outcome != .movedToWorkspace {
            environment.presentCommandFailure(
                CommandPaletteController.asyncSummonJoinFailureFeedback(for: outcome)
            )
        }
    }
}

extension CommandPaletteEnvironment {
    @MainActor
    func performSelectChromeTab(
        _ controller: WMController,
        tabId: String,
        activateWindow: Bool
    ) async throws -> ChromeTabSelectionResult {
        if let selectChromeTabWithActivation {
            return try await selectChromeTabWithActivation(controller, tabId, activateWindow)
        }
        if let selectChromeTab {
            return try await selectChromeTab(controller, tabId)
        }
        return try await controller.chromeTabRegistry.selectTab(tabId: tabId, activateWindow: activateWindow)
    }
}
