// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
import OmniWMIPC

extension CLIParser {
    static func parseWindowRecipeRequest(id: String, arguments: [String]) throws -> IPCRequest {
        guard let actionToken = arguments.first,
              let action = IPCWindowRecipeActionName(rawValue: actionToken)
        else {
            throw CLIParseError.usage(usageText)
        }

        switch action {
        case .list:
            guard arguments.count == 1 else {
                throw CLIParseError.usage(usageText)
            }
            return IPCRequest(id: id, windowRecipe: .list)
        case .apply:
            guard arguments.count == 2 else {
                throw CLIParseError.usage(usageText)
            }
            return IPCRequest(id: id, windowRecipe: .apply(name: arguments[1]))
        }
    }
}
