// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics

struct NiriPinnedCanvasIntent: Equatable {
    static let defaultPrimaryRatio: CGFloat = 0.5
    static let primaryRatioRange: ClosedRange<CGFloat> = 0.2 ... 0.8
    static let primaryRatioStep: CGFloat = 0.05

    var primaryColumnId: NodeId
    var primaryRatio: CGFloat = defaultPrimaryRatio

    mutating func adjustPrimaryRatio(by delta: CGFloat) -> Bool {
        let adjusted = ((primaryRatio + delta) * 100).rounded() / 100
        let clamped = adjusted.clamped(to: Self.primaryRatioRange)
        guard clamped != primaryRatio else { return false }
        primaryRatio = clamped
        return true
    }
}

struct NiriPinnedCanvasGeometry: Equatable {
    static let minimumLaneSpan: CGFloat = 320

    let primaryFrame: CGRect
    let canvasWorkingFrame: CGRect

    init?(
        workingFrame: CGRect,
        gap: CGFloat,
        primaryRatio: CGFloat,
        orientation: Monitor.Orientation,
        scale: CGFloat
    ) {
        guard orientation == .horizontal, workingFrame.width > workingFrame.height else { return nil }
        let ratio = primaryRatio.clamped(to: NiriPinnedCanvasIntent.primaryRatioRange)
        let scale = max(scale, 1)
        let primarySpan = (((workingFrame.width - gap) * ratio - gap) * scale).rounded(.down) / scale
        let primaryStart = ((workingFrame.minX + gap) * scale).rounded() / scale
        let canvasStart = primaryStart + primarySpan
        let canvasSpan = workingFrame.maxX - canvasStart
        guard primarySpan >= Self.minimumLaneSpan,
              canvasSpan - 2 * gap >= Self.minimumLaneSpan
        else { return nil }
        primaryFrame = CGRect(
            x: primaryStart,
            y: workingFrame.minY,
            width: primarySpan,
            height: workingFrame.height
        )
        canvasWorkingFrame = CGRect(
            x: canvasStart,
            y: workingFrame.minY,
            width: canvasSpan,
            height: workingFrame.height
        )
    }
}

struct NiriPinnedCanvasLanes {
    let workspaceId: WorkspaceDescriptor.ID
    let primary: NiriContainer
    let canvas: [NiriProjectedColumn]
    let geometry: NiriPinnedCanvasGeometry
}
