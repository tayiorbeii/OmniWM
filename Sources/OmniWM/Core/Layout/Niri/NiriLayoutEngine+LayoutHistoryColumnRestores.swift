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

struct NiriStepColumnRestores {
    var departed: [NiriDepartedColumnRestore] = []
    var rejoin: [NiriDepartedColumnRestore] = []
}

extension NiriLayoutEngine {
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
            restores.append(contentsOf: departedColumnRestores(
                in: workspaceId,
                movedSet: movedSet,
                beforeSnap: beforeSnap,
                afterSnap: afterSnap
            ))
        }
        return restores
    }

    func prepareTransferredColumnRestores(
        entry: NiriLayoutSnapshot,
        transfers: NiriLayoutTransfers,
        inverse: inout NiriLayoutSnapshot
    ) -> NiriStepColumnRestores {
        let bringInByOrigin = Dictionary(grouping: transfers.bringIn, by: \.from)
            .mapValues { Set($0.map(\.token)) }
        let departed = eligibleDepartedColumnRestores(entry.departedRestores, movingFrom: bringInByOrigin)
        let sendAwayByDest = Dictionary(
            transfers.sendAway.map { ($0.workspaceId, Set($0.tokens)) },
            uniquingKeysWith: { $0.union($1) }
        )
        let rejoin = eligibleAwayColumnRestores(
            transfers.sendAway,
            sendingTokensByWorkspace: sendAwayByDest
        )
        if !departed.isEmpty {
            inverse.away = attachingColumnRestores(departed, to: inverse.away)
        }
        if !rejoin.isEmpty {
            inverse.departedRestores = rejoin
        }
        return NiriStepColumnRestores(departed: departed, rejoin: rejoin)
    }

    func eligibleDepartedColumnRestores(
        _ restores: [NiriDepartedColumnRestore],
        movingFrom sourceTokensByWorkspace: [WorkspaceDescriptor.ID: Set<WindowToken>]
    ) -> [NiriDepartedColumnRestore] {
        eligibleColumnRestores(
            restores,
            tokensByWorkspace: sourceTokensByWorkspace,
            ignoringDepartedTokens: true,
            expectedColumn: \.afterColumn
        )
    }

    func eligibleAwayColumnRestores(
        _ awayRestores: [NiriLayoutAway],
        sendingTokensByWorkspace: [WorkspaceDescriptor.ID: Set<WindowToken>]
    ) -> [NiriDepartedColumnRestore] {
        let restores = awayRestores.flatMap(\.columnRestores)
        guard !restores.isEmpty else { return [] }
        return eligibleColumnRestores(
            restores,
            tokensByWorkspace: sendingTokensByWorkspace,
            ignoringDepartedTokens: false,
            expectedColumn: \.beforeColumn
        )
    }

    func attachingColumnRestores(
        _ restores: [NiriDepartedColumnRestore],
        to awayList: [NiriLayoutAway]
    ) -> [NiriLayoutAway] {
        guard !restores.isEmpty else { return awayList }
        let grouped = Dictionary(grouping: restores, by: \.workspaceId)
        return awayList.map { away in
            var updated = away
            if let matched = grouped[away.workspaceId] {
                let present = Set(away.tokens)
                updated.columnRestores = matched.filter { $0.departedTokens.allSatisfy(present.contains) }
            }
            return updated
        }
    }

    func applyStepColumnRestores(_ restores: NiriStepColumnRestores) {
        applyDepartedColumnRestores(restores.departed)
        applyRejoinedColumnRestores(restores.rejoin)
    }

    func applyDepartedColumnRestores(_ restores: [NiriDepartedColumnRestore]) {
        applyColumnRestores(restores, targetColumn: \.beforeColumn)
    }

    func applyRejoinedColumnRestores(_ restores: [NiriDepartedColumnRestore]) {
        applyColumnRestores(restores, targetColumn: \.afterColumn)
    }

    func visibleRestoredWindow(
        for window: NiriWindow,
        in workspaceId: WorkspaceDescriptor.ID,
        isExcluded: (WindowToken) -> Bool = { _ in false }
    ) -> NiriWindow? {
        guard let column = findColumn(containing: window, in: workspaceId) else {
            return (isExcludedFromProjection(window.token, in: workspaceId) || isExcluded(window.token))
                ? nil : window
        }
        if column.displayMode == .tabbed {
            let windows = projectedWindows(in: column, workspaceId: workspaceId)
                .filter { !isExcluded($0.token) }
            guard !windows.isEmpty, let durableIndex = columnIndex(of: column, in: workspaceId) else {
                return nil
            }
            return projectedActiveWindow(
                in: NiriProjectedColumn(column: column, windows: windows, durableIndex: durableIndex)
            )
        }
        return (isExcludedFromProjection(window.token, in: workspaceId) || isExcluded(window.token))
            ? nil : window
    }

    func validateVisibleSelection(
        _ selectedNodeId: NodeId?,
        in workspaceId: WorkspaceDescriptor.ID,
        isExcluded: (WindowToken) -> Bool = { _ in false }
    ) -> NodeId? {
        if let selectedNodeId,
           let window = findNode(by: selectedNodeId, in: workspaceId) as? NiriWindow,
           let visible = visibleRestoredWindow(for: window, in: workspaceId, isExcluded: isExcluded)
        {
            return visible.id
        }
        for projected in projectedColumns(in: workspaceId) {
            let eligible = projected.windows.filter { !isExcluded($0.token) }
            guard !eligible.isEmpty else { continue }
            let filtered = NiriProjectedColumn(
                column: projected.column,
                windows: eligible,
                durableIndex: projected.durableIndex
            )
            if let fallback = projectedActiveWindow(in: filtered) ?? eligible.first {
                return fallback.id
            }
        }
        return nil
    }

    func resolvedRestoredActiveTileIdx(
        for savedColumn: NiriLayoutSnapshot.Column,
        in container: NiriContainer
    ) -> Int {
        let nodes = container.windowNodes
        guard !nodes.isEmpty else { return 0 }
        if savedColumn.windows.indices.contains(savedColumn.activeTile) {
            let savedActiveToken = savedColumn.windows[savedColumn.activeTile]
            if let matchingIndex = nodes.firstIndex(where: { $0.token == savedActiveToken }) {
                return matchingIndex
            }
        }
        return savedColumn.activeTile.clamped(to: 0 ... nodes.count - 1)
    }

    func tabbedActiveTokens(in snapshot: NiriLayoutSnapshot) -> [NodeId: WindowToken] {
        snapshot.columns.reduce(into: [:]) { tokens, column in
            if let token = activeToken(of: column) {
                tokens[column.id] = token
            }
        }
    }

    func tabbedActiveTokens(in workspaceId: WorkspaceDescriptor.ID) -> [NodeId: WindowToken] {
        guard let columns = root(for: workspaceId)?.columns else { return [:] }
        return columns.reduce(into: [:]) { tokens, column in
            if let token = activeToken(of: column) {
                tokens[column.id] = token
            }
        }
    }

    func attachingPostDepartureActiveTokens(to awayList: [NiriLayoutAway]) -> [NiriLayoutAway] {
        awayList.map { away in
            var updated = away
            updated.postDepartureActiveTokens = tabbedActiveTokens(in: away.workspaceId)
            return updated
        }
    }

    private func departedColumnRestores(
        in workspaceId: WorkspaceDescriptor.ID,
        movedSet: Set<WindowToken>,
        beforeSnap: NiriLayoutSnapshot,
        afterSnap: NiriLayoutSnapshot
    ) -> [NiriDepartedColumnRestore] {
        afterSnap.columns.compactMap { afterCol in
            let arrivedHere = afterCol.windows.filter(movedSet.contains)
            let survivors = afterCol.windows.filter { !movedSet.contains($0) }
            guard !arrivedHere.isEmpty, !survivors.isEmpty,
                  let beforeCol = beforeSnap.columns.first(where: {
                      $0.id == afterCol.id && $0.windows == survivors
                  }),
                  hasModifiedJoinedColumn(beforeCol, comparedTo: afterCol, survivors: survivors)
            else { return nil }
            return NiriDepartedColumnRestore(
                workspaceId: workspaceId,
                columnId: afterCol.id,
                departedTokens: arrivedHere,
                beforeColumn: beforeCol,
                afterColumn: afterCol
            )
        }
    }

    private func eligibleColumnRestores(
        _ restores: [NiriDepartedColumnRestore],
        tokensByWorkspace: [WorkspaceDescriptor.ID: Set<WindowToken>],
        ignoringDepartedTokens: Bool,
        expectedColumn: (NiriDepartedColumnRestore) -> NiriLayoutSnapshot.Column
    ) -> [NiriDepartedColumnRestore] {
        restores.filter { restore in
            let tokens = tokensByWorkspace[restore.workspaceId] ?? []
            guard !tokens.isEmpty,
                  restore.departedTokens.allSatisfy(tokens.contains),
                  let col = root(for: restore.workspaceId)?.columns.first(where: { $0.id == restore.columnId })
            else { return false }
            return columnMatchesSnapshot(
                col,
                comparedTo: expectedColumn(restore),
                ignoringTokens: ignoringDepartedTokens ? Set(restore.departedTokens) : []
            )
        }
    }

    private func applyColumnRestores(
        _ restores: [NiriDepartedColumnRestore],
        targetColumn: (NiriDepartedColumnRestore) -> NiriLayoutSnapshot.Column
    ) {
        for restore in restores {
            let target = targetColumn(restore)
            guard let col = root(for: restore.workspaceId)?.columns.first(where: { $0.id == restore.columnId }),
                  col.windowNodes.map(\.token) == target.windows
            else { continue }
            target.sizing.restore(to: col, engine: self)
            col.displayMode = target.displayMode
            col.setActiveTileIdx(target.activeTile)
            updateTabbedColumnVisibility(column: col)
        }
    }

    private func hasModifiedJoinedColumn(
        _ beforeCol: NiriLayoutSnapshot.Column,
        comparedTo afterCol: NiriLayoutSnapshot.Column,
        survivors: [WindowToken]
    ) -> Bool {
        beforeCol.displayMode != afterCol.displayMode
            || activeToken(of: beforeCol) != activeToken(of: afterCol)
            || beforeCol.sizing.sizing != afterCol.sizing.sizing
            || !optionalSpansMatch(beforeCol.sizing.fittedWidth, afterCol.sizing.fittedWidth)
            || !optionalSpansMatch(beforeCol.sizing.fittedHeight, afterCol.sizing.fittedHeight)
            || survivors.contains { beforeCol.sizing.windows[$0] != afterCol.sizing.windows[$0] }
    }

    private func columnMatchesSnapshot(
        _ column: NiriContainer,
        comparedTo saved: NiriLayoutSnapshot.Column,
        ignoringTokens ignored: Set<WindowToken>
    ) -> Bool {
        column.windowNodes.map(\.token) == saved.windows
            && column.displayMode == saved.displayMode
            && activeToken(of: column) == activeToken(of: saved)
            && hasUnmodifiedContainerSizing(column, comparedTo: saved.sizing.sizing)
            && optionalSpansMatch(column.fittedWidth, saved.sizing.fittedWidth)
            && optionalSpansMatch(column.fittedHeight, saved.sizing.fittedHeight)
            && column.windowNodes
            .filter { !ignored.contains($0.token) }
            .allSatisfy { NiriWindowSpans($0, in: column) == saved.sizing.windows[$0.token] }
    }

    func activeToken(of column: NiriLayoutSnapshot.Column) -> WindowToken? {
        guard column.displayMode == .tabbed,
              column.windows.indices.contains(column.activeTile)
        else { return nil }
        return column.windows[column.activeTile]
    }

    private func activeToken(of column: NiriContainer) -> WindowToken? {
        let windows = column.windowNodes
        guard column.displayMode == .tabbed,
              windows.indices.contains(column.activeTileIdx)
        else { return nil }
        return windows[column.activeTileIdx].token
    }

    func optionalSpansMatch(_ lhs: CGFloat?, _ rhs: CGFloat?) -> Bool {
        switch (lhs, rhs) {
        case (nil, nil): true
        case let (left?, right?): abs(left - right) <= 0.5
        default: false
        }
    }
}
