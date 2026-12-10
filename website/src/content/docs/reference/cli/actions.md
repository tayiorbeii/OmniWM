---
title: Window & Workspace Actions
description: Operate on specific windows by opaque ID and manage workspaces by name, including cross-monitor moves.
sidebar:
  order: 4
---

## Window Actions

Operate on specific windows by their session-scoped opaque ID.

```
omniwmctl window <action> <opaque-id>
omniwmctl window move-to-workspace <opaque-id> <workspace>
omniwmctl window move-column-to-index <opaque-id> <number>
omniwmctl window move-column <opaque-id> <left|right|up|down>
omniwmctl window set-container-primary-span <opaque-id> <size-change>
omniwmctl window set-window-primary-span <opaque-id> <size-change>
omniwmctl window set-window-secondary-span <opaque-id> <size-change>
omniwmctl window cycle-window-primary-span <opaque-id> <forward|backward>
omniwmctl window cycle-window-secondary-span <opaque-id> <forward|backward>
omniwmctl window assign-to-scratchpad <opaque-id> <number>
```

| Action | Description |
|--------|-------------|
| `focus` | Focus a managed window by opaque ID, switching to its workspace if needed |
| `navigate` | Navigate to a managed window (switches workspace if needed) |
| `summon-right` | Summon a window to the right of the currently focused window. Floating targets return `window_action_failed` |
| `close` | Close a managed window through its close button; returns `window_action_failed` when the window has no close button or refuses the press. The window leaves the managed set only when macOS reports it destroyed |
| `move-to-workspace` | Move a window to a workspace by raw workspace ID or unambiguous display name. Focus stays where it is; if the window is the focused one, the configured follow-focus behavior applies. A window already on the target returns `no_change`; an ambiguous display name returns `invalid_arguments` |
| `move-column-to-first` | Move the window's column to the first position. Niri only |
| `move-column-to-last` | Move the window's column to the last position. Niri only |
| `move-column-to-index` | Move the window's column to a one-based column index. Niri only |
| `move-column` | Move the window's column one step `left`, `right`, `up`, or `down`. Niri only |
| `toggle-container-full-primary-span` | Toggle full primary span for the window's column. Niri only |
| `set-container-primary-span` | Set or adjust the primary span of the window's column. Niri only |
| `set-window-primary-span` | Set or adjust the window's primary span. Niri only |
| `cycle-window-primary-span` | Cycle the window's primary span preset `forward` or `backward`. Niri only |
| `set-window-secondary-span` | Set or adjust the window's secondary span within its column. Niri only |
| `reset-window-secondary-span` | Reset the window's secondary span within its column. Niri only |
| `cycle-window-secondary-span` | Cycle the window's secondary span preset `forward` or `backward`. Niri only |
| `toggle-column-tabbed` | Toggle tabbed display for the window's column. Niri only |
| `toggle-floating` | Toggle the window between tiled and floating. A floating window on a Niri workspace is re-tiled as a new column after the focused column, without taking focus |
| `assign-to-scratchpad` | Assign the window to a numbered scratchpad slot (1-10); if it is already in that slot, remove it from the scratchpad and tile it again. A hidden member is released onto the active workspace of the window's monitor, as its own new column |

The actions from `move-column-to-first` onward act on the given window or its column without changing focus or scrolling the viewport: the focused window keeps its on-screen position, except when the existing relayout clamps the view to the content edges (empty space would be exposed past the first or last column) or the workspace enters single-window layout. An action on a window in the focused window's own column behaves like the matching focused-column command for viewport purposes. `<size-change>` accepts fixed pixels (`100`), proportions (`50%`), fixed deltas (`+10`), or proportional deltas (`-10%`).

Window IDs are session-scoped. They become stale after OmniWM restarts. Obtain IDs from query results (e.g., `omniwmctl query windows`).

---

## Window Marks

Marks give live managed windows unique names across workspaces. They last until the window closes or OmniWM quits; they are not saved in settings. Unlike window actions by opaque ID, mark actions use the name you choose:

| Action | Description |
|--------|-------------|
| `window mark set <name>` | Mark the focused managed window. Reusing its own name succeeds; a name on another window returns `duplicate_mark` |
| `window mark list [--json]` | List marks with their current workspace, app, and window title |
| `window mark focus <name>` | Navigate to the marked window, switching workspaces or unhiding its app as needed |
| `window mark summon <name>` | Move a marked tiled window to the right of the focused window. Floating targets return `window_action_failed`; hidden targets return `hidden_window` |
| `window mark remove <name>` | Remove a mark by name |

`set` and `summon` need a focused managed window. Use `omniwmctl window mark list --json` for the `window-marks` result payload.

---

## Window Gather

Gather windows into one Niri column, in the order you list their opaque IDs.

```
omniwmctl window gather [--from workspace|monitor|all] <window-id>...
```

```bash
omniwmctl window gather --from monitor ow_... ow_...
```

The destination is the active workspace on the monitor OmniWM's commands target, the one `query workspaces --current` reports. To gather somewhere else, switch to that workspace first. `--from` only checks where the listed windows are; it never adds other windows:

| `--from` | The listed windows may be on |
|----------|------------------------------|
| `workspace` (default) | The destination workspace |
| `monitor` | Any workspace assigned to the destination's monitor, including inactive ones |
| `all` | Any workspace on any monitor |

The column goes where you are working, based on the destination's selected tiled window:

- If that window and the rest of its column are listed, the column is reused in place, keeping its width and tabbed mode.
- If that window is listed but its column also holds unlisted windows, the gathered column takes that position and the unlisted windows stay in their column just after it.
- If that window is not listed, the gathered column goes right after its column.
- With no selected tiled window, the gathered column becomes the first column.

A new column uses the workspace's default width. Other columns keep their order and sizes; only the gathered windows leave them.

OmniWM checks every listed window before changing anything, so one bad ID refuses the whole request and nothing moves. This covers invalid, stale, duplicated, unknown, and out-of-reach IDs, and ineligible windows: scratchpad, native or layout fullscreen, app-hidden, minimized, natively withdrawn, floating, and non-Niri windows. Windows on inactive workspaces, inactive tabs, or scrolled out of view are eligible. The request is also refused when the destination is not a Niri workspace or the windows' minimum sizes do not fit one column. A request that is already satisfied changes nothing and returns `no_change`.

A gather is one model update followed by one relayout; the windows' frames then settle through the normal layout pass. It does not switch workspaces or monitors and does not move native focus. A gathered focused window stays focused and becomes the column's active tab.

The output lists each ID with its status (`moved`, `unchanged`, `blocked`, `refused`, or `unresolved`) and any reason; see [window gather responses](/reference/cli/protocol/#response-format).

---

## Saved Window Groups

Saved window groups are defined in [`savedWindowGroups`](/config/settings-reference/#savedwindowgroups). These actions are read-only: they never focus, reveal, move, or relayout a window, and they never create, change, or remove marks. Group names and mark names are separate namespaces.

| Action | Description |
|--------|-------------|
| `window group list [--json]` | List configured groups with their scope, clause counts, and whether each definition is valid |
| `window group inspect <name>` | Show a group's scope, inclusion and exclusion matchers, and definition issues without reading any window |
| `window group resolve <name>` | Match the group against the managed windows that exist now and list the members in order |

Resolution takes one snapshot. `activeWorkspace` groups use the active workspace on the focused monitor and fail with `group_scope_unavailable` when there is no focused monitor or active workspace; they never fall back to another monitor or to all workspaces. Temporarily hidden app windows are included; scratchpad windows are not. Members are ordered by their earliest matching inclusion clause, then by process and window ID, and an exclusion always wins.

The result status is `resolved`, `no-match` when the complete snapshot matched nothing, or `incomplete` when a required fact such as a title, accessibility role, or [application profile](/config/settings-reference/#chrome-profiles) could not be read, an exclusion could not be evaluated, or a window closed during the snapshot. Incomplete results list each unresolved window with the clause and missing facts. A window whose exclusion cannot be evaluated is left out. Returned window IDs are session-scoped and only describe the moment of resolution, so they can be passed to actions such as [`window gather`](#window-gather) right away.

For groups with a `profile` clause, `inspect` shows the profile in its own column and `resolve` adds a `PROFILE` column to each window: the profile name and directory, `ambiguous:` with every profile that shares the window's label, or `unavailable:` with the reason (`profile-data-unavailable`, `window-title-unavailable`, or `unrecognized-window-title`).

Failures are typed: `unknown_group`, `invalid_group_name`, `invalid_group` (the definition has issues, which are included in the response), and `group_scope_unavailable`.

---

## Layout Recipes

Layout recipes are defined in [`layoutRecipes`](/config/settings-reference/#layoutrecipes). Each recipe names a saved window group and either gathers its members into one Niri column or summons them to the current workspace.

| Action | Description |
|--------|-------------|
| `window recipe list [--json]` | List recipes with their group, action, options, focus target, and definition issues |
| `window recipe apply <name>` | Resolve the recipe's group now, then gather or summon its windows and run the recipe's column and focus steps |

`apply` runs in order, and nothing changes until the first step:

1. Resolve the saved group in one snapshot. A `no-match` or `incomplete` result is refused (`group_no_match` or `group_incomplete`), with every member, unresolved and stale window listed.
2. For `focus = "mark"`, look up the mark. It must exist and be on a member, or the recipe is refused with `focus_unresolved`.
3. Run the action. `gatherColumn` passes the members, in group order, to [`window gather`](#window-gather) with reach `workspace` for an `activeWorkspace` group or `all` for an `allWorkspaces` group. Gather revalidates every window, so a window that closed or became ineligible after resolution refuses the whole recipe before anything changes. `summon` checks every member first, then moves the members on other workspaces with summon right, each to the right of the previous one, starting next to the focused window. Members already on the current workspace stay where they are.
4. Run the column width, full span, and tabbed steps on the gathered column, then the focus step. A step whose target already holds reports `unchanged`. Each step runs on its own after the gather, so if one fails, the gather or summon has already happened. The response then names the failed step, and the remaining steps are `skipped`.

The result has the `outcome` (`applied`, `unchanged`, `partial`, or `refused`), a `reason` when it did not fully apply, the group status, the target workspace, a status for each window by session-scoped ID (`moved`, `unchanged`, `refused` with the gather reason, `unresolved`, `stale`, `blocked`, `failed`, or `skipped`), and the status of each step.

Failures are typed: `unknown_recipe`, `invalid_recipe_name`, `invalid_recipe` (the definition and its issues are included), `group_no_match`, `group_incomplete`, `group_scope_unavailable`, `focus_unresolved`, `no_focused_window` for a summon with no focused window on the current workspace, the gather codes (`stale_window_id`, `ineligible_window`, `unsupported_layout`, `does_not_fit`, `workspace_state_conflict`, `not_found`), and `recipe_step_failed` for a partial apply. A recipe that was already applied returns `no_change` with `status: "ignored"`.

```bash
omniwmctl window recipe list
omniwmctl window recipe apply Research
omniwmctl window recipe apply "Bring browsers" --json
```

---

## Workspace Actions

```
omniwmctl workspace focus-name <name>
omniwmctl workspace move-to-monitor <workspace> <left|right|up|down> [--force]
omniwmctl workspace rename <workspace> <display-name>
```

| Action | Arguments | Description |
|--------|-----------|-------------|
| `focus-name` | `<name>` | Focus a workspace by raw workspace ID or unambiguous configured display name |
| `move-to-monitor` | `<workspace> <left\|right\|up\|down> [--force]` | Move a workspace to an adjacent monitor |
| `rename` | `<workspace> <display-name>` | Set or clear the workspace display name; an empty name restores the raw workspace ID. Returns `no_change` when the label already matches |

Numeric inputs are resolved as raw workspace IDs first. Display-name lookup is a convenience path and fails when multiple workspaces share the same display name. A display name containing a newline is rejected with `invalid_arguments`, and a name starting with `--` cannot be set from the CLI.

Monitor direction is resolved relative to the named workspace's current monitor. Moving a visible workspace transfers its visibility to the destination monitor, and the source monitor selects another eligible workspace. Moving an inactive workspace normally makes it visible on the destination while leaving the source monitor's visible workspace unchanged. If the destination's visible workspace is the current interaction workspace, the moved workspace is assigned there but remains inactive, preserving that interaction instead of replacing it. This action does not swap the two visible workspaces.

If the moved workspace owns the exact focused managed-window token and no incompatible focus transition is pending, that token follows the workspace without a new AX focus request. Otherwise, OmniWM preserves the interaction monitor and any non-managed focus. OmniWM rejects the move when native-fullscreen, macOS-hidden app, scratchpad, or pending focus state cannot be transferred safely.

Configured monitor assignment remains enforced unless `--force` is present. A forced move changes runtime placement without rewriting the workspace's persisted monitor configuration. The override lasts for the current OmniWM process and survives a transient disconnect and reconnect of the same output ID. It clears when the workspace returns to its configured home monitor, when configuration is reapplied, or when OmniWM restarts. If native fullscreen, a macOS-hidden app, a visible scratchpad, or an in-flight managed-focus transition makes rehoming unsafe, configuration reapply defers the clear until that state resolves. Configured workspace restore snapshots continue to prefer the Home Monitor. The flag may appear anywhere after `move-to-monitor`, although help and completion render the canonical trailing form.

---

## Shell Widgets

Push values from any script to Luau bar widgets, open a widget's popout, switch the shell profile or theme, or copy a widget into your shell folder to edit it. Widgets read values as `ctx.data.vars[key]` and re-render when they change. Values last until OmniWM quits; they are not saved.

```
omniwmctl shell set <key> <value...>
omniwmctl shell unset <key>
omniwmctl shell toggle <widget-or-drawer>
omniwmctl shell profile <name>
omniwmctl shell theme <name> [scheme]
omniwmctl shell eject <widget>
omniwmctl shell init <widget>
omniwmctl shell trigger <widget> <name> [value...]
```

| Action | Description |
|--------|-------------|
| `shell set <key> <value...>` | Set a string value; extra words are joined with spaces |
| `shell unset <key>` | Remove a value; a missing key returns `no_change` |
| `shell toggle <widget-or-drawer>` | Open or close the drawer of that name from `drawer.<id>` in `shell.luau`, or else the widget's popout on the focused display, under its bar slot, or at the top-right edge when the widget draws nothing in the bar. The island's root widget without a popout gets a `toggle` trigger with the focused display's ID instead. An unknown name returns `not_found` |
| `shell profile <name>` | Set `profile` in `~/.config/omniwm/shell/shell.luau`. The name is `default` or a folder inside the shell folder. A missing folder returns `not_found`; the current profile returns `no_change`. The profile keeps its own settings and theme |
| `shell theme <name> [scheme]` | Set the active profile's `profiles.<profile>.theme` in `~/.config/omniwm/shell/shell.luau`, or remove it when `<name>` is the profile's own theme. The name is `native` or a theme file in a `themes` folder of the shell folder, the active profile, `default/` or OmniWM's bundled themes. An unknown theme returns `not_found`; the current theme returns `no_change`. With `wallpaper`, a `scheme` such as `vibrant` also sets `profiles.<profile>.scheme`; a scheme with any other theme, or an unknown one, returns `invalid_arguments` |
| `shell eject <widget>` | Copy the widget the active profile uses into `~/.config/omniwm/shell/widgets/<widget>/` for an OmniWM-managed profile, or `~/.config/omniwm/shell/<profile>/widgets/<widget>/` for your own profile. A widget already at the destination returns `no_change` |
| `shell init <widget>` | Create a starter widget at `~/.config/omniwm/shell/<profile>/widgets/<widget>/init.luau`, where `<profile>` is the selected profile (for example `default` or `lake`). Names use letters, digits, `-` and `_`; an existing folder at that destination returns `no_change` |
| `shell trigger <widget> <name> [value...]` | Call the widget's `trigger(ctx, event)` with `event.name` and `event.value` on each instance it shows, then redraw it. A widget without a `trigger` function returns `not_found` |

Keys use ASCII letters, digits, `_`, `-` and `.`, up to 64 bytes. Values are limited to 4096 bytes and 64 keys; anything else returns `invalid_arguments`.
