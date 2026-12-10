// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

enum SavedLayoutRecipeOption: String, Equatable, Sendable {
    case columnWidth
    case fullSpan
    case tabbed
}

enum SavedLayoutRecipeDefinitionIssue: Equatable, Sendable {
    case invalidName
    case duplicateName
    case duplicateID
    case unknownGroup
    case invalidGroup
    case invalidColumnWidth
    case conflictingSpan
    case unsupportedOption(SavedLayoutRecipeOption)
    case missingFocusMark
    case unexpectedFocusMark
}

enum SavedLayoutRecipeLookup {
    case valid(SavedLayoutRecipe, CompiledSavedWindowGroup)
    case invalid(SavedLayoutRecipe, [SavedLayoutRecipeDefinitionIssue])
    case unknown
    case invalidName
}

@MainActor
struct SavedLayoutRecipeCatalog {
    struct Entry {
        let recipe: SavedLayoutRecipe
        let issues: [SavedLayoutRecipeDefinitionIssue]
        let group: CompiledSavedWindowGroup?
    }

    let entries: [Entry]

    init(recipes: [SavedLayoutRecipe], groups: SavedWindowGroupCatalog) {
        let names = recipes.compactMap { SavedWindowGroup.normalizedName($0.name).map(Self.nameKey) }
        let duplicateNames = Self.duplicates(names)
        let duplicateIDs = Self.duplicates(recipes.map(\.id))
        entries = recipes.map { recipe in
            var issues: [SavedLayoutRecipeDefinitionIssue] = []
            if let name = SavedWindowGroup.normalizedName(recipe.name) {
                if duplicateNames.contains(Self.nameKey(name)) { issues.append(.duplicateName) }
            } else {
                issues.append(.invalidName)
            }
            if duplicateIDs.contains(recipe.id) { issues.append(.duplicateID) }
            var group: CompiledSavedWindowGroup?
            switch groups.lookup(recipe.group) {
            case let .valid(compiled):
                group = compiled
            case .invalid:
                issues.append(.invalidGroup)
            case .unknown,
                 .invalidName:
                issues.append(.unknownGroup)
            }
            issues += Self.optionIssues(recipe)
            return Entry(recipe: recipe, issues: issues, group: issues.isEmpty ? group : nil)
        }
    }

    func lookup(_ rawName: String) -> SavedLayoutRecipeLookup {
        guard let name = SavedWindowGroup.normalizedName(rawName) else { return .invalidName }
        let key = Self.nameKey(name)
        guard let entry = entries.first(where: {
            SavedWindowGroup.normalizedName($0.recipe.name).map(Self.nameKey) == key
        }) else {
            return .unknown
        }
        guard let group = entry.group else { return .invalid(entry.recipe, entry.issues) }
        return .valid(entry.recipe, group)
    }

    private static func optionIssues(_ recipe: SavedLayoutRecipe) -> [SavedLayoutRecipeDefinitionIssue] {
        var issues: [SavedLayoutRecipeDefinitionIssue] = []
        switch recipe.action {
        case .gatherColumn:
            if let width = recipe.columnWidth, !width.isFinite || !SavedLayoutRecipe.columnWidthRange.contains(width) {
                issues.append(.invalidColumnWidth)
            }
            if recipe.columnWidth != nil, recipe.fullSpan == true {
                issues.append(.conflictingSpan)
            }
        case .summon:
            if recipe.columnWidth != nil { issues.append(.unsupportedOption(.columnWidth)) }
            if recipe.fullSpan != nil { issues.append(.unsupportedOption(.fullSpan)) }
            if recipe.tabbed != nil { issues.append(.unsupportedOption(.tabbed)) }
        }
        switch recipe.focus {
        case .mark:
            if recipe.focusMark.flatMap(SavedWindowGroup.normalizedName) == nil {
                issues.append(.missingFocusMark)
            }
        case .firstMember,
             .keep:
            if recipe.focusMark != nil { issues.append(.unexpectedFocusMark) }
        }
        return issues
    }

    private static func nameKey(_ name: String) -> [UInt8] {
        Array(name.utf8)
    }

    private static func duplicates<T: Hashable>(_ values: [T]) -> Set<T> {
        var seen: Set<T> = []
        var duplicates: Set<T> = []
        for value in values where !seen.insert(value).inserted {
            duplicates.insert(value)
        }
        return duplicates
    }
}
