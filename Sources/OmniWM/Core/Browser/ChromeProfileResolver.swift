// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import ApplicationServices
import Foundation

@MainActor
final class ChromeProfileResolver {
    private static let avatarButtonDOMIdentifier = "view_1018"
    private static let maxVisitedNodes = 250
    private static let maxTraversalDepth = 7
    private static let axTimeoutSeconds: Float = 0.1
    private nonisolated static let titleSeparators = [" - ", " \u{2013} "]

    private let provider: ChromiumProfileProvider
    private let readAXAvatarDescription: @MainActor (AXUIElement) -> String?

    init(
        provider: ChromiumProfileProvider = .googleChrome(),
        readAXAvatarDescription: @escaping @MainActor (AXUIElement) -> String? = ChromeProfileResolver
            .axAvatarButtonDescription
    ) {
        self.provider = provider
        self.readAXAvatarDescription = readAXAvatarDescription
    }

    func profileName(forWindowTitle title: String?, axElement: AXUIElement?) -> String? {
        if case let .known(profiles) = provider.profileFact(forWindowTitle: title),
           profiles.count == 1
        {
            let profile = profiles[0]
            return profile.name.isEmpty ? profile.id : profile.name
        }

        guard let axElement,
              let avatarDescription = readAXAvatarDescription(axElement)?
                  .trimmingCharacters(in: .whitespacesAndNewlines),
              !avatarDescription.isEmpty
        else {
            return nil
        }

        if let catalog = provider.catalog {
            let matched = catalog.profiles(withWindowTitleLabel: avatarDescription)
            if matched.count == 1 {
                let profile = matched[0]
                return profile.name.isEmpty ? profile.id : profile.name
            }
            let byLocalName = catalog.entries.filter {
                $0.localNameToDisplay.caseInsensitiveCompare(avatarDescription) == .orderedSame
            }
            if byLocalName.count == 1 {
                let entry = byLocalName[0]
                return entry.localName.isEmpty ? entry.id : entry.localName
            }
        }

        return avatarDescription
    }

    nonisolated static func strippingChromeProductSuffix(from title: String) -> String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let markers = titleSeparators.compactMap {
            trimmed.range(of: "\($0)Google Chrome", options: .backwards)
        }
        guard let marker = markers.max(by: { $0.lowerBound < $1.lowerBound }) else {
            return trimmed
        }
        return String(trimmed[..<marker.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func axAvatarButtonDescription(from window: AXUIElement) -> String? {
        AXUIElementSetMessagingTimeout(window, axTimeoutSeconds)
        defer { AXUIElementSetMessagingTimeout(window, 0) }

        var queue: [(element: AXUIElement, depth: Int)] = [(window, 0)]
        var index = 0
        while index < queue.count, index < maxVisitedNodes {
            let current = queue[index]
            index += 1

            let role = stringAttribute(current.element, kAXRoleAttribute)
            if role == "AXWebArea" { continue }

            // Chromium VIEW_ID_AVATAR_BUTTON = 1018; match only that button identifier.
            if role == "AXButton",
               stringAttribute(current.element, "AXDOMIdentifier") == avatarButtonDOMIdentifier
            {
                let description = stringAttribute(current.element, kAXDescriptionAttribute)
                return description.isEmpty ? nil : description
            }

            if current.depth < maxTraversalDepth {
                for child in childElements(of: current.element) {
                    queue.append((child, current.depth + 1))
                }
            }
        }
        return nil
    }

    private static func stringAttribute(_ element: AXUIElement, _ attribute: String) -> String {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
              let string = value as? String
        else {
            return ""
        }
        return string
    }

    private static func childElements(of element: AXUIElement) -> [AXUIElement] {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &value) == .success,
              let children = value as? [AXUIElement]
        else {
            return []
        }
        return children
    }
}
