// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

extension CommandHandler {
    func toggleAccordion(on monitorId: Monitor.ID? = nil) -> ExternalCommandResult {
        guard let controller,
              let workspace = activeWorkspaceForCommand(controller: controller, on: monitorId)
        else { return .noChange }
        var configs = controller.settings.workspaces.configurations
        guard let index = configs.firstIndex(where: { $0.name == workspace.name }) else { return .noChange }

        let enabled = !configs[index].accordion
        configs[index] = configs[index].with(accordion: enabled)
        controller.settings.workspaces.configurations = configs
        guard controller.settings.workspaces.configurations == configs else { return .noChange }
        controller.niriLayoutHandler.syncAccordion(enabled, in: workspace.id)
        var frontFocusedWindow: LayoutRefreshController.PostLayoutAction?
        if enabled, workspace.id == controller.activeWorkspace()?.id,
           let token = controller.workspaceManager.preferredFocusToken(in: workspace.id)
        {
            frontFocusedWindow = { [weak controller] in _ = controller?.focusWindow(token) }
        }
        controller.niriLayoutHandler.requestLayoutCommandRelayout(in: workspace.id, postLayout: frontFocusedWindow)
        if let ipcApplicationBridge = controller.ipcApplicationBridge {
            Task {
                await ipcApplicationBridge.publishEvent(.layoutChanged)
            }
        }
        return .executed
    }
}
