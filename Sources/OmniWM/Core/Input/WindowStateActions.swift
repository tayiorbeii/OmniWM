// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Carbon
import Foundation
import OmniWMAutomation
import OmniWMIPC

extension IPCWindowStateCommand {
    func actionDisplayName() -> String {
        switch self {
        case .toggleFloating: "Toggle Focused Window Floating"
        case .close: "Close Focused Window"
        case .togglePinned: "Toggle Pinned Window"
        }
    }

    func actionSpec() -> ActionSpec {
        let id: String
        let binding: KeyBinding
        let keywords: [String]
        let category: HotkeyCategory
        switch self {
        case .toggleFloating:
            id = "toggleFocusedWindowFloating"
            binding = .unassigned
            keywords = ["float", "floating"]
            category = .layout
        case .close:
            id = "closeFocusedWindow"
            binding = .unassigned
            keywords = ["close", "quit", "window"]
            category = .focus
        case .togglePinned:
            id = "toggleFocusedWindowPinned"
            binding = KeyBinding(keyCode: UInt32(kVK_ANSI_P), modifiers: UInt32(optionKey))
            keywords = ["pin", "pinned", "sticky", "follow"]
            category = .layout
        }
        return ActionCatalog.action(
            id: id,
            command: .windowState(self),
            category: category,
            binding: binding,
            keywords: keywords
        )
    }
}
