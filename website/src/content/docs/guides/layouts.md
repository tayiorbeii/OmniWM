---
title: Layout Modes
description: OmniWM's Niri scrolling and Dwindle BSP layout engines, floating windows, and the two fullscreen modes.
sidebar:
  order: 3
---

## Two engines, chosen per workspace

OmniWM offers two layout engines, and each workspace picks its own. Switch the active workspace's layout with `Toggle Workspace Layout` (`Option + Shift + L` by default) or configure layouts per workspace in the GUI settings.

## Niri (orientation-aware scrolling containers)

On monitors using horizontal orientation, windows form vertical columns that scroll left and right; in vertical orientation, they form horizontal rows that scroll up and down. Each container can hold multiple windows or be "tabbed" — multiple windows with one visible at a time.

**Visible Containers** starts at **Off**, so columns and rows keep their own widths or heights. Set it to a number to expand a strip with fewer containers proportionally into the unused space. Their chosen spans return when the configured count is reached. A lone window follows **Single Window Fit**.

Mouse and command resizing use the usual Niri behavior and keep your chosen size, even if that leaves empty space. Automatic filling resumes when the number of containers changes.

Move, stack and resize Niri windows with the mouse in either orientation. Windows make room live as you drag. See [macOS Fusion](/features/macos-fusion/).

Niri columns can extend into outer gaps. The gaps define the layout area; they do not crop windows.

### Pinned column

`Toggle Pinned Column` (unassigned by default) pins the focused Niri column in a fixed lane on the left of the workspace, taking half of the layout area. The other columns form a canvas that scrolls in the remaining space. Scrolling, gestures and revealing a focused window move only the canvas; the pinned column stays put. Focus left from the first canvas column reaches the pinned column, and focus right from the pinned column returns to the canvas where you left it.

Pinning keeps the column's windows, tabs and width. `Pin Focused Column` pins another column instead, returning the previous one to the start of the canvas. `Unpin Column` or `Toggle Pinned Column` again restores ordinary scrolling. `Widen Pinned Column Lane` and `Narrow Pinned Column Lane` change the lane in steps of 5%, between 20% and 80% of the layout area.

Each workspace keeps its own pinned column while OmniWM runs. The workspace uses the ordinary layout whenever the canvas is empty, the monitor is in portrait or vertical orientation, or either lane would be narrower than 320 points; the pin applies again once there is room. Closing the pinned column's last window, or moving the pinned column out of the first position or to another workspace, for example by an undo, ends the pin.

### Pinned windows

**Unreleased** (available when building from `main`). `Toggle Pinned Window` (`Option + P` by default; `omniwmctl command toggle-focused-window-pinned`) pins the focused window so it stays with you while you switch workspaces on its display. A pinned window is never hidden by a workspace switch.

- **Tiled Niri window.** The action pins its column, as `Toggle Pinned Column` does, and remembers the focused window as the one that follows you. Run it again on that column to unpin. `niri.pinnedLaneSide` puts the lane on the `"left"` (default) or `"right"` edge.
- **Follow scope.** `niri.pinnedFollowsWorkspaces` (default on) turns following on or off. `niri.pinnedFollowScope` moves only the pinned window (`"window"`, default; windows stacked below it stay pinned on their own workspace) or the whole column (`"column"`).
- **Conflicts.** When the workspace you switch to has its own pinned column, `niri.pinnedFollowConflict` decides: `"stack"` (default) adds the arriving window below that column, `"replace"` unpins that column while the arriving window is there and pins it again when the window leaves, and `"stayHome"` leaves the window behind.
- **Floating window.** The action toggles a floating pin. With `general.floatingPinnedFollowsWorkspaces` (default on) the window moves to the workspace you switch to on its display, keeping its frame. With `general.floatingPinnedKeepRaised` (default on) OmniWM raises it again after another app activates or focus moves, without activating or focusing it, and OmniWM's own focus does not raise a tile over it. Tiling a pinned floating window on a Niri workspace hands the pin to its column. Floating pins last until the window closes or OmniWM quits.

Re-raising is best effort. macOS with System Integrity Protection on does not let OmniWM change another app's window level, so re-raising cannot put a pinned floating window above an overlapping window of the app you just activated. Settings live under **Settings → Layouts → Niri → Pinned Windows** and **Settings → Workspaces → Pinned Floating Windows**; see the [settings reference](/config/settings-reference/).

## Hyprland Dwindle (BSP)

A binary space partition layout that recursively divides screen space. New windows split existing tiles, with adjustable ratios and preselection for the next split. A tile can group multiple windows as tabs.

## Tabbed windows

Both layouts show a tab rail at the leading edge of grouped windows. Click a tab to reveal and focus that window without changing the group order. Hovering a tab also shows its window title, app, and position in the group.

Enable **Settings → Appearance → App & Motion → Show app icons in tab rails** to replace compact markers with icons; crowded icon rails scroll vertically. The rail sits beside the windows by default. **Unreleased** (available when building from `main`): set **Tab Rails** to **Over Windows** to draw it over their leading edge, or to **Hidden** to draw no rail; both give the rail's width to the windows. See the [appearance reference](/config/settings-reference/#appearance).

## Accordion workspaces

`Toggle Accordion` (unassigned by default) switches the active Niri workspace to an accordion layout. All columns overlap in the working area, and the columns next to the active column show a strip. Set the strip size with `accordionPadding` and the direction with `accordionAxis` in **Settings → Layouts → Niri**. OmniWM saves the accordion state for each workspace.

## Floating windows

Windows can also float above the tiled layout in either engine:

- `Toggle Focused Window Floating` (unassigned by default) floats or re-tiles the focused window.
- [App Rules](/features/app-rules/) can force matching windows to float — or to tile — instead of the automatic classification.
- `Raise All Floating Windows` (`Option + Shift + R`) brings every floating window to the front, and `Rescue Off-Screen Floating Windows` (unassigned) recovers strays.
- `Toggle Floating/Tiled Focus` (unassigned) jumps focus between the floating and tiled windows of the active workspace, raising the floating windows when moving to them.
- [Scratchpads](/features/scratchpads/) hold floating windows in ten toggleable slots.

:::note[Unreleased]
When building from `main`, a floating window stays above a Niri tile when keyboard focus scrolls the tile underneath it. The tiled window can still receive keyboard input.
:::

## Fullscreen: OmniWM vs native

- **`Toggle OmniWM Fullscreen`** (`Option + Return`) is OmniWM's own fullscreen: the focused window fills the monitor while staying on its workspace, under OmniWM's management. Press it again to drop back into the layout. In Dwindle, a tiled window that opens on or moves to that workspace ends fullscreen first, so it splits the normal tile instead of covering the fullscreen window.
- **`Toggle Native Fullscreen`** (unassigned by default) uses macOS's built-in fullscreen, which moves the window into its own native fullscreen Space outside the tiled layout.

:::tip
The [Workspace Bar](/features/workspace-bar/) can optionally hide itself on a monitor while that monitor shows a macOS native fullscreen window (`Hide in Native Fullscreen`), and comes back on exit.
:::

The full list of layout-related shortcuts — sizing, balancing, Dwindle splits and preselection, Niri spans and columns — lives in [Keyboard Shortcuts](/guides/keyboard-shortcuts/).
