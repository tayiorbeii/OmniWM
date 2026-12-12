// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation

@MainActor
enum WindowQuickActionPrompt {
    static func makeAppPicker(
        title: String,
        choices: [WindowQuickActionAppChoice]
    ) -> NSPopUpButton {
        makePicker(
            frame: NSRect(x: 0, y: 0, width: 320, height: 24),
            title: title,
            labels: disambiguatedAppLabels(for: choices)
        )
    }

    static func makeWindowPicker(
        title: String,
        choices: [WindowQuickActionWindowChoice]
    ) -> NSPopUpButton {
        makePicker(
            frame: NSRect(x: 0, y: 0, width: 340, height: 24),
            title: title,
            labels: disambiguatedWindowLabels(for: choices)
        )
    }

    static func selectedChoice<Choice>(
        from picker: NSPopUpButton,
        in choices: [Choice]
    ) -> Choice? {
        guard let index = (picker.selectedItem?.representedObject as? NSNumber)?.intValue,
              choices.indices.contains(index)
        else {
            return nil
        }
        return choices[index]
    }

    static func chooseApp(
        title: String,
        message: String,
        choices: [WindowQuickActionAppChoice]
    ) -> WindowQuickActionAppChoice? {
        guard !choices.isEmpty else { return nil }
        let picker = makeAppPicker(title: title, choices: choices)
        let alert = makeAlert(
            title: title,
            message: message,
            confirmTitle: "Choose",
            picker: picker
        )
        guard CommandPaletteMarkModal.run(alert) == .alertFirstButtonReturn else { return nil }
        return selectedChoice(from: picker, in: choices)
    }

    static func chooseWindow(
        side: WindowSummonSide,
        choices: [WindowQuickActionWindowChoice]
    ) -> WindowQuickActionWindowChoice? {
        guard !choices.isEmpty else { return nil }
        let sideTitle = side == .left ? "Left" : "Right"
        let title = "Summon & Join Window to \(sideTitle) Column"
        let picker = makeWindowPicker(title: title, choices: choices)
        let alert = makeAlert(
            title: title,
            message: "Choose a tiled window to summon and join into a full-height column on the \(sideTitle.lowercased()).",
            confirmTitle: "Summon & Join",
            picker: picker
        )
        guard CommandPaletteMarkModal.run(alert) == .alertFirstButtonReturn else { return nil }
        return selectedChoice(from: picker, in: choices)
    }

    private static func makePicker(
        frame: NSRect,
        title: String,
        labels: [String]
    ) -> NSPopUpButton {
        let picker = NSPopUpButton(frame: frame)
        for (index, label) in labels.enumerated() {
            let item = NSMenuItem(title: label, action: nil, keyEquivalent: "")
            item.representedObject = NSNumber(value: index)
            picker.menu?.addItem(item)
        }
        if picker.numberOfItems > 0 {
            picker.selectItem(at: 0)
        }
        picker.setAccessibilityLabel(title)
        return picker
    }

    private static func makeAlert(
        title: String,
        message: String,
        confirmTitle: String,
        picker: NSPopUpButton
    ) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.accessoryView = picker
        alert.addButton(withTitle: confirmTitle)
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        alert.window.initialFirstResponder = picker
        return alert
    }

    private static func disambiguatedAppLabels(for choices: [WindowQuickActionAppChoice]) -> [String] {
        let baseLabels = choices.map { choice in
            let suffix = choice.windowCount == 1 ? "1 window" : "\(choice.windowCount) windows"
            return "\(choice.displayName) (\(suffix))"
        }
        let baseCounts = Dictionary(baseLabels.map { ($0, 1) }, uniquingKeysWith: +)
        let pass1 = zip(choices, baseLabels).map { choice, base in
            guard baseCounts[base, default: 0] > 1 else { return base }
            if let hostedAppId = choice.hostedAppId {
                return "\(base) — \(hostedAppId)"
            }
            if let bundleId = choice.bundleId {
                return "\(base) — \(bundleId)"
            }
            return "\(base) — PID \(choice.pid)"
        }
        let pass1Counts = Dictionary(pass1.map { ($0, 1) }, uniquingKeysWith: +)
        return zip(choices, pass1).map { choice, label in
            guard pass1Counts[label, default: 0] > 1 else { return label }
            return "\(label) (PID \(choice.pid))"
        }
    }

    private static func disambiguatedWindowLabels(for choices: [WindowQuickActionWindowChoice]) -> [String] {
        let baseLabels = choices.map { "\($0.appName) — \($0.title) [\($0.workspaceName)]" }
        let baseCounts = Dictionary(baseLabels.map { ($0, 1) }, uniquingKeysWith: +)
        return zip(choices, baseLabels).map { choice, base in
            guard baseCounts[base, default: 0] > 1 else { return base }
            return "\(base) (#\(choice.token.windowId))"
        }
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
            return controller.gatherAppWindows(
                bundleId: choice.bundleId,
                hostedAppId: choice.hostedAppId,
                pid: choice.pid
            )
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
              controller.isSummonJoinAnchorEligible(anchorToken, in: workspace.id)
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

    static func dispatchExtendedCommand(
        _ command: HotkeyCommand,
        source: Source,
        controller: WMController,
        handler: CommandHandler
    ) -> ExternalCommandResult {
        switch command {
        case .openCommandPalette: controller.openCommandPalette()
        case let .openCommandPaletteMode(mode): controller.openCommandPalette(mode: CommandPaletteMode(ipc: mode))
        case let .windowSwitcher(direction, scope):
            return controller.windowSwitcherController.advanceFromAutomation(
                reverse: direction == .previous, scope: scope
            )
        case .raiseAllFloatingWindows: return controller.raiseAllFloatingWindows()
        case .toggleFloatingFocus: return controller.toggleFloatingFocus()
        case .rescueOffscreenWindows: return controller.rescueOffscreenWindows() > 0 ? .executed : .noChange
        case let .windowState(command): return controller.performWindowStateCommand(command)
        case let .windowQuickAction(action): return handler.quickAction(action, controller: controller)
        case let .scratchpad(action): return handler.perform(action, controller: controller)
        case .openMenuAnywhere: controller.openMenuAnywhere()
        case .openSettings: controller.openSettings()
        case .openCommunity: controller.openCommunityWindow()
        case .openWelcome: handler.openWelcome?()
        case let .windowMark(action):
            return handler.performWindowMarkAction(action, for: controller.workspaceManager.nativeManagedFocusToken)
        case .renameWorkspace: return controller.renameActiveWorkspace(on: source.originatingMonitor)
        case let .presentation(action): return handler.perform(action, controller: controller)
        case let .media(action): handler.perform(action, controller: controller)
        case let .keyboardMode(command): return controller.performKeyboardModeCommand(command)
        case let .shellToggle(name): return controller.workspaceBarManager.toggleShell(name) ? .executed : .notFound
        case let .shellAppOpen(appID): return controller.shellAppWindowManager.open(appID) ? .executed : .notFound
        case let .shellAppNewWindow(appID):
            return controller.shellAppWindowManager.newWindow(appID) ? .executed : .notFound
        case let .runLauncherEntry(entryID): return handler.runLauncherEntry(entryID, controller: controller)
        case let .runScriptCommand(name): return handler.runScriptCommand(name, controller: controller)
        case let .runOmniScript(scriptID): return handler.runOmniScript(scriptID, controller: controller)
        case let .applyLayoutRecipe(name): return handler.applyLayoutRecipe(name, controller: controller)
        case let .showNotice(text): handler.scriptNotice.showTransient(text, at: controller.currentMouseLocation())
        default: return .notFound
        }
        return .executed
    }
}
