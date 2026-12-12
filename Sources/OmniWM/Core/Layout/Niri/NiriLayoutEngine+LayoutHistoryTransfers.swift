// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
import Foundation

struct NiriDepartedColumnRestore {
    let workspaceId: WorkspaceDescriptor.ID
    let columnId: NodeId
    let departedTokens: [WindowToken]
    let beforeColumn: NiriLayoutSnapshot.Column
    let afterColumn: NiriLayoutSnapshot.Column
}

extension NiriLayoutEngine {
    func recordLayoutChanges(
        in mainWorkspaceId: WorkspaceDescriptor.ID,
        since before: [WorkspaceDescriptor.ID: NiriLayoutSnapshot],
        coveringEveryWorkspace: Bool,
        timing: NiriLayoutStepTiming? = nil
    ) {
        if !coveringEveryWorkspace, before.count == 1, let previous = before[mainWorkspaceId] {
            recordLayoutChange(in: mainWorkspaceId, since: previous, timing: timing)
            return
        }
        let origins = workspaceByToken(in: before)
        var afters: [WorkspaceDescriptor.ID: NiriLayoutSnapshot] = [:]
        for workspaceId in before.keys {
            afters[workspaceId] = layoutSnapshot(in: workspaceId, focused: nil)
        }
        if coveringEveryWorkspace {
            for workspaceId in states.keys where before[workspaceId] == nil {
                afters[workspaceId] = layoutSnapshot(in: workspaceId, focused: nil)
            }
        }
        let locations = workspaceByToken(in: afters)
        for (workspaceId, after) in afters {
            let previous = before[workspaceId] ?? .empty
            var arrived: [WindowToken] = []
            after.columns.forEach { column in
                for token in column.windows where origins[token].map({ $0 != workspaceId }) ?? false {
                    arrived.append(token)
                }
            }
            let departedTokens = previous.columns.flatMap(\.windows).filter {
                locations[$0].map { $0 != workspaceId } ?? false
            }
            guard !arrived.isEmpty || !departedTokens.isEmpty else {
                if workspaceId == mainWorkspaceId, !after.hasSameLayout(as: previous) {
                    ensureState(for: workspaceId).layoutHistory.record(previous, after: after, timing: timing)
                }
                continue
            }
            var entry = previous
            entry.away = Dictionary(grouping: arrived) { origins[$0]! }.compactMap { origin, tokens in
                before[origin].map { NiriLayoutAway(workspaceId: origin, tokens: tokens, snapshot: $0) }
            }
            entry.departedRestores = departedTokens.isEmpty ? [] : departedColumnRestores(
                departedTokens: departedTokens, before: before, after: afters, excluding: workspaceId
            )
            ensureState(for: workspaceId).layoutHistory.record(entry, after: after, timing: timing)
        }
    }

    private func workspaceByToken(
        in snapshots: [WorkspaceDescriptor.ID: NiriLayoutSnapshot]
    ) -> [WindowToken: WorkspaceDescriptor.ID] {
        snapshots.reduce(into: [:]) { workspaces, item in
            item.value.columns.forEach { column in
                for token in column.windows {
                    workspaces[token] = item.key
                }
            }
        }
    }

    func workspaceHolding(_ token: WindowToken) -> WorkspaceDescriptor.ID? {
        states.first { $0.value.nodesByToken[token] != nil }?.key
    }

    func peekLayoutHistory(
        _ direction: NiriLayoutHistoryDirection,
        in workspaceId: WorkspaceDescriptor.ID
    ) -> NiriLayoutSnapshot? {
        states[workspaceId]?.layoutHistory.last(direction)
    }

    func layoutHistoryTransfers(
        _ entry: NiriLayoutSnapshot,
        in workspaceId: WorkspaceDescriptor.ID
    ) -> NiriLayoutTransfers {
        let here = Set(root(for: workspaceId)?.allWindows.map(\.token) ?? [])
        return NiriLayoutTransfers(
            bringIn: entry.columns.flatMap(\.windows).compactMap { token in
                guard !here.contains(token), let from = workspaceHolding(token), from != workspaceId else { return nil }
                return (token, from)
            },
            sendAway: entry.away.compactMap { away in
                let tokens = away.tokens.filter(here.contains)
                return tokens.isEmpty
                    ? nil
                    : NiriLayoutAway(workspaceId: away.workspaceId, tokens: tokens, snapshot: away.snapshot)
            }
        )
    }

    func awayParts(for bringIn: [(token: WindowToken, from: WorkspaceDescriptor.ID)]) -> [NiriLayoutAway] {
        Dictionary(grouping: bringIn, by: \.from).compactMap { from, items in
            layoutSnapshot(in: from, focused: nil).map {
                NiriLayoutAway(workspaceId: from, tokens: items.map(\.token), snapshot: $0)
            }
        }
    }

    func restoreAwayColumns(_ away: NiriLayoutAway, in workspaceId: WorkspaceDescriptor.ID) {
        guard let workspace = states[workspaceId] else { return }
        let windows = Dictionary(
            workspace.root.allWindows.map { ($0.token, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        restoreAwayColumns(away, in: workspace, windows: windows)
    }

    func restoreAwayColumns(
        _ away: NiriLayoutAway,
        in workspaceId: WorkspaceDescriptor.ID,
        arrivals: borrowing [NiriWindow]
    ) {
        let workspace = ensureState(for: workspaceId)
        guard !arrivals.isEmpty else { return restoreAwayColumns(away, in: workspaceId) }
        let root = workspace.root
        var windows = Dictionary(root.allWindows.map { ($0.token, $0) }, uniquingKeysWith: { first, _ in first })
        for index in arrivals.indices { windows[arrivals[index].token] = arrivals[index] }
        restoreAwayColumns(away, in: workspace, windows: consume windows)
        for index in arrivals.indices where arrivals[index].parent?.parent === root {
            workspace.index(arrivals[index])
        }
    }

    private func restoreAwayColumns(
        _ away: NiriLayoutAway,
        in workspace: NiriWorkspaceState,
        windows: consuming [WindowToken: NiriWindow]
    ) {
        let availableWindows = consume windows
        let moved = Set(away.tokens)
        let saved = away.snapshot.columns
        let root = workspace.root
        for (index, column) in saved.enumerated() {
            let returning = column.windows.filter(moved.contains).compactMap { availableWindows[$0] }
            guard !returning.isEmpty else { continue }
            let stayed = column.windows.lazy.filter { !moved.contains($0) }.compactMap { availableWindows[$0] }
            let hostColumn = stayed.first?.parent as? NiriContainer
            let container = hostColumn ?? NiriContainer()
            let preservedActiveWindow = hostColumn == nil ? nil : container.activeWindow
            if hostColumn == nil {
                for (position, window) in returning.enumerated()
                    where window.parent !== container
                    || container.children.firstIndex(where: { $0 === window }) != position
                {
                    container.insertChild(window, at: position)
                }
                removeEmptiedNonPlaceholderColumns(in: root)
                root.insertChild(
                    container,
                    at: awayColumnIndex(index, in: root, saved: saved, moved: moved, windows: availableWindows)
                )
                column.sizing.restore(to: container, engine: self)
                container.displayMode = column.displayMode
                container.setActiveTileIdx(column.activeTile)
            } else {
                insertReturningAwayWindows(
                    savedTokens: column.windows,
                    moved: moved,
                    into: container,
                    windows: availableWindows
                )
                restoreReturningAwayWindows(returning, in: container, saved: column, active: preservedActiveWindow)
            }
            updateTabbedColumnVisibility(column: container)
        }
        removeEmptiedNonPlaceholderColumns(in: root)
        restoreAwayManualFittedSizing(from: away.snapshot, in: workspace)
    }

    private func insertReturningAwayWindows(
        savedTokens: [WindowToken],
        moved: Set<WindowToken>,
        into container: NiriContainer,
        windows availableWindows: [WindowToken: NiriWindow]
    ) {
        var placed = Set(container.windowNodes.map(\.token).filter { !moved.contains($0) })
        for (savedIndex, token) in savedTokens.enumerated()
            where moved.contains(token)
        {
            guard let window = availableWindows[token], window.parent !== container else { continue }
            let targetIndex = awayWindowIndex(
                savedIndex, in: container, savedTokens: savedTokens, moved: moved, placed: placed
            )
            container.insertChild(window, at: targetIndex)
            placed.insert(token)
        }
    }

    private func awayWindowIndex(
        _ index: Int,
        in container: NiriContainer,
        savedTokens: [WindowToken],
        moved: Set<WindowToken>,
        placed: Set<WindowToken>
    ) -> Int {
        let current = container.windowNodes
        func position(of token: WindowToken) -> Int? {
            current.firstIndex { $0.token == token }
        }
        if let previous = savedTokens[..<index].reversed().lazy
            .filter({ placed.contains($0) })
            .compactMap(position)
            .first
        {
            return previous + 1
        }
        if let next = savedTokens[(index + 1)...].lazy
            .filter({ !moved.contains($0) })
            .compactMap(position)
            .first
        {
            return next
        }
        return min(index, current.count)
    }

    private func restoreReturningAwayWindows(
        _ returning: [NiriWindow],
        in container: NiriContainer,
        saved: NiriLayoutSnapshot.Column,
        active preservedActiveWindow: NiriWindow?
    ) {
        for window in returning {
            saved.sizing.windows[window.token]?.restore(window, engine: self)
        }
        if let preservedActiveWindow,
           let preservedIndex = container.windowNodes.firstIndex(where: { $0 === preservedActiveWindow })
        {
            container.setActiveTileIdx(preservedIndex)
        }
    }

    private func removeEmptiedNonPlaceholderColumns(in root: NiriRoot) {
        for emptied in root.columns
            where emptied.windowNodes.isEmpty && !emptied.isLiveDropSpace && !emptied.isLiveHomeSpot
        {
            emptied.remove()
        }
    }

    private func restoreAwayManualFittedSizing(
        from snapshot: NiriLayoutSnapshot,
        in workspace: NiriWorkspaceState
    ) {
        guard snapshot.manualWidthColumnCount != nil || snapshot.manualHeightColumnCount != nil,
              workspace.shrinkToFitColumnIds.isEmpty
        else { return }
        let restoredColumns = workspace.root.columns.filter { !$0.windowNodes.isEmpty }
        guard hasMatchingUnmodifiedAwayColumns(restoredColumns, comparedTo: snapshot.columns) else { return }
        let pairs = Array(zip(restoredColumns, snapshot.columns))
        restoreManualPrimarySpanFitAxis(
            .horizontal, savedCount: snapshot.manualWidthColumnCount, in: workspace, pairs: pairs
        )
        restoreManualPrimarySpanFitAxis(
            .vertical, savedCount: snapshot.manualHeightColumnCount, in: workspace, pairs: pairs
        )
    }

    private func restoreManualPrimarySpanFitAxis(
        _ orientation: Monitor.Orientation,
        savedCount: Int?,
        in workspace: NiriWorkspaceState,
        pairs: [(NiriContainer, NiriLayoutSnapshot.Column)]
    ) {
        guard let savedCount else { return }
        switch orientation {
        case .horizontal:
            guard workspace.manualWidthColumnCount == nil || workspace.manualWidthColumnCount == savedCount else {
                return
            }
            workspace.manualWidthColumnCount = savedCount
            for (column, saved) in pairs {
                column.fittedWidth = saved.sizing.fittedWidth
                column.cachedWidth = 0
            }
        case .vertical:
            guard workspace.manualHeightColumnCount == nil || workspace.manualHeightColumnCount == savedCount else {
                return
            }
            workspace.manualHeightColumnCount = savedCount
            for (column, saved) in pairs {
                column.fittedHeight = saved.sizing.fittedHeight
                column.cachedHeight = 0
            }
        }
    }

    private func hasMatchingUnmodifiedAwayColumns(
        _ restoredColumns: [NiriContainer],
        comparedTo savedColumns: [NiriLayoutSnapshot.Column]
    ) -> Bool {
        guard restoredColumns.count == savedColumns.count else { return false }
        return zip(restoredColumns, savedColumns).allSatisfy { column, saved in
            column.windowNodes.map(\.token) == saved.windows
                && column.displayMode == saved.displayMode
                && hasUnmodifiedContainerSizing(column, comparedTo: saved.sizing.sizing)
        }
    }

    private func hasUnmodifiedContainerSizing(
        _ column: NiriContainer,
        comparedTo saved: NiriContainerSizingState
    ) -> Bool {
        column.width == saved.width
            && column.presetWidthIdx == saved.presetWidthIndex
            && column.isFullWidth == saved.isFullWidth
            && column.savedWidth == saved.savedWidth
            && column.height == saved.height
            && column.isFullHeight == saved.isFullHeight
            && column.savedHeight == saved.savedHeight
    }

    private func awayColumnIndex(
        _ index: Int,
        in root: NiriRoot,
        saved: [NiriLayoutSnapshot.Column],
        moved: Set<WindowToken>,
        windows: [WindowToken: NiriWindow]
    ) -> Int {
        let current = root.columns
        func position(of column: NiriLayoutSnapshot.Column, placed: Bool) -> Int? {
            column.windows.lazy
                .filter { placed || !moved.contains($0) }
                .compactMap { windows[$0]?.parent as? NiriContainer }
                .compactMap { host in current.firstIndex { $0 === host } }
                .first
        }
        if let previous = saved[..<index].reversed().lazy.compactMap({ position(of: $0, placed: true) }).first {
            return previous + 1
        }
        if let next = saved[(index + 1)...].lazy.compactMap({ position(of: $0, placed: false) }).first {
            return next
        }
        return min(index, current.count)
    }

    func departedColumnRestores(
        departedTokens: [WindowToken],
        before: [WorkspaceDescriptor.ID: NiriLayoutSnapshot],
        after: [WorkspaceDescriptor.ID: NiriLayoutSnapshot],
        excluding sourceWorkspaceId: WorkspaceDescriptor.ID
    ) -> [NiriDepartedColumnRestore] {
        var tokensByDestination: [WorkspaceDescriptor.ID: Set<WindowToken>] = [:]
        for (workspaceId, snapshot) in after where workspaceId != sourceWorkspaceId {
            let present = Set(snapshot.columns.flatMap(\.windows))
            let matched = Set(departedTokens.filter(present.contains))
            if !matched.isEmpty { tokensByDestination[workspaceId] = matched }
        }
        var restores: [NiriDepartedColumnRestore] = []
        for (workspaceId, movedSet) in tokensByDestination {
            guard let beforeSnap = before[workspaceId], let afterSnap = after[workspaceId] else { continue }
            for afterCol in afterSnap.columns {
                let arrivedHere = afterCol.windows.filter(movedSet.contains)
                let survivors = afterCol.windows.filter { !movedSet.contains($0) }
                guard !arrivedHere.isEmpty, !survivors.isEmpty,
                      let beforeCol = beforeSnap.columns.first(where: {
                          $0.id == afterCol.id && $0.windows == survivors
                      }),
                      hasModifiedJoinedColumn(beforeCol, comparedTo: afterCol, survivors: survivors)
                else { continue }
                restores.append(NiriDepartedColumnRestore(
                    workspaceId: workspaceId,
                    columnId: afterCol.id,
                    departedTokens: arrivedHere,
                    beforeColumn: beforeCol,
                    afterColumn: afterCol
                ))
            }
        }
        return restores
    }

    private func hasModifiedJoinedColumn(
        _ beforeCol: NiriLayoutSnapshot.Column,
        comparedTo afterCol: NiriLayoutSnapshot.Column,
        survivors: [WindowToken]
    ) -> Bool {
        beforeCol.displayMode != afterCol.displayMode
            || beforeCol.sizing.sizing != afterCol.sizing.sizing
            || beforeCol.sizing.fittedWidth != afterCol.sizing.fittedWidth
            || beforeCol.sizing.fittedHeight != afterCol.sizing.fittedHeight
            || survivors.contains { beforeCol.sizing.windows[$0] != afterCol.sizing.windows[$0] }
    }

    func eligibleDepartedColumnRestores(
        _ restores: [NiriDepartedColumnRestore],
        movingFrom sourceTokensByWorkspace: [WorkspaceDescriptor.ID: Set<WindowToken>]
    ) -> [NiriDepartedColumnRestore] {
        restores.filter { restore in
            let moving = sourceTokensByWorkspace[restore.workspaceId] ?? []
            guard !moving.isEmpty,
                  restore.departedTokens.allSatisfy(moving.contains),
                  let col = root(for: restore.workspaceId)?.columns.first(where: { $0.id == restore.columnId }),
                  col.windowNodes.map(\.token) == restore.afterColumn.windows,
                  col.displayMode == restore.afterColumn.displayMode,
                  hasUnmodifiedContainerSizing(col, comparedTo: restore.afterColumn.sizing.sizing)
            else { return false }
            let departedSet = Set(restore.departedTokens)
            return col.windowNodes
                .filter { !departedSet.contains($0.token) }
                .allSatisfy { NiriWindowSpans($0, in: col) == restore.afterColumn.sizing.windows[$0.token] }
        }
    }

    func applyDepartedColumnRestores(_ restores: [NiriDepartedColumnRestore]) {
        for restore in restores {
            guard let col = root(for: restore.workspaceId)?.columns.first(where: { $0.id == restore.columnId }),
                  col.windowNodes.map(\.token) == restore.beforeColumn.windows
            else { continue }
            restore.beforeColumn.sizing.restore(to: col, engine: self)
            col.displayMode = restore.beforeColumn.displayMode
            col.setActiveTileIdx(restore.beforeColumn.activeTile)
            updateTabbedColumnVisibility(column: col)
        }
    }

    func commitTransferredLayoutHistoryStep(
        _ direction: NiriLayoutHistoryDirection,
        in workspaceId: WorkspaceDescriptor.ID,
        inverse: NiriLayoutSnapshot,
        awayRestores: [NiriLayoutAway],
        departedRestores: [NiriDepartedColumnRestore] = []
    ) -> NiriLayoutHistoryStep? {
        let workspace = ensureState(for: workspaceId)
        guard let entry = workspace.layoutHistory.pop(direction) else { return nil }
        for away in awayRestores {
            restoreAwayColumns(away, in: away.workspaceId)
        }
        applyDepartedColumnRestores(departedRestores)
        if !entry.columns.isEmpty {
            restoreLayoutSnapshot(entry, in: workspaceId)
        }
        workspace.layoutHistory.pushOpposite(of: direction, inverse)
        let present = Set(root(for: workspaceId)?.allWindows.map(\.token) ?? [])
        return NiriLayoutHistoryStep(focused: entry.focused.flatMap { present.contains($0) ? $0 : nil })
    }
}
