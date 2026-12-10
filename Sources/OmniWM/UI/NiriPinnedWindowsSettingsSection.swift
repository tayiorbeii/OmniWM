// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import SwiftUI

struct NiriPinnedWindowsSettingsSection: View {
    @Bindable var settings: SettingsStore
    @Bindable var controller: WMController

    var body: some View {
        Section("Pinned Windows") {
            Picker("Pinned Lane Side", selection: Bindable(settings.niri).pinnedLaneSide) {
                ForEach(NiriPinnedLaneSide.allCases, id: \.self) { side in
                    Text(side.localizedDisplayName).tag(side)
                }
            }
            .id("Pinned Lane Side")
            .settingsField(.niriPinnedLaneSide)
            .onChange(of: settings.niri.pinnedLaneSide) {
                controller.applyNiriPinnedWindowPolicy()
            }

            Toggle(
                "Pinned Windows Follow Workspace Switches",
                isOn: Bindable(settings.niri).pinnedFollowsWorkspaces
            )
            .id("Pinned Windows Follow Workspace Switches")
            .settingsField(.niriPinnedFollowsWorkspaces)
            .onChange(of: settings.niri.pinnedFollowsWorkspaces) {
                controller.applyNiriPinnedWindowPolicy()
            }

            Picker("What Follows", selection: Bindable(settings.niri).pinnedFollowScope) {
                ForEach(NiriPinnedFollowScope.allCases, id: \.self) { scope in
                    Text(scope.localizedDisplayName).tag(scope)
                }
            }
            .id("What Follows")
            .settingsField(.niriPinnedFollowScope)
            .disabled(!settings.niri.pinnedFollowsWorkspaces)
            .onChange(of: settings.niri.pinnedFollowScope) {
                controller.applyNiriPinnedWindowPolicy()
            }

            Picker("When the Workspace Has Its Own Pin", selection: Bindable(settings.niri).pinnedFollowConflict) {
                ForEach(NiriPinnedFollowConflict.allCases, id: \.self) { policy in
                    Text(policy.localizedDisplayName).tag(policy)
                }
            }
            .id("When the Workspace Has Its Own Pin")
            .settingsField(.niriPinnedFollowConflict)
            .disabled(!settings.niri.pinnedFollowsWorkspaces)
            .onChange(of: settings.niri.pinnedFollowConflict) {
                controller.applyNiriPinnedWindowPolicy()
            }

            SettingsCaption(
                "A pinned window stays in its lane while the rest of the strip scrolls. When you switch workspaces on its display, it comes along."
            )
        }
        .id("Pinned Windows")
    }
}
