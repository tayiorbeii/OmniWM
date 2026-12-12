// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
import OmniWMAutomation
import OmniWMIPC

extension IPCCommandPaletteMode {
    func actionDisplayName() -> String {
        switch self {
        case .windows: "Command Palette: Windows"
        case .menu: "Command Palette: Menu"
        case .clipboard: "Command Palette: Clipboard"
        case .commands: "Command Palette: Commands"
        case .applications: "Command Palette: Launcher"
        case .files: "Command Palette: Files"
        case .groups: "Command Palette: Groups"
        case .recipes: "Command Palette: Recipes"
        case .scripts: "Command Palette: Scripts"
        }
    }

    func actionSpec() -> ActionSpec {
        let keywords: [String] = switch self {
        case .windows: ["palette", "windows", "switch"]
        case .menu: ["palette", "menu"]
        case .clipboard: ["palette", "clipboard", "history", "paste"]
        case .commands: ["palette", "commands"]
        case .applications: ["palette", "applications", "apps", "launcher"]
        case .files: ["palette", "files", "search"]
        case .groups: ["palette", "groups", "window", "saved"]
        case .recipes: ["palette", "recipes", "layout", "saved"]
        case .scripts: ["palette", "scripts", "quick", "actions", "kit", "launcher"]
        }
        return ActionCatalog.action(
            id: "openCommandPalette." + rawValue,
            command: .openCommandPaletteMode(self),
            category: .focus,
            binding: .unassigned,
            keywords: keywords
        )
    }
}
