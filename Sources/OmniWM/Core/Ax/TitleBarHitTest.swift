// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import ApplicationServices
import Foundation
import QuartzCore

struct TitleBarHit: Equatable {
    enum BarPlacement: Equatable {
        case windowHasNoBar
        case outsideBar
        case insideBar(elementWithinBar: Bool, nativeBar: Bool = true)
    }

    let role: String?
    var subrole: String?
    var placement: BarPlacement = .windowHasNoBar
    var windowId: Int?
    var isInsideControl: Bool = false
}

enum TitleBarHitTest {
    static let messagingTimeout: Float = 0.05
    static let budget: CFTimeInterval = 0.12

    static let backgroundRoles: Set<String> = [
        kAXWindowRole,
        kAXToolbarRole,
        kAXTabGroupRole,
        kAXGroupRole,
        kAXStaticTextRole
    ]

    static let controlRoles: Set<String> = [
        kAXButtonRole,
        kAXRadioButtonRole,
        kAXCheckBoxRole,
        kAXTextFieldRole,
        kAXTextAreaRole,
        kAXComboBoxRole,
        kAXPopUpButtonRole,
        kAXMenuButtonRole,
        kAXSliderRole,
        kAXIncrementorRole,
        kAXDisclosureTriangleRole,
        kAXColorWellRole,
        "AXLink"
    ]

    static let textInputRoles: Set<String> = [
        kAXTextFieldRole,
        kAXTextAreaRole,
        kAXComboBoxRole
    ]

    static let tabButtonSubrole = "AXTabButton"
    static let applicationGroupSubrole = "AXApplicationGroup"

    static func isWindowBackground(role: String?) -> Bool {
        role.map(backgroundRoles.contains) ?? false
    }

    static func isTabButton(subrole: String?) -> Bool {
        subrole == tabButtonSubrole
    }

    static func isControl(role: String?, subrole: String? = nil) -> Bool {
        !isTabButton(subrole: subrole) && (role.map(controlRoles.contains) ?? false)
    }

    static func isTitleBar(_ hit: TitleBarHit?, expectedWindowId: Int? = nil) -> Bool {
        guard let hit else { return false }
        if let expectedWindowId, let actualWindowId = hit.windowId, actualWindowId != expectedWindowId {
            return false
        }
        if hit.isInsideControl {
            return false
        }
        switch hit.placement {
        case .windowHasNoBar:
            return isWindowBackground(role: hit.role)
        case .outsideBar:
            return false
        case let .insideBar(elementWithinBar, nativeBar):
            if isWindowBackground(role: hit.role) || isTabButton(subrole: hit.subrole) {
                return true
            }
            if isControl(role: hit.role, subrole: hit.subrole) {
                return nativeBar && hit.role == kAXTextAreaRole && !elementWithinBar
            }
            return nativeBar && !elementWithinBar
        }
    }

    static func hit(pid: pid_t, at point: CGPoint) -> TitleBarHit? {
        let probe = AccessibilityProbe(deadline: CACurrentMediaTime() + budget)
        let hit = probe.hit(pid: pid, at: ScreenCoordinateSpace.toWindowServer(point: point))
        return probe.ranOutOfTime || probe.readFailed ? nil : hit
    }

    static func isFailedRead(_ error: AXError) -> Bool {
        switch error {
        case .success,
             .noValue,
             .attributeUnsupported:
            false
        default:
            true
        }
    }
}

private final class AccessibilityProbe {
    private struct WindowBar {
        let frame: CGRect
        let isNative: Bool
    }

    private let deadline: CFTimeInterval
    private(set) var ranOutOfTime = false
    private(set) var readFailed = false

    init(deadline: CFTimeInterval) {
        self.deadline = deadline
    }

    func hit(pid: pid_t, at location: CGPoint) -> TitleBarHit? {
        let app = AXUIElementCreateApplication(pid)
        guard limit(app) else { return nil }
        var found: AXUIElement?
        guard AXUIElementCopyElementAtPosition(app, Float(location.x), Float(location.y), &found) == .success,
              let element = found
        else { return nil }
        let role = string(element, kAXRoleAttribute)
        let subrole = string(element, kAXSubroleAttribute)
        let win = window(of: element)
        let hitWindowId = getWindowId(from: win ?? element).map(Int.init)
        guard let win, let bar = barInfo(of: win) else {
            return TitleBarHit(
                role: role,
                subrole: subrole,
                placement: .windowHasNoBar,
                windowId: hitWindowId,
                isInsideControl: isInsideControl(element, role: role, subrole: subrole, withinBar: false, bar: nil)
            )
        }
        guard bar.frame.contains(location) else {
            return TitleBarHit(
                role: role,
                subrole: subrole,
                placement: .outsideBar,
                windowId: hitWindowId
            )
        }
        let withinBar = frame(of: element).map { $0.maxY <= bar.frame.maxY + 1 } ?? true
        let insideControl = isInsideControl(
            element,
            role: role,
            subrole: subrole,
            withinBar: withinBar,
            bar: bar.frame
        )
        return TitleBarHit(
            role: role,
            subrole: subrole,
            placement: .insideBar(elementWithinBar: withinBar, nativeBar: bar.isNative),
            windowId: hitWindowId,
            isInsideControl: insideControl
        )
    }

    private func limit(_ element: AXUIElement) -> Bool {
        let remaining = deadline - CACurrentMediaTime()
        guard remaining > 0 else {
            ranOutOfTime = true
            return false
        }
        AXUIElementSetMessagingTimeout(element, min(TitleBarHitTest.messagingTimeout, Float(remaining)))
        return true
    }

    private func window(of element: AXUIElement) -> AXUIElement? {
        if let window = elementAttribute(element, kAXWindowAttribute) { return window }
        var current = element
        for _ in 0 ..< 16 {
            if string(current, kAXRoleAttribute) == kAXWindowRole { return current }
            guard let parent = elementAttribute(current, kAXParentAttribute) else { return nil }
            current = parent
        }
        return nil
    }

    private func barInfo(of window: AXUIElement) -> WindowBar? {
        guard let windowFrame = frame(of: window) else { return nil }
        var bar: CGRect?
        if let close = elementAttribute(window, kAXCloseButtonAttribute).flatMap(frame(of:)) {
            let depth = 2 * (close.minY - windowFrame.minY) + close.height
            bar = CGRect(x: windowFrame.minX, y: windowFrame.minY, width: windowFrame.width, height: depth)
        }
        let toolbar = toolbarFrame(of: window)
        if let toolbar {
            bar = bar.map { $0.union(toolbar) } ?? toolbar
        }
        guard let bar else { return nil }
        let isNative = toolbar != nil || elementAttribute(window, kAXTitleUIElementAttribute) != nil
        return WindowBar(frame: bar, isNative: isNative)
    }

    private func toolbarFrame(of window: AXUIElement) -> CGRect? {
        guard let value = attribute(window, kAXChildrenAttribute),
              let children = value as? [AXUIElement],
              let toolbar = children.first(where: { string($0, kAXRoleAttribute) == kAXToolbarRole })
        else { return nil }
        return frame(of: toolbar)
    }

    private func isInsideControl(
        _ element: AXUIElement,
        role: String?,
        subrole: String?,
        withinBar: Bool,
        bar: CGRect?
    ) -> Bool {
        if role == kAXWindowRole || role == kAXToolbarRole
            || TitleBarHitTest.isTabButton(subrole: subrole)
            || TitleBarHitTest.isControl(role: role, subrole: subrole)
        {
            return false
        }
        if role == kAXGroupRole, withinBar,
           subrole == TitleBarHitTest.applicationGroupSubrole || containsDirectTextInput(element)
        {
            return true
        }
        var current = element
        for _ in 0 ..< 6 {
            guard let parent = elementAttribute(current, kAXParentAttribute) else { return false }
            let parentRole = string(parent, kAXRoleAttribute)
            if parentRole == kAXWindowRole || parentRole == kAXToolbarRole
                || parentRole == kAXTabGroupRole || parentRole == kAXApplicationRole
            {
                return false
            }
            let parentSubrole = string(parent, kAXSubroleAttribute)
            if TitleBarHitTest.isTabButton(subrole: parentSubrole) {
                return false
            }
            if TitleBarHitTest.isControl(role: parentRole, subrole: parentSubrole) {
                if parentRole != kAXTextAreaRole {
                    return true
                }
                if let bar, frame(of: parent).map({ $0.maxY <= bar.maxY + 1 }) ?? true {
                    return true
                }
            } else if parentRole == kAXGroupRole,
                      let bar,
                      frame(of: parent).map({ $0.maxY <= bar.maxY + 1 }) == true,
                      parentSubrole == TitleBarHitTest.applicationGroupSubrole || containsDirectTextInput(parent)
            {
                return true
            }
            current = parent
        }
        return false
    }

    private func containsDirectTextInput(_ element: AXUIElement) -> Bool {
        guard let value = attribute(element, kAXChildrenAttribute),
              let children = value as? [AXUIElement]
        else { return false }
        for child in children.prefix(8) {
            if let childRole = string(child, kAXRoleAttribute),
               TitleBarHitTest.textInputRoles.contains(childRole)
            {
                return true
            }
        }
        return false
    }

    private func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        guard limit(element) else { return nil }
        var value: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(element, name as CFString, &value)
        guard error == .success else {
            if TitleBarHitTest.isFailedRead(error) { readFailed = true }
            return nil
        }
        return value
    }

    private func elementAttribute(_ element: AXUIElement, _ name: String) -> AXUIElement? {
        AXUIElement.from(attribute(element, name))
    }

    private func string(_ element: AXUIElement, _ name: String) -> String? {
        attribute(element, name) as? String
    }

    private func frame(of element: AXUIElement) -> CGRect? {
        guard let value = attribute(element, "AXFrame"), CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var rect = CGRect.zero
        guard AXValueGetValue(unsafeDowncast(value as AnyObject, to: AXValue.self), .cgRect, &rect) else { return nil }
        return rect
    }
}
