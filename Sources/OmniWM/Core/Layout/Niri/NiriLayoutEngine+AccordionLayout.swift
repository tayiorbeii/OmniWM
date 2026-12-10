// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
import Foundation

struct NiriAccordionWorkspaces {
    private(set) var ids: Set<WorkspaceDescriptor.ID> = []
    private(set) var isEmpty = true

    mutating func set(_ enabled: Bool, for workspaceId: WorkspaceDescriptor.ID) {
        if enabled {
            ids.insert(workspaceId)
        } else {
            ids.remove(workspaceId)
        }
        isEmpty = ids.isEmpty
    }
}

extension NiriLayoutEngine {
    @inline(__always)
    func isAccordion(in workspaceId: WorkspaceDescriptor.ID) -> Bool {
        !accordionWorkspaces.isEmpty && accordionWorkspaces.ids.contains(workspaceId)
    }

    func setAccordion(_ enabled: Bool, in workspaceId: WorkspaceDescriptor.ID) {
        guard isAccordion(in: workspaceId) != enabled else { return }
        accordionWorkspaces.set(enabled, for: workspaceId)
    }

    func updateAccordionStyle(padding: CGFloat?, axis: AccordionAxis?) {
        guard padding != nil || axis != nil else { return }
        assertSanctionedMutation()
        renderStyle.accordionPadding = NiriSettings.validatedAccordionPadding(padding ?? renderStyle.accordionPadding)
        renderStyle.accordionAxis = axis ?? renderStyle.accordionAxis
    }

    func accordionRaiseOrder(for token: WindowToken, in workspaceId: WorkspaceDescriptor.ID) -> [WindowToken] {
        guard isAccordion(in: workspaceId),
              let window = findNode(for: token, in: workspaceId),
              let column = column(of: window)
        else { return [] }
        let all = columns(in: workspaceId)
        guard let active = all.firstIndex(where: { $0 === column }) else { return [] }
        let lowerColumns = Self.accordionStackOrder(count: all.count, activeIndex: active).dropFirst().reversed()
        return lowerColumns.flatMap { all[$0].windowNodes.map(\.token) }
            + column.windowNodes.map(\.token).filter { $0 != token } + [token]
    }

    @inline(__always)
    func layoutIfAccordion(
        _ columns: [NiriProjectedColumn],
        selection: NiriViewportSelection,
        context: NiriCalculationContext,
        result: inout LayoutResult
    ) -> Bool {
        guard isAccordion(in: selection.workspaceId) else { return false }
        layoutAccordion(columns, selection: selection, context: context, result: &result)
        return true
    }

    private func layoutAccordion(
        _ columns: [NiriProjectedColumn],
        selection: NiriViewportSelection,
        context: NiriCalculationContext,
        result: inout LayoutResult
    ) {
        let activeIndex = accordionActiveIndex(columns, selection: selection)
        states[selection.workspaceId]?.accordionActiveColumnId = columns[activeIndex].column.id
        let base = accordionBaseRect(context: context)
        let axis = renderStyle.accordionAxis
        let insets = NiriAccordionGeometry.insets(
            count: columns.count,
            activeIndex: activeIndex,
            padding: renderStyle.accordionPadding,
            span: axis == .horizontal ? base.width : base.height
        )
        let containerContext = NiriContainerLayoutContext(
            frames: context.frames,
            secondaryGap: context.secondaryGap,
            time: context.time
        )
        for (index, projectedColumn) in columns.enumerated() {
            let rect = NiriAccordionGeometry.apply(insets[index], to: base, axis: axis)
                .roundedToPhysicalPixels(scale: context.area.scale)
            layoutContainer(
                container: projectedColumn.column,
                windows: projectedColumn.windows,
                placement: NiriContainerPlacement(canonicalRect: rect, renderedRect: rect, secondarySpanOverride: nil),
                context: containerContext,
                result: &result.frames
            )
            if context.recordsPresentationGeometry {
                projectedColumn.column.edgeHiddenFrame = nil
                projectedColumn.column.isParked = false
            }
            parkInactiveTabs(
                of: projectedColumn,
                visibleRect: rect,
                isFirst: index == 0,
                context: context,
                result: &result
            )
        }
    }

    func hitTestColumns(in workspaceId: WorkspaceDescriptor.ID) -> [NiriContainer] {
        let all = columns(in: workspaceId)
        guard isAccordion(in: workspaceId),
              let activeId = states[workspaceId]?.accordionActiveColumnId,
              let active = all.firstIndex(where: { $0.id == activeId })
        else { return all }
        return Self.accordionStackOrder(count: all.count, activeIndex: active).map { all[$0] }
    }

    private static func accordionStackOrder(count: Int, activeIndex: Int) -> [Int] {
        (0 ..< count).sorted { (abs($0 - activeIndex), $0) < (abs($1 - activeIndex), $1) }
    }

    private func accordionActiveIndex(_ columns: [NiriProjectedColumn], selection: NiriViewportSelection) -> Int {
        if let selectedId = selection.state.selectedNodeId,
           let selected = findNode(by: selectedId, in: selection.workspaceId) as? NiriWindow,
           let selectedColumn = column(of: selected),
           let index = columns.firstIndex(where: { $0.column === selectedColumn })
        {
            return index
        }
        return projectedActiveColumnIndex(state: selection.state, columns: columns, in: selection.workspaceId)
    }

    private func accordionBaseRect(context: NiriCalculationContext) -> CGRect {
        let frame = context.area.workingFrame
        let gap = context.primaryGap
        switch context.orientation {
        case .horizontal:
            return CGRect(
                x: frame.minX + gap,
                y: frame.minY,
                width: max(0, frame.width - 2 * gap),
                height: frame.height
            )
        case .vertical:
            return CGRect(
                x: frame.minX,
                y: frame.minY + gap,
                width: frame.width,
                height: max(0, frame.height - 2 * gap)
            )
        }
    }
}
