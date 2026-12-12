// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation

@MainActor
enum WindowQuickActionPrompt {
    static func chooseApp(
        title: String,
        message: String,
        choices: [WindowQuickActionAppChoice]
    ) -> WindowQuickActionAppChoice? {
        guard !choices.isEmpty else { return nil }
        let picker = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
        for choice in choices {
            let suffix = choice.windowCount == 1 ? "1 window" : "\(choice.windowCount) windows"
            picker.addItem(withTitle: "\(choice.displayName) (\(suffix))")
        }
        picker.setAccessibilityLabel(title)

        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.accessoryView = picker
        alert.addButton(withTitle: "Choose")
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        alert.window.initialFirstResponder = picker

        guard CommandPaletteMarkModal.run(alert) == .alertFirstButtonReturn else { return nil }
        let index = picker.indexOfSelectedItem
        guard choices.indices.contains(index) else { return nil }
        return choices[index]
    }

    static func chooseWindow(
        side: WindowSummonSide,
        choices: [WindowQuickActionWindowChoice]
    ) -> WindowQuickActionWindowChoice? {
        guard !choices.isEmpty else { return nil }
        let sideTitle = side == .left ? "Left" : "Right"
        let title = "Summon & Join Window to \(sideTitle) Column"
        let picker = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 340, height: 24))
        for choice in choices {
            picker.addItem(withTitle: "\(choice.appName) — \(choice.title) [\(choice.workspaceName)]")
        }
        picker.setAccessibilityLabel(title)

        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText =
            "Choose a tiled window to summon and join into a full-height column on the \(sideTitle.lowercased())."
        alert.accessoryView = picker
        alert.addButton(withTitle: "Summon & Join")
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        alert.window.initialFirstResponder = picker

        guard CommandPaletteMarkModal.run(alert) == .alertFirstButtonReturn else { return nil }
        let index = picker.indexOfSelectedItem
        guard choices.indices.contains(index) else { return nil }
        return choices[index]
    }
}

extension CommandHandler {
    func quickAction(_ action: WindowQuickAction, controller: WMController) -> ExternalCommandResult {
        performWindowQuickAction(action, source: .shortcut, controller: controller)
    }

    func performWindowQuickAction(
        _ action: WindowQuickAction,
        source _: Source,
        controller: WMController
    ) -> ExternalCommandResult {
        switch action {
        case .gatherFinderWindows:
            return controller.gatherFinderWindows()
        case .gatherFocusedAppWindows:
            return controller.gatherFocusedAppWindows()
        case .gatherAppWindows:
            guard let destination = controller.niriLayoutHandler.gatherDestination() else { return .notFound }
            guard controller.workspaceManager.activeLayoutKind(for: destination.workspaceId) == .niri else {
                return .ignoredLayoutMismatch
            }
            let choices = controller.gatherableAppChoices()
            guard !choices.isEmpty else { return .notFound }
            guard let choice = chooseAppForWindowQuickAction(
                "Gather Windows of App",
                "Choose an application whose tiled Niri windows will be gathered into the active workspace.",
                choices
            ) else {
                return .noChange
            }
            return controller.gatherAppWindows(bundleId: choice.bundleId, pid: choice.pid)
        case .toggleAccordionAll:
            return toggleAccordionAll()
        case .closeFocusedAppWindows:
            return controller.closeAllFocusedAppWindows(closeHandle: closeWindowForQuickAction)
        case .closeAppWindows:
            let choices = controller.closableAppChoices()
            guard !choices.isEmpty else { return .notFound }
            guard let choice = chooseAppForWindowQuickAction(
                "Close All Windows of App",
                "Choose an application whose managed windows will be closed.",
                choices
            ) else {
                return .noChange
            }
            return controller.closeAllAppWindows(
                bundleId: choice.bundleId,
                pid: choice.pid,
                closeHandle: closeWindowForQuickAction
            )
        case .summonJoinLeft:
            return performSummonJoinChoice(side: .left, controller: controller)
        case .summonJoinRight:
            return performSummonJoinChoice(side: .right, controller: controller)
        }
    }

    private func performSummonJoinChoice(
        side: WindowSummonSide,
        controller: WMController
    ) -> ExternalCommandResult {
        guard let workspace = controller.activeWorkspace(),
              let anchorToken = controller.workspaceManager.selectedManagedToken,
              let anchorEntry = controller.workspaceManager.entry(for: anchorToken),
              anchorEntry.workspaceId == workspace.id,
              controller.workspaceManager.handle(for: anchorToken) != nil,
              !controller.workspaceManager.isAppHidden(pid: anchorEntry.pid)
        else {
            return .notFound
        }
        guard controller.workspaceManager.activeLayoutKind(for: workspace.id) == .niri else {
            return .ignoredLayoutMismatch
        }
        let choices = controller.summonJoinWindowChoices(anchorToken: anchorToken)
        guard !choices.isEmpty else { return .notFound }
        guard let choice = chooseWindowForSummonJoin(side, choices) else {
            return .noChange
        }
        guard let handle = controller.workspaceManager.handle(for: choice.token) else {
            return .notFound
        }
        switch controller.windowActionHandler.summonAndJoinSideColumnOutcome(
            handle: handle,
            side: side,
            anchorToken: anchorToken,
            anchorWorkspaceId: workspace.id
        ) {
        case .summoned,
             .movedToWorkspace:
            return .executed
        case .unsupportedLayout:
            return .ignoredLayoutMismatch
        case .staleTarget,
             .noAnchor:
            return .notFound
        case .moveFailed,
             .selfSummon,
             .hiddenTarget,
             .actionFailed:
            return .windowActionFailed
        }
    }
}
