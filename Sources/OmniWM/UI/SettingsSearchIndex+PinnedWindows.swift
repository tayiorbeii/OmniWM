// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

extension SettingsSearchIndex {
    static let pinnedWindowSettings: [SettingsSearchEntry] = niriPinnedWindowSettings + floatingPinnedWindowSettings

    private static let niriPinnedWindowSettings: [SettingsSearchEntry] = [
        "Pinned Windows", "Pinned Lane Side", "Pinned Windows Follow Workspace Switches", "What Follows",
        "When the Workspace Has Its Own Pin"
    ].map { setting($0, section: .layouts, tab: "niri", anchor: $0) }

    private static let floatingPinnedWindowSettings: [SettingsSearchEntry] = [
        setting(
            "Pinned Floating Windows", section: .workspaces,
            anchor: "Pinned Floating Windows Follow Workspace Switches"
        )
    ] + ["Pinned Floating Windows Follow Workspace Switches", "Keep Pinned Floating Windows Raised"]
        .map { setting($0, section: .workspaces, anchor: $0) }
}
