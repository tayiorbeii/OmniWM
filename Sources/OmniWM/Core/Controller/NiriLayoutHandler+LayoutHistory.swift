// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
import QuartzCore

struct NiriLayoutChangeStart {
    let workspaceId: WorkspaceDescriptor.ID
    let snapshots: [WorkspaceDescriptor.ID: NiriLayoutSnapshot]
    let startedAt: TimeInterval
    let userActionCount: UInt64
    let sizes: [WindowToken: CGSize]
    let coversEveryNiriWorkspace: Bool
}

extension NiriLayoutHandler {
    func layoutChangeStart(in workspaceId: WorkspaceDescriptor.ID?) -> NiriLayoutChangeStart? {
        layoutChangeStart(in: workspaceId, coveringEveryNiriWorkspace: false)
    }

    func layoutChangeStartCoveringEveryNiriWorkspace(
        in workspaceId: WorkspaceDescriptor.ID?
    ) -> NiriLayoutChangeStart? {
        layoutChangeStart(in: workspaceId, coveringEveryNiriWorkspace: true)
    }

    private func layoutChangeStart(
        in workspaceId: WorkspaceDescriptor.ID?,
        coveringEveryNiriWorkspace: Bool
    ) -> NiriLayoutChangeStart? {
        guard let controller,
              let workspaceId,
              controller.isNiriStrip(workspaceId),
              let engine = controller.niriEngine,
              let main = layoutHistorySnapshot(in: workspaceId, engine: engine)
        else { return nil }
        var snapshots = [workspaceId: main]
        var sizes = engine.windowSizes(in: workspaceId)
        if coveringEveryNiriWorkspace {
            captureEveryOtherNiriWorkspace(into: &snapshots, sizes: &sizes, engine: engine, controller: controller)
        }
        return NiriLayoutChangeStart(
            workspaceId: workspaceId,
            snapshots: snapshots,
            startedAt: layoutStepClock(),
            userActionCount: controller.userActionCount,
            sizes: sizes,
            coversEveryNiriWorkspace: coveringEveryNiriWorkspace
        )
    }

    func coveringEveryNiriWorkspace(_ start: NiriLayoutChangeStart?) -> NiriLayoutChangeStart? {
        guard let start, !start.coversEveryNiriWorkspace, let controller, let engine = controller.niriEngine else {
            return start
        }
        var snapshots = start.snapshots
        var sizes = start.sizes
        captureEveryOtherNiriWorkspace(into: &snapshots, sizes: &sizes, engine: engine, controller: controller)
        return NiriLayoutChangeStart(
            workspaceId: start.workspaceId,
            snapshots: snapshots,
            startedAt: start.startedAt,
            userActionCount: start.userActionCount,
            sizes: sizes,
            coversEveryNiriWorkspace: true
        )
    }

    private func captureEveryOtherNiriWorkspace(
        into snapshots: inout [WorkspaceDescriptor.ID: NiriLayoutSnapshot],
        sizes: inout [WindowToken: CGSize],
        engine: NiriLayoutEngine,
        controller: WMController
    ) {
        for other in controller.workspaceManager.workspaces.map(\.id)
            where snapshots.index(forKey: other) == nil && controller.workspaceManager
            .activeLayoutKind(for: other) == .niri
        {
            snapshots[other] = layoutHistorySnapshot(in: other, engine: engine)
            sizes.merge(engine.windowSizes(in: other)) { here, _ in here }
        }
    }

    func activeLayoutChangeStart() -> NiriLayoutChangeStart? {
        layoutChangeStart(in: controller?.activeWorkspace()?.id)
    }

    func recordLayoutChange(since start: NiriLayoutChangeStart?) {
        guard let start, let engine = controller?.niriEngine else { return }
        engine.recordLayoutChanges(
            in: start.workspaceId,
            since: start.snapshots,
            coveringEveryWorkspace: start.coversEveryNiriWorkspace,
            timing: NiriLayoutStepTiming(
                startedAt: start.startedAt,
                recordedAt: layoutStepClock(),
                sizesAtStart: start.sizes,
                userActionCountAtStart: start.userActionCount
            )
        )
        scheduleOverflowCheck()
    }

    @discardableResult
    func stepLayoutHistory(
        _ direction: NiriLayoutHistoryDirection,
        in requestedWorkspaceId: WorkspaceDescriptor.ID? = nil,
        keepingFocus: Bool = false
    ) -> Bool {
        guard let controller,
              let workspaceId = requestedWorkspaceId ?? layoutHistoryWorkspaceId(),
              controller.isNiriStrip(workspaceId),
              let engine = controller.niriEngine,
              !engine.isLiveColumnMoveActive(in: workspaceId),
              !engine.isLiveStackDropPending(in: workspaceId),
              !engine.hasLiveDragPlaceholders(in: workspaceId),
              !isMouseResizeUnderway(engine: engine)
        else { return false }
        if applyLayoutHistoryStep(
            in: workspaceId,
            keepingFocus: keepingFocus,
            frontsRestoredWindow: !keepingFocus,
            step: { engine, wsId, focused in
                engine.stepLayoutHistory(direction, in: wsId, focused: focused)
            }
        ) {
            return true
        }
        if let result = stepMixedLayoutHistory(
            direction, in: workspaceId, keepingFocus: keepingFocus, engine: engine, controller: controller
        ) { return result }
        return stepLayoutHistoryAcrossWorkspaces(
            direction, in: workspaceId, keepingFocus: keepingFocus, engine: engine, controller: controller
        )
    }

    private func stepLayoutHistoryAcrossWorkspaces(
        _ direction: NiriLayoutHistoryDirection,
        in workspaceId: WorkspaceDescriptor.ID,
        keepingFocus: Bool,
        engine: NiriLayoutEngine,
        controller: WMController
    ) -> Bool {
        guard let entry = engine.peekLayoutHistory(direction, in: workspaceId) else { return false }
        let transfers = engine.layoutHistoryTransfers(entry, in: workspaceId)
        let focused = focusedToken(in: workspaceId)
        guard var inverse = prepareTransferredLayoutHistoryInverse(
            for: transfers, in: workspaceId, focused: focused, engine: engine, controller: controller
        ) else {
            return false
        }
        let drawn = engine.drawnLayout(in: workspaceId)
        let columnRestores = engine.prepareTransferredColumnRestores(
            entry: entry, transfers: transfers, inverse: &inverse
        )
        guard executeLayoutHistoryTransfers(transfers, in: workspaceId) else { return false }
        let broughtBack = transfers.bringIn.last?.token
        let followed = followedTransferredWindow(
            for: transfers, broughtBack: broughtBack, keepingFocus: keepingFocus, controller: controller
        )
        let stepped = applyLayoutHistoryStep(
            in: workspaceId,
            drawn: drawn,
            focusedBefore: focused,
            keepingFocus: keepingFocus,
            frontsRestoredWindow: !keepingFocus && followed == nil
        ) { engine, wsId, _ in
            engine.commitTransferredLayoutHistoryStep(
                direction,
                in: wsId,
                inverse: inverse,
                awayRestores: transfers.sendAway,
                columnRestores: columnRestores
            ).map { step in
                broughtBack.map { NiriLayoutHistoryStep(focused: $0) } ?? step
            }
        }
        for other in Set(transfers.sendAway.map(\.workspaceId) + transfers.bringIn.map(\.from)) {
            controller.workspaceManager.withNiriViewportState(for: other) { state in
                state.selectedNodeId = engine.validateVisibleSelection(state.selectedNodeId, in: other)
            }
            requestLayoutCommandRelayout(in: other)
        }
        if stepped, let followed, let found = engine.findNode(for: followed.token, in: followed.workspaceId) {
            let window = engine.visibleRestoredWindow(for: found, in: followed.workspaceId)
            controller.workspaceManager
                .withNiriViewportState(for: followed.workspaceId) { $0.selectedNodeId = window.id }
            frontRestoredWindow(window, in: followed.workspaceId, controller: controller)
        }
        return stepped
    }

    private func prepareTransferredLayoutHistoryInverse(
        for transfers: NiriLayoutTransfers,
        in workspaceId: WorkspaceDescriptor.ID,
        focused: WindowToken?,
        engine: NiriLayoutEngine,
        controller: WMController
    ) -> NiriLayoutSnapshot? {
        guard !transfers.isEmpty,
              var inverse = layoutHistorySnapshot(in: workspaceId, engine: engine)
        else {
            return nil
        }
        let participating = Set([workspaceId] + transfers.bringIn.map(\.from) + transfers.sendAway.map(\.workspaceId))
        guard participating.allSatisfy({ canReplayHistoryWorkspace($0, engine: engine, controller: controller) }),
              transfers.bringIn.allSatisfy({
                  canTransferLayoutHistoryWindow(
                      $0.token, from: $0.from, to: workspaceId, engine: engine, controller: controller
                  )
              }),
              transfers.sendAway.allSatisfy({ away in
                  away.tokens.allSatisfy {
                      canTransferLayoutHistoryWindow(
                          $0, from: workspaceId, to: away.workspaceId, engine: engine, controller: controller
                      )
                  }
              })
        else {
            return nil
        }
        let awayParts = engine.awayParts(for: transfers.bringIn)
        guard awayParts.count == Set(transfers.bringIn.map(\.from)).count else { return nil }
        inverse.away = awayParts
        return inverse
    }

    private func canReplayHistoryWorkspace(
        _ workspaceId: WorkspaceDescriptor.ID,
        engine: NiriLayoutEngine,
        controller: WMController
    ) -> Bool {
        controller.workspaceManager.activeLayoutKind(for: workspaceId) == .niri
            && !engine.isLiveColumnMoveActive(in: workspaceId)
            && !engine.isLiveStackDropPending(in: workspaceId)
            && !engine.hasLiveDragPlaceholders(in: workspaceId)
    }

    private func canTransferLayoutHistoryWindow(
        _ token: WindowToken,
        from sourceWorkspaceId: WorkspaceDescriptor.ID,
        to targetWorkspaceId: WorkspaceDescriptor.ID,
        engine: NiriLayoutEngine,
        controller: WMController
    ) -> Bool {
        let manager = controller.workspaceManager
        guard sourceWorkspaceId != targetWorkspaceId,
              manager.handle(for: token) != nil,
              manager.descriptor(for: targetWorkspaceId) != nil,
              manager.monitorForWorkspace(targetWorkspaceId) != nil,
              !manager.isWindowSuppressedByMacOS(token),
              let entry = manager.entry(for: token),
              entry.workspaceId == sourceWorkspaceId,
              entry.mode == .tiling,
              entry.target.hostedMetadata?.role.parent == nil,
              manager.activeLayoutKind(for: sourceWorkspaceId) == .niri,
              manager.activeLayoutKind(for: targetWorkspaceId) == .niri,
              let node = engine.findNode(for: token, in: sourceWorkspaceId),
              engine.findColumn(containing: node, in: sourceWorkspaceId) != nil
        else {
            return false
        }
        return true
    }

    private func executeLayoutHistoryTransfers(
        _ transfers: NiriLayoutTransfers,
        in workspaceId: WorkspaceDescriptor.ID
    ) -> Bool {
        var completed: [(token: WindowToken, origin: WorkspaceDescriptor.ID)] = []
        let planned = transfers.bringIn.map { ($0.token, $0.from, workspaceId) }
            + transfers.sendAway.flatMap { away in away.tokens.map { ($0, workspaceId, away.workspaceId) } }
        for move in planned {
            guard transferWindow(move.0, to: move.2) else {
                for done in completed.reversed() {
                    _ = transferWindow(done.token, to: done.origin)
                }
                return false
            }
            completed.append((move.0, move.1))
        }
        return true
    }

    private func followedTransferredWindow(
        for transfers: NiriLayoutTransfers,
        broughtBack: WindowToken?,
        keepingFocus: Bool,
        controller: WMController
    ) -> (token: WindowToken, workspaceId: WorkspaceDescriptor.ID)? {
        guard broughtBack == nil else { return nil }
        let keyboardFocus = controller.focusedManagedTokenForCommand()
        return transfers.sendAway.last { isShownOnADisplay($0.workspaceId) }
            .flatMap { away in away.tokens.last.map { (token: $0, workspaceId: away.workspaceId) } }
            .flatMap { followed in !keepingFocus || followed.token == keyboardFocus ? followed : nil }
    }

    private func layoutHistorySnapshot(
        in workspaceId: WorkspaceDescriptor.ID,
        engine: NiriLayoutEngine
    ) -> NiriLayoutSnapshot? {
        if engine.root(for: workspaceId) == nil {
            return .empty
        }
        return engine.layoutSnapshot(in: workspaceId, focused: focusedToken(in: workspaceId))
    }

    func frontRestoredWindow(
        _ window: NiriWindow,
        in workspaceId: WorkspaceDescriptor.ID,
        controller: WMController
    ) {
        _ = controller.workspaceManager.commitWorkspaceSelection(
            nodeId: window.id,
            focusedToken: window.token,
            in: workspaceId,
            onMonitor: controller.workspaceManager.monitorId(for: workspaceId)
        )
        controller.focusWindow(window.token)
    }

    func isShownOnADisplay(_ workspaceId: WorkspaceDescriptor.ID) -> Bool {
        guard let manager = controller?.workspaceManager, let monitorId = manager.monitorId(for: workspaceId) else {
            return false
        }
        return manager.activeWorkspace(on: monitorId)?.id == workspaceId
    }

    func layoutHistoryWorkspaceId() -> WorkspaceDescriptor.ID? {
        guard let controller else { return nil }
        if let token = controller.focusedManagedTokenForCommand(),
           let workspaceId = controller.workspaceManager.entry(for: token)?.workspaceId,
           controller.workspaceManager.visibleWorkspaceIds().contains(workspaceId)
        {
            return workspaceId
        }
        return controller.activeWorkspace()?.id
    }

    func focusedToken(in workspaceId: WorkspaceDescriptor.ID) -> WindowToken? {
        guard let controller, let engine = controller.niriEngine else { return nil }
        let selected = controller.workspaceManager.niriViewportState(for: workspaceId).selectedNodeId
        return selected.flatMap { engine.findNode(by: $0, in: workspaceId) as? NiriWindow }?.token
    }

    private func transferWindow(_ token: WindowToken, to workspaceId: WorkspaceDescriptor.ID) -> Bool {
        guard let controller, let handle = controller.workspaceManager.handle(for: token) else { return false }
        let navigation = controller.workspaceNavigationHandler
        guard let mutation = navigation.moveWindow(
            handle: handle,
            toWorkspaceId: workspaceId,
            recordsLayoutHistory: false,
            reconcilesTargetViewport: false
        ).mutation else { return false }
        navigation.finishWorkspaceMove(mutation, focusPolicy: .retainCurrent)
        return true
    }

    func applyLayoutHistoryStep(
        in workspaceId: WorkspaceDescriptor.ID,
        drawn earlierDrawn: NiriDrawnLayout? = nil,
        focusedBefore: WindowToken? = nil,
        keepingFocus: Bool = false,
        frontsRestoredWindow: Bool = true,
        step: (NiriLayoutEngine, WorkspaceDescriptor.ID, WindowToken?) -> NiriLayoutHistoryStep?
    ) -> Bool {
        guard let controller else { return false }
        var stepped = false
        var fronted: NiriWindow?
        withNiriWorkspaceContext(for: workspaceId) { engine, wsId, motion, state, monitor, workingFrame, gaps, orientation in
            let selected = state.selectedNodeId.flatMap { engine.findNode(by: $0, in: wsId) as? NiriWindow }?.token
            let focused = earlierDrawn == nil ? selected : focusedBefore
            let drawn = earlierDrawn ?? engine.drawnLayout(in: wsId)
            guard let step = step(engine, wsId, focused) else { return }
            let context = NiriInteractionContext(
                workspaceId: wsId,
                motion: motion,
                workingFrame: workingFrame,
                gaps: gaps,
                orientation: orientation
            )
            let kept = keepingFocus ? focused.flatMap { engine.findNode(for: $0, in: wsId) == nil ? nil : $0 } : nil
            if let token = kept ?? step.focused ?? focused, let found = engine.findNode(for: token, in: wsId) {
                let window = engine.visibleRestoredWindow(for: found, in: wsId)
                if window.token != focused { fronted = window }
                selectRestoredWindow(window, engine: engine, context: context, state: &state)
            }
            let anchor = state.selectedNodeId.flatMap { engine.findNode(by: $0, in: wsId) as? NiriWindow }
                ?? engine.root(for: wsId)?.allWindows.first
            if let anchor {
                let operation = NiriOperationContext(
                    controller: controller,
                    engine: engine,
                    motion: motion,
                    wsId: wsId,
                    windowNode: anchor,
                    monitor: monitor,
                    orientation: orientation,
                    workingFrame: workingFrame,
                    gaps: gaps
                )
                animateRestoredLayout(from: drawn, operation: operation, context: context, state: state)
            }
            recordLayoutOperation(.columnMoved, in: wsId)
            requestLayoutCommandRelayout(in: wsId)
            startScrollAnimationIfNeeded(for: wsId, state: state, engine: engine)
            stepped = true
        }
        if frontsRestoredWindow, let fronted {
            frontRestoredWindow(fronted, in: workspaceId, controller: controller)
        }
        return stepped
    }

    private func selectRestoredWindow(
        _ window: NiriWindow,
        engine: NiriLayoutEngine,
        context: NiriInteractionContext,
        state: inout ViewportState
    ) {
        state.selectedNodeId = window.id
        let span = engine.findColumn(containing: window, in: context.workspaceId)
            .flatMap { engine.columnScreenSpan($0, context: context, state: state) }
        let shown = span.map {
            $0.lowerBound >= context.workingFrame.minX - 0.5 && $0.upperBound <= context.workingFrame.maxX + 0.5
        } ?? false
        if !shown {
            engine.ensureSelectionVisible(node: window, context: context, state: &state)
        }
    }

    private func animateRestoredLayout(
        from drawn: NiriDrawnLayout,
        operation: NiriOperationContext,
        context: NiriInteractionContext,
        state: ViewportState
    ) {
        let now = operation.engine.animationClock?.now() ?? CACurrentMediaTime()
        operation.engine.stopWindowMoveAnimations(in: operation.wsId)
        let settled = operation.settledFrames(state: state)
        operation.engine.animateRestoredWidths(from: drawn, settled: settled, context: context)
        var drawnView = state
        let manager = operation.controller.workspaceManager
        drawnView.viewOffset = manager.animationDriver.plannedRenderOffset(
            in: operation.wsId,
            localState: state,
            storeOffset: manager.niriViewportState(for: operation.wsId).viewOffset,
            at: now
        )
        operation.engine.animateRestoredWindows(
            from: drawn,
            start: operation.predictedFrames(state: drawnView, at: now),
            context: context
        )
    }
}
