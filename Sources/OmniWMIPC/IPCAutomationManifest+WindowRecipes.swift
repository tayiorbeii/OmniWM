// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

extension IPCAutomationManifest {
    public static let windowRecipeActionDescriptors: [IPCWindowRecipeActionDescriptor] = [
        .init(
            path: "window recipe list [--json]",
            name: .list,
            summary: "List layout recipes from settings with their group, action, options, and definition issues."
        ),
        .init(
            path: "window recipe apply <name>",
            name: .apply,
            summary: "Resolve a layout recipe's saved group now and gather or summon its windows, reporting each window and step.",
            arguments: ["name"]
        )
    ]
}
