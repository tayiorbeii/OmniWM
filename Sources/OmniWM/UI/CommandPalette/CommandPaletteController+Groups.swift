// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Observation

@MainActor
@Observable
final class CommandPaletteGroupBrowser {
    private(set) var items: [CommandPaletteGroupItem] = []
    private(set) var resolution: CommandPaletteGroupResolution?

    func load(_ catalog: SavedWindowGroupCatalog) {
        items = catalog.entries.enumerated().map { index, entry in
            CommandPaletteGroupItem(id: index, group: entry.group, issues: entry.issues)
        }
        resolution = nil
    }

    func record(_ resolution: CommandPaletteGroupResolution) {
        self.resolution = resolution
    }

    func clear() {
        items = []
        resolution = nil
    }
}

@MainActor
extension CommandPaletteController {
    var filteredGroupItems: [CommandPaletteGroupItem] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return groupBrowser.items }
        return groupBrowser.items.filter { $0.group.name.localizedCaseInsensitiveContains(query) }
    }

    var selectedGroupItem: CommandPaletteGroupItem? {
        guard case let .group(id)? = selectedItemID else { return nil }
        return groupBrowser.items.first { $0.id == id }
    }

    var selectedGroupResolution: CommandPaletteGroupResolution? {
        guard let resolution = groupBrowser.resolution,
              selectedItemID == .group(resolution.itemID)
        else {
            return nil
        }
        return resolution
    }

    func refreshGroupItems() {
        if let wmController {
            groupBrowser.load(wmController.savedWindowGroupCatalog)
        } else {
            groupBrowser.clear()
        }
        updateSelectionAfterFilterChange()
    }

    func resolveSelectedGroup() {
        guard let wmController, let item = selectedGroupItem else { return }
        let reader = environment.savedWindowGroupReader(wmController)
        let outcome = resolveGroup(item.group, controller: wmController, reader: reader)
        let resolution = try? outcome.get()
        func window(
            _ resolved: some SavedWindowGroupResolvedWindow,
            _ unresolvedClauses: [SavedWindowGroupUnresolvedClause]
        ) -> CommandPaletteGroupWindow {
            let token = resolved.token
            let workspaceName = wmController.workspaceManager.descriptor(for: resolved.workspaceId).map {
                wmController.settings.workspaces.displayName(for: $0.name)
            }
            return CommandPaletteGroupWindow(
                id: token,
                appName: resolved.application.name ?? "PID \(token.pid)",
                bundleIdentifier: resolved.application.bundleId,
                title: SavedWindowGroupResolution.displayTitle(token, captured: resolved.title),
                workspaceName: workspaceName ?? "",
                isAppHidden: resolved.isAppHidden,
                unresolvedClauses: unresolvedClauses,
                profile: resolved.profile
            )
        }
        groupBrowser.record(CommandPaletteGroupResolution(
            itemID: item.id,
            outcome: outcome,
            members: resolution?.members.map {
                window($0, $0.unresolvedClauses)
            } ?? [],
            unresolved: resolution?.unresolved.map {
                window($0, $0.clauses)
            } ?? []
        ))
    }

    func groupRows(into data: inout ShellCommandPaletteData, limit: Float) {
        let items = filteredGroupItems
        let selectedID: Int? = if case let .group(id)? = selectedItemID { id } else { nil }
        var rows: [ShellCommandPaletteData.Row] = []
        var selectedIndex: Int?
        for item in items {
            var row = Self.groupRow(item, key: shellRowKey(.group(item.id)))
            if item.id == selectedID {
                row.selected = true
                row.hint = selectedGroupResolution == nil ? "Resolve" : "Resolve again"
                row.hintShortcut = "↩"
                selectedIndex = rows.count
            }
            rows.append(row)
            if item.id == selectedID, let resolution = selectedGroupResolution {
                rows += Self.groupDetailRows(item, resolution: resolution)
            }
        }
        let range = sliceRows(ids: rows.map(\.id), selectedIndex: selectedIndex, limit: limit, into: &data)
        data.rows.append(contentsOf: rows[range])
    }

    private static func groupRow(_ item: CommandPaletteGroupItem, key: String) -> ShellCommandPaletteData.Row {
        let group = item.group
        var badges: [ShellCommandPaletteData.Badge] = []
        if !item.issues.isEmpty {
            badges.append(.init(text: "Invalid definition", tone: .danger, symbol: "exclamationmark.triangle.fill"))
        }
        badges.append(.init(
            text: CommandPalettePresentation.groupScopeDescription(group.scope),
            tone: .neutral,
            symbol: nil
        ))
        return ShellCommandPaletteData.Row(
            id: key,
            kind: .command,
            title: group.name,
            subtitle: CommandPalettePresentation.groupClauseSummary(group),
            icon: .init(app: nil, pid: nil, symbol: CommandPaletteMode.groups.symbolName),
            badges: badges,
            marks: [],
            hint: nil,
            hintShortcut: nil,
            selected: false,
            enabled: true
        )
    }

    private static func groupDetailRows(
        _ item: CommandPaletteGroupItem,
        resolution: CommandPaletteGroupResolution
    ) -> [ShellCommandPaletteData.Row] {
        let prefix = "group-\(item.id)-"
        var rows = [heading(prefix + "matchers", "Matchers")]
        for (kind, matchers) in [
            (SavedWindowGroupClauseRef.Kind.include, item.group.include),
            (.exclude, item.group.exclude)
        ] {
            for (index, matcher) in matchers.enumerated() {
                let clause = SavedWindowGroupClauseRef(kind: kind, index: index)
                rows.append(detail(
                    prefix + "\(kind.rawValue)-\(index)",
                    title: CommandPalettePresentation.groupMatcherDescription(matcher),
                    subtitle: CommandPalettePresentation.groupClauseLabel(clause),
                    symbol: kind == .include ? "plus.circle" : "minus.circle"
                ))
            }
        }
        for (index, issue) in item.issues.enumerated() {
            rows.append(detail(
                prefix + "issue-\(index)",
                title: CommandPalettePresentation.groupIssueDescription(issue),
                subtitle: "Definition issue",
                symbol: "exclamationmark.triangle"
            ))
        }
        rows.append(heading(prefix + "status", CommandPalettePresentation.groupResolutionSummary(resolution.outcome)))
        rows += resolution.members.map { windowRow(prefix + "member-", $0) }
        if !resolution.unresolved.isEmpty {
            rows.append(heading(prefix + "unresolved", "Unresolved"))
            rows += resolution.unresolved.map { windowRow(prefix + "unresolved-", $0) }
        }
        return rows
    }

    private static func heading(_ id: String, _ title: String) -> ShellCommandPaletteData.Row {
        ShellCommandPaletteData.Row(
            id: id,
            kind: .heading,
            title: title,
            subtitle: "",
            icon: .init(app: nil, pid: nil, symbol: nil),
            badges: [],
            marks: [],
            hint: nil,
            hintShortcut: nil,
            selected: false,
            enabled: false
        )
    }

    private static func detail(
        _ id: String,
        title: String,
        subtitle: String,
        symbol: String
    ) -> ShellCommandPaletteData.Row {
        ShellCommandPaletteData.Row(
            id: id,
            kind: .command,
            title: title,
            subtitle: subtitle,
            icon: .init(app: nil, pid: nil, symbol: symbol),
            badges: [],
            marks: [],
            hint: nil,
            hintShortcut: nil,
            selected: false,
            enabled: false
        )
    }

    private static func windowRow(_ prefix: String, _ window: CommandPaletteGroupWindow) -> ShellCommandPaletteData
        .Row
    {
        var badges: [ShellCommandPaletteData.Badge] = []
        if window.isAppHidden {
            badges.append(.init(text: "App hidden", tone: .danger, symbol: "eye.slash.fill"))
        }
        if !window.workspaceName.isEmpty {
            badges.append(.init(text: window.workspaceName, tone: .neutral, symbol: nil))
        }
        let missing = CommandPalettePresentation.groupMissingFactsDescription(window.unresolvedClauses)
        let subtitle = [
            window.appName,
            CommandPalettePresentation.groupProfileDescription(window.profile),
            missing.isEmpty ? nil : missing
        ].compactMap(\.self).joined(separator: " · ")
        return ShellCommandPaletteData.Row(
            id: prefix + shellRowID(window.id),
            kind: .window,
            title: window.title ?? window.appName,
            subtitle: subtitle,
            icon: .init(app: window.bundleIdentifier, pid: window.id.pid, symbol: nil),
            badges: badges,
            marks: [],
            hint: nil,
            hintShortcut: nil,
            selected: false,
            enabled: false
        )
    }

    private func resolveGroup(
        _ group: SavedWindowGroup,
        controller: WMController,
        reader: SavedWindowGroupSnapshotReader
    ) -> Result<SavedWindowGroupResolution, SavedWindowGroupQueryFailure> {
        guard let entry = controller.savedWindowGroupCatalog.entries.first(where: {
            $0.group.id == group.id && $0.group.name == group.name
        }) else {
            return .failure(.unknownGroup)
        }
        guard let compiled = entry.compiled else { return .failure(.invalidDefinition(entry.issues)) }
        return controller.resolveSavedWindowGroup(compiled, reader: reader).mapError { .scopeUnavailable($0) }
    }
}
