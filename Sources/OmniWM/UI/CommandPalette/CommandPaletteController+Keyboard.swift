// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Carbon

@MainActor
extension CommandPaletteController {
    func handleKeyDown(_ event: NSEvent) -> Bool {
        guard sessionModesEnabled else { return true }
        let modifiers = event.modifierFlags.intersection([.shift, .command, .control, .option])
        let action = shortcuts.paletteAction(
            keyCode: event.keyCode, modifiers: modifiers, mode: isUnifiedSearch ? nil : selectedMode
        )
        if action != nil || Self.isEditingKey(event.keyCode),
           let inputClient = presentation.panel?.firstResponder as? NSTextInputClient,
           inputClient.hasMarkedText()
        {
            return false
        }
        if !isUnifiedSearch, handleLauncherScopeKey(event, modifiers: modifiers) { return true }
        if let action, handlePaletteShortcut(action, event: event) { return true }
        guard modifiers.isEmpty else { return false }
        if !isUnifiedSearch, handleLauncherEditingKey(event.keyCode) { return true }
        return handleBareKey(event.keyCode)
    }

    private static func isEditingKey(_ keyCode: UInt16) -> Bool {
        switch Int(keyCode) {
        case kVK_Return,
             kVK_ANSI_KeypadEnter,
             kVK_Tab,
             kVK_Space,
             kVK_Delete,
             kVK_Escape,
             kVK_LeftArrow,
             kVK_RightArrow,
             kVK_DownArrow,
             kVK_UpArrow:
            true
        default: false
        }
    }

    private func handlePaletteShortcut(_ action: PaletteShortcut, event: NSEvent) -> Bool {
        switch action {
        case .nextResult,
             .previousResult:
            moveKeySelection(by: action == .nextResult ? 1 : -1)
        case .nextGroup,
             .previousGroup:
            guard isUnifiedSearch else { return navigateMode(for: action) }
            jumpUnifiedSection(by: action == .nextGroup ? 1 : -1)
        case .mode:
            return navigateMode(for: action)
        case let .topHit(index):
            openUnifiedTopHit(at: index)
        case .setMark,
             .removeMark:
            return handleMarkShortcut(action)
        case .togglePreview,
             .quickLook:
            return handleLauncherPreviewShortcut(action)
        case .reveal:
            selectCurrent(trigger: .reveal)
        case .alternate:
            guard let trigger = resolvedSideTrigger(
                for: event,
                left: .alternateLeft,
                right: .alternate,
                fallback: .alternate
            ) else { return true }
            selectCurrent(trigger: trigger)
        case .summonJoin:
            return handleSummonJoinSelection(for: event)
        }
        return true
    }

    private func handleSummonJoinSelection(for event: NSEvent) -> Bool {
        let supportsWindowOrTab = switch selectedItemID {
        case .window?,
             .browserTab?: true
        default: false
        }
        guard supportsWindowOrTab else { return false }
        guard let trigger = resolvedSideTrigger(
            for: event,
            left: .summonJoinLeft,
            right: .summonJoinRight,
            fallback: .summonJoinRight
        ) else { return true }
        selectCurrent(trigger: trigger)
        return true
    }

    private func resolvedSideTrigger(
        for event: NSEvent,
        left: CommandPaletteSelectionTrigger,
        right: CommandPaletteSelectionTrigger,
        fallback: CommandPaletteSelectionTrigger
    ) -> CommandPaletteSelectionTrigger? {
        guard event.modifierFlags.contains(.shift), selectedItemSupportsSideAwareSummon else {
            return fallback
        }
        let shift = environment.shiftSideState(event)
        if shift.left, shift.right {
            actionFeedbackText = "Release Shift and press just Left Shift or Right Shift, then Enter."
            return nil
        }
        return shift.left ? left : right
    }

    private var selectedItemSupportsSideAwareSummon: Bool {
        switch selectedItemID {
        case .window?,
             .browserTab?,
             .application?,
             .launcherEntry?:
            true
        default:
            false
        }
    }

    private func navigateMode(for action: PaletteShortcut) -> Bool {
        guard let target = CommandPalettePresentation.modeNavigationTarget(
            for: action, currentMode: selectedMode,
            isMenuModeAvailable: isMenuModeAvailable, enabledModes: enabledModes
        ) else { return false }
        if !isUnifiedSearch { selectedMode = target }
        return true
    }

    private func moveKeySelection(by step: Int) {
        if !isUnifiedSearch, isLauncherMode {
            moveLauncherSelectionVertically(by: step)
        } else {
            moveSelection(by: step)
        }
    }

    private func handleBareKey(_ keyCode: UInt16) -> Bool {
        switch Int(keyCode) {
        case kVK_Escape:
            dismiss(reason: .cancel)
        case kVK_UpArrow:
            moveKeySelection(by: -1)
        case kVK_DownArrow:
            moveKeySelection(by: 1)
        case kVK_Return,
             kVK_ANSI_KeypadEnter:
            selectCurrent(trigger: .primary)
        default:
            return false
        }
        return true
    }

    private func handleMarkShortcut(_ action: PaletteShortcut) -> Bool {
        if isUnifiedSearch {
            guard case .window? = selectedItemID else { return false }
        }
        guard isExpanded else {
            expandResults()
            actionFeedbackText = "Select a window row before changing its marks."
            return true
        }
        if action == .setMark {
            setMarkOnSelectedWindow()
        } else {
            removeMarkFromSelectedWindow()
        }
        return true
    }

    func refreshPaletteShortcutsIfVisible() {
        guard isVisible, let wmController else { return }
        if updatePaletteShortcuts(for: wmController) { publishShellData() }
    }

    @discardableResult
    func updatePaletteShortcuts(for wmController: WMController) -> Bool {
        let next = environment.presentationShortcuts(wmController)
        wmController.hotkeys.setPaletteShortcutChords(next.paletteChords)
        guard shortcuts != next else { return false }
        shortcuts = next
        shellHeaderCache = nil
        return true
    }
}
