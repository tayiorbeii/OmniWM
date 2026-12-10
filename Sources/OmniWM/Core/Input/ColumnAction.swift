// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
import OmniWMAutomation
import OmniWMIPC

enum ColumnAction: Equatable, Hashable {
    case moveToFirst
    case moveToLast
    case moveToIndex(Int)
    case moveToWorkspace(Int)
    case moveToWorkspaceUp
    case moveToWorkspaceDown
    case toggleTabbed
    case togglePinnedCanvas
    case pin
    case unpin
    case widenPinnedLane
    case narrowPinnedLane
}

extension ColumnAction {
    func actionDisplayName() -> String {
        switch self {
        case let .moveToWorkspace(idx): "Move Focused Column to Workspace \(idx + 1)"
        case .moveToWorkspaceUp: "Move Focused Column to Workspace Up"
        case .moveToWorkspaceDown: "Move Focused Column to Workspace Down"
        case .moveToFirst: "Move Focused Column to First Position"
        case .moveToLast: "Move Focused Column to Last Position"
        case let .moveToIndex(idx): "Move Focused Column to Position \(idx)"
        case .toggleTabbed: "Toggle Tabbed Mode for Focused Column"
        case .togglePinnedCanvas: "Toggle Pinned Column"
        case .pin: "Pin Focused Column"
        case .unpin: "Unpin Column"
        case .widenPinnedLane: "Widen Pinned Column Lane"
        case .narrowPinnedLane: "Narrow Pinned Column Lane"
        }
    }

    func ipcCommandName() -> IPCCommandName? {
        switch self {
        case .moveToFirst:
            .column(.moveToFirst)
        case .moveToLast:
            .column(.moveToLast)
        case .moveToIndex:
            .column(.moveToIndex)
        case .moveToWorkspace:
            .column(.moveToWorkspace)
        case .moveToWorkspaceUp:
            .column(.moveToWorkspaceUp)
        case .moveToWorkspaceDown:
            .column(.moveToWorkspaceDown)
        case .toggleTabbed:
            .column(.toggleTabbed)
        case .togglePinnedCanvas:
            .column(.togglePinnedCanvas)
        case .pin:
            .column(.pin)
        case .unpin:
            .column(.unpin)
        case .widenPinnedLane:
            .column(.widenPinnedLane)
        case .narrowPinnedLane:
            .column(.narrowPinnedLane)
        }
    }

    var compatibility: LayoutCompatibility {
        switch self {
        case .moveToFirst,
             .moveToLast,
             .moveToIndex,
             .moveToWorkspace,
             .moveToWorkspaceUp,
             .moveToWorkspaceDown,
             .toggleTabbed,
             .togglePinnedCanvas,
             .pin,
             .unpin,
             .widenPinnedLane,
             .narrowPinnedLane:
            .niri
        }
    }
}
