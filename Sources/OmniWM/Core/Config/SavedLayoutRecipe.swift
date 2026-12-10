// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

enum SavedLayoutRecipeAction: String, Codable, CaseIterable, Equatable, Sendable {
    case gatherColumn
    case summon
}

enum SavedLayoutRecipeFocus: String, Codable, CaseIterable, Equatable, Sendable {
    case firstMember
    case mark
    case keep
}

struct SavedLayoutRecipe: Codable, Identifiable, Equatable, Sendable {
    private enum CodingKeys: String, CodingKey {
        case id
        case name
        case group
        case action
        case columnWidth
        case fullSpan
        case tabbed
        case focus
        case focusMark
    }

    static let columnWidthRange: ClosedRange<Double> = 0.05 ... 1

    let id: UUID
    var name: String
    var group: String
    var action: SavedLayoutRecipeAction
    var columnWidth: Double?
    var fullSpan: Bool?
    var tabbed: Bool?
    var focus: SavedLayoutRecipeFocus
    var focusMark: String?

    init(
        id: UUID = UUID(),
        name: String,
        group: String,
        action: SavedLayoutRecipeAction,
        columnWidth: Double? = nil,
        fullSpan: Bool? = nil,
        tabbed: Bool? = nil,
        focus: SavedLayoutRecipeFocus = .keep,
        focusMark: String? = nil
    ) {
        self.id = id
        self.name = name
        self.group = group
        self.action = action
        self.columnWidth = columnWidth
        self.fullSpan = fullSpan
        self.tabbed = tabbed
        self.focus = focus
        self.focusMark = focusMark
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        group = try container.decode(String.self, forKey: .group)
        action = try container.decode(SavedLayoutRecipeAction.self, forKey: .action)
        columnWidth = try container.decodeIfPresent(Double.self, forKey: .columnWidth)
        fullSpan = try container.decodeIfPresent(Bool.self, forKey: .fullSpan)
        tabbed = try container.decodeIfPresent(Bool.self, forKey: .tabbed)
        focus = try container.decodeIfPresent(SavedLayoutRecipeFocus.self, forKey: .focus) ?? .keep
        focusMark = try container.decodeIfPresent(String.self, forKey: .focusMark)
    }
}
