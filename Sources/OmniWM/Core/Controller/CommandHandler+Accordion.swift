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
           let token = controller.workspaceManager.preferredVisibleTiledFocusToken(in: workspace.id)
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

    func toggleAccordionAll() -> ExternalCommandResult {
        guard let controller else { return .noChange }
        var configs = controller.settings.workspaces.configurations
        guard !configs.isEmpty else { return .noChange }
        let niriIndices = configs.indices.filter {
            controller.settings.workspaces.layoutType(for: configs[$0].name) != .dwindle
        }
        guard !niriIndices.isEmpty else { return .ignoredLayoutMismatch }

        let enabled = niriIndices.contains { !configs[$0].accordion }
        for index in niriIndices {
            configs[index] = configs[index].with(accordion: enabled)
        }
        controller.settings.workspaces.configurations = configs
        guard controller.settings.workspaces.configurations == configs else { return .noChange }

        let updatedNames = Set(niriIndices.map { configs[$0].name })
        let manager = controller.workspaceManager
        var affectedWorkspaceIds: Set<WorkspaceDescriptor.ID> = []
        for workspace in manager.workspaces where updatedNames.contains(workspace.name) {
            controller.niriLayoutHandler.syncAccordion(enabled, in: workspace.id)
            affectedWorkspaceIds.insert(workspace.id)
        }

        var frontFocusedWindow: LayoutRefreshController.PostLayoutAction?
        if enabled,
           let activeWorkspace = controller.activeWorkspace(),
           affectedWorkspaceIds.contains(activeWorkspace.id),
           let token = manager.preferredVisibleTiledFocusToken(in: activeWorkspace.id)
        {
            frontFocusedWindow = { [weak controller] in _ = controller?.focusWindow(token) }
        }
        if !affectedWorkspaceIds.isEmpty {
            controller.layoutRefreshController.requestLayoutCommandRelayout(
                affectedWorkspaceIds: affectedWorkspaceIds,
                postLayout: frontFocusedWindow
            )
        }
        if let ipcApplicationBridge = controller.ipcApplicationBridge {
            Task {
                await ipcApplicationBridge.publishEvent(.layoutChanged)
            }
        }
        return .executed
    }
}
