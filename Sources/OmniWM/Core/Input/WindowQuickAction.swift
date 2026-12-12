// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

enum WindowQuickAction: Equatable, Hashable, CaseIterable {
    case gatherFinderWindows
    case gatherFocusedAppWindows
    case gatherAppWindows
    case toggleAccordionAll
    case closeFocusedAppWindows
    case closeAppWindows
    case summonJoinLeft
    case summonJoinRight
}

extension WindowQuickAction {
    func actionDisplayName() -> String {
        switch self {
        case .gatherFinderWindows: "Gather All Finder Windows"
        case .gatherFocusedAppWindows: "Gather Focused App Windows"
        case .gatherAppWindows: "Gather Windows of App…"
        case .toggleAccordionAll: "Accordion All Workspaces"
        case .closeFocusedAppWindows: "Close All Windows of Focused App"
        case .closeAppWindows: "Close All Windows of App…"
        case .summonJoinLeft: "Summon & Join Window to Left Column…"
        case .summonJoinRight: "Summon & Join Window to Right Column…"
        }
    }

    func layoutCompatibility() -> LayoutCompatibility {
        switch self {
        case .gatherFinderWindows,
             .gatherFocusedAppWindows,
             .gatherAppWindows,
             .toggleAccordionAll,
             .summonJoinLeft,
             .summonJoinRight:
            .niri
        case .closeFocusedAppWindows,
             .closeAppWindows:
            .shared
        }
    }

    func actionSpec() -> ActionSpec {
        let id: String
        let category: HotkeyCategory
        let keywords: [String]
        switch self {
        case .gatherFinderWindows:
            id = "gatherFinderWindows"
            category = .layout
            keywords = ["gather", "finder", "collect", "column", "windows", "all"]
        case .gatherFocusedAppWindows:
            id = "gatherFocusedAppWindows"
            category = .layout
            keywords = ["gather", "app", "application", "focused", "collect", "column", "windows"]
        case .gatherAppWindows:
            id = "gatherAppWindows"
            category = .layout
            keywords = ["gather", "app", "application", "pick", "choose", "collect", "column", "windows"]
        case .toggleAccordionAll:
            id = "toggleAccordionAll"
            category = .layout
            keywords = ["accordion", "all", "workspaces", "stack", "collapse", "toggle"]
        case .closeFocusedAppWindows:
            id = "closeFocusedAppWindows"
            category = .focus
            keywords = ["close", "all", "app", "application", "focused", "windows"]
        case .closeAppWindows:
            id = "closeAppWindows"
            category = .focus
            keywords = ["close", "all", "app", "application", "pick", "choose", "windows"]
        case .summonJoinLeft:
            id = "summonAndJoinLeftColumn"
            category = .layout
            keywords = ["summon", "join", "column", "left", "side", "full", "height", "stack", "tabbed"]
        case .summonJoinRight:
            id = "summonAndJoinRightColumn"
            category = .layout
            keywords = ["summon", "join", "column", "right", "side", "full", "height", "stack", "tabbed"]
        }
        return ActionCatalog.action(
            id: id,
            command: .windowQuickAction(self),
            category: category,
            binding: .unassigned,
            keywords: keywords
        )
    }
}
