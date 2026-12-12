// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import ApplicationServices
import Carbon
import Observation

struct CommandPaletteWindowItem: Identifiable {
    let id: WindowToken
    let handle: WindowHandle
    let title: String
    let appName: String
    let workspaceName: String
    let isAppHidden: Bool
    let markNames: [String]
    var bundleIdentifier: String?
    var hostedSymbol: String?
    var profileName: String?
}

struct CommandPaletteBrowserTabItem: Identifiable, Equatable {
    let id: String
    let chromeWindowId: String
    let title: String
    let url: String
    let profileName: String?
    let windowToken: WindowToken?
    let workspaceName: String?
    var bundleIdentifier: String = ChromeAppleScriptBridge.googleChromeBundleId
    var appName: String = "Google Chrome"
}

struct CommandPaletteCommandItem: Identifiable {
    let spec: ActionSpec
    let shortcut: String
    let hasShortcut: Bool
    let shortcutSearchTerms: [String]
    let isLayoutCompatible: Bool

    var id: String {
        spec.id
    }
}

struct CommandPaletteAppSnapshot: Equatable {
    let processIdentifier: pid_t
    let bundleIdentifier: String?
    let localizedName: String?
    let isTerminated: Bool

    init(
        processIdentifier: pid_t,
        bundleIdentifier: String?,
        localizedName: String?,
        isTerminated: Bool
    ) {
        self.processIdentifier = processIdentifier
        self.bundleIdentifier = bundleIdentifier
        self.localizedName = localizedName
        self.isTerminated = isTerminated
    }

    init(app: NSRunningApplication) {
        processIdentifier = app.processIdentifier
        bundleIdentifier = app.bundleIdentifier
        localizedName = app.localizedName
        isTerminated = app.isTerminated
    }
}

struct CommandPaletteSummonAnchor: Equatable {
    let token: WindowToken
    let workspaceId: WorkspaceDescriptor.ID
}

struct CommandPaletteFocusTarget {
    let app: CommandPaletteAppSnapshot
    let focusedWindow: AXUIElement?
    let focusedWindowID: CGWindowID?
}

struct CommandPaletteGroupItem: Identifiable {
    let id: Int
    let group: SavedWindowGroup
    let issues: [SavedWindowGroupDefinitionIssue]
}

struct CommandPaletteGroupWindow: Identifiable {
    let id: WindowToken
    let appName: String
    let bundleIdentifier: String?
    let title: String?
    let workspaceName: String
    let isAppHidden: Bool
    let unresolvedClauses: [SavedWindowGroupUnresolvedClause]
    var profile: SavedWindowGroupProfileFact?
}

struct CommandPaletteRecipeItem: Identifiable {
    let id: Int
    let recipe: SavedLayoutRecipe
    let issues: [SavedLayoutRecipeDefinitionIssue]
}

struct CommandPaletteRecipeWindow: Identifiable {
    let id: WindowToken
    let appName: String
    let bundleIdentifier: String?
    let title: String?
    let status: LayoutRecipeWindowStatus
}

struct CommandPaletteRecipeResult {
    let itemID: Int
    let outcome: Result<LayoutRecipeApplication, LayoutRecipeFailure>
    let windows: [CommandPaletteRecipeWindow]
}

struct CommandPaletteGroupResolution {
    let itemID: Int
    let outcome: Result<SavedWindowGroupResolution, SavedWindowGroupQueryFailure>
    let members: [CommandPaletteGroupWindow]
    let unresolved: [CommandPaletteGroupWindow]
}

enum CommandPaletteSelectionID: Hashable {
    case window(WindowToken)
    case browserTab(String)
    case menu(UUID)
    case clipboard(UUID)
    case command(String)
    case application(LauncherSectionID, String)
    case launcherEntry(UUID)
    case executable(String)
    case file(LauncherSectionID, String)
    case group(Int)
    case recipe(Int)
    case scriptItem(String)
    case showAll(CommandPaletteMode)
}

extension CommandPaletteSelectionID {
    var mode: CommandPaletteMode? {
        switch self {
        case .window,
             .browserTab: .windows
        case .menu: .menu
        case .clipboard: .clipboard
        case .command: .commands
        case .launcherEntry,
             .application,
             .executable: .applications
        case .file: .files
        case .group: .groups
        case .recipe: .recipes
        case .scriptItem: .scripts
        case .showAll: nil
        }
    }
}

enum CommandPaletteSelectionTrigger: Equatable {
    case primary
    case alternate
    case alternateLeft
    case summonJoinRight
    case summonJoinLeft
    case reveal

    var summonSide: WindowSummonSide? {
        switch self {
        case .alternate,
             .summonJoinRight: .right
        case .alternateLeft,
             .summonJoinLeft: .left
        case .primary,
             .reveal: nil
        }
    }

    var joinsSideColumn: Bool {
        switch self {
        case .summonJoinRight,
             .summonJoinLeft: true
        case .primary,
             .alternate,
             .alternateLeft,
             .reveal: false
        }
    }
}

struct CommandPaletteShiftSideState: Equatable, Sendable {
    let left: Bool
    let right: Bool
}

struct CommandPaletteClipboardPasteTarget {
    let focusTarget: CommandPaletteFocusTarget
    let expectedWindowId: CGWindowID
}
