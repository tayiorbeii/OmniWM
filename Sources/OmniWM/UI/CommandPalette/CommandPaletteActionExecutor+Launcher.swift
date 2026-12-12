// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit

@MainActor
extension CommandPaletteActionExecutor {
    func performLauncherAction(_ action: Action) {
        switch action {
        case let .openApplication(wmController, item, query):
            if let pid = environment.runningApplicationForResult(item),
               let handle = environment.mostRecentWindowForPID(wmController, pid),
               environment.navigateToApplicationWindow(wmController, handle)
            {
                environment.recordLauncherLaunch(wmController, item.id, query, item.displayName)
                return
            }
            environment.openApplication(item.bundleURL) { [weak self] failure in
                self?.completeLauncherOpen(failure, wmController, item.id, query, item.displayName)
            }
        case let .launchEntry(controller, entry, query):
            if entry.kind == .application {
                guard let url = ApplicationCatalogFilter.resolvedBundleURL(LauncherPaths.expanded(entry.path)) else {
                    environment.presentCommandFailure("The saved application is unavailable.")
                    return
                }
                perform(.openApplication(controller, LauncherApplicationResult(
                    bundleURL: url, bundleIdentifier: Bundle(url: url)?.bundleIdentifier, displayName: entry.name
                ), query))
            } else {
                LauncherExecution.shared.run(entry, controller: controller, query: query)
            }
        case let .runOmniScript(controller, script, query, target):
            performOmniScript(script, controller: controller, query: query, target: target)
        case let .openFile(wmController, item, query):
            environment.openFile(item.fileURL) { [weak self] failure in
                self?.completeLauncherOpen(failure, wmController, item.id, query, item.displayName)
            }
        case let .revealApplication(url),
             let .revealFile(url):
            environment.revealInFinder(url)
        default:
            break
        }
    }

    func performCommand(
        _ command: HotkeyCommand,
        controller: WMController,
        target: CommandPaletteFocusTarget?
    ) {
        guard let target,
              target.app.processIdentifier != environment.ownProcessIdentifier()
        else {
            cancelPendingCommand()
            reportCommandResult(environment.performCommand(controller, command), for: command)
            return
        }
        beginFocusedAction(
            .command(controller, command),
            target: target,
            expectedWindowID: target.focusedWindowID,
            restoreFocus: { self.environment.restoreCommandFocus?(target) ?? self.focusSession.focus(target: target) }
        )
    }

    private func performOmniScript(
        _ script: OmniScriptDefinition,
        controller: WMController,
        query: String,
        target: CommandPaletteFocusTarget?
    ) {
        if script.kind == .executable {
            _ = OmniScriptRunner.run(script, controller: controller, query: query)
            return
        }
        guard let target,
              target.app.processIdentifier != environment.ownProcessIdentifier()
        else {
            cancelPendingCommand()
            reportCommandResult(
                controller.commandHandler.performOmniScript(script.id, query: query),
                for: .runOmniScript(script.id)
            )
            return
        }
        beginFocusedAction(
            .runOmniScript(controller, script.id, query),
            target: target,
            expectedWindowID: target.focusedWindowID,
            restoreFocus: { self.environment.restoreCommandFocus?(target) ?? self.focusSession.focus(target: target) }
        )
    }

    private func completeLauncherOpen(
        _ failure: String?,
        _ wmController: WMController,
        _ targetID: String,
        _ query: String,
        _ displayName: String
    ) {
        if let failure {
            environment.presentCommandFailure(failure)
        } else {
            environment.recordLauncherLaunch(wmController, targetID, query, displayName)
        }
    }
}
