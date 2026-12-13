// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
import Observation
import OmniWMLauncherSPI

enum CommandPaletteScriptItemSource: Int, CaseIterable, Equatable, Hashable, Sendable {
    case featuredAction = 0
    case omniScript = 1
    case scriptCommand = 2
    case layoutRecipe = 3
    case launcherEntry = 4
    case builtInCommand = 5

    var sectionTitle: String {
        switch self {
        case .featuredAction: "Featured Actions"
        case .omniScript: "Scripts"
        case .scriptCommand: "Script Commands"
        case .layoutRecipe: "Layout Recipes"
        case .launcherEntry: "Saved Launcher"
        case .builtInCommand: "Commands"
        }
    }
}

struct CommandPaletteScriptItem: Identifiable, Equatable {
    enum Payload: Equatable {
        case command(HotkeyCommand, String)
        case omniScript(OmniScriptDefinition)
        case layoutRecipe(String)
        case launcherEntry(LauncherEntry)
    }

    let id: String
    let source: CommandPaletteScriptItemSource
    let title: String
    let subtitle: String
    let symbol: String
    let badgeText: String
    let shortcut: String?
    let keywords: [String]
    let modifiedAt: Date?
    let launchTargetID: String
    let payload: Payload
}

@MainActor
@Observable
final class CommandPaletteScriptBrowser {
    private(set) var items: [CommandPaletteScriptItem] = []

    func load(_ items: [CommandPaletteScriptItem]) {
        self.items = items
    }

    func clear() {
        items = []
    }
}

enum OmniScriptQuickSearchRanker {
    static func rank(
        _ items: [CommandPaletteScriptItem],
        query rawQuery: String,
        launchHistory: [String: [Date]] = [:],
        shortcutTargetID: String? = nil,
        language: String = Locale.preferredLanguages.first ?? "en",
        forceFallback: Bool = false
    ) -> [CommandPaletteScriptItem] {
        let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return items }
        guard !forceFallback, let evaluator = omniwm_spotlight_evaluator_create(query, language) else {
            return fallbackRank(items, query: query, shortcutTargetID: shortcutTargetID)
        }
        defer { omniwm_spotlight_evaluator_release(evaluator) }
        let termCount = Int(omniwm_spotlight_query_term_count(evaluator))
        guard termCount > 0 else {
            return fallbackRank(items, query: query, shortcutTargetID: shortcutTargetID)
        }

        let byID = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let candidates = items.map { candidate(for: $0, launchDates: launchHistory[$0.launchTargetID] ?? []) }
        let shortcuts = shortcutTargetID.flatMap { target in
            items.first { $0.launchTargetID == target }.map { [query.localizedLowercase: $0.id] }
        } ?? [:]

        let ranked = SpotlightRanking.rank(
            query: query,
            termCount: termCount,
            candidates: candidates,
            shortcuts: shortcuts,
            match: SpotlightRanking.shimMatcher(evaluator)
        )
        return ranked.compactMap { byID[$0.id] }
    }

    private static func candidate(
        for item: CommandPaletteScriptItem,
        launchDates: [Date]
    ) -> SpotlightRanking.Candidate {
        let alternates = ActionCatalog.uniqueTerms([item.subtitle, item.badgeText] + item.keywords)
        let foldedAlternates = alternates.map(SpotlightRanking.fold)
        var engagement = SpotlightRanking.Engagement()
        engagement.inSpotlightDates = launchDates
        engagement.useCount = launchDates.count
        return SpotlightRanking.Candidate(
            id: item.id,
            fields: SpotlightRanking.Fields(
                displayName: item.title,
                alternateNames: alternates,
                foldedAlternateNames: foldedAlternates,
                identifier: item.id,
                initials: initials(item.title),
                description: item.subtitle
            ),
            resultType: resultType(for: item.source),
            engagement: engagement,
            modifiedDate: item.modifiedAt
        )
    }

    private static func resultType(for source: CommandPaletteScriptItemSource) -> SpotlightRanking.ResultType {
        switch source {
        case .featuredAction,
             .omniScript:
            .application
        case .scriptCommand,
             .layoutRecipe,
             .launcherEntry:
            .folder
        case .builtInCommand:
            .other
        }
    }

    private static func initials(_ text: String) -> String {
        String(text.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).compactMap(\.first))
    }

    static func fallbackRank(
        _ items: [CommandPaletteScriptItem],
        query: String,
        shortcutTargetID: String? = nil
    ) -> [CommandPaletteScriptItem] {
        let foldedQuery = SpotlightRanking.fold(query)
        let terms = foldedQuery.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !terms.isEmpty else { return items }

        var scored: [(item: CommandPaletteScriptItem, score: Double)] = []
        scored.reserveCapacity(items.count)
        for item in items {
            guard let base = fallbackScore(item, foldedQuery: foldedQuery, terms: terms) else { continue }
            let shortcutBoost = item.launchTargetID == shortcutTargetID ? 10_000.0 : 0.0
            let tierBoost = Double(CommandPaletteScriptItemSource.allCases.count - item.source.rawValue) * 5.0
            scored.append((item, base + shortcutBoost + tierBoost))
        }
        return scored.sorted { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            if lhs.item.source.rawValue != rhs.item.source.rawValue {
                return lhs.item.source.rawValue < rhs.item.source.rawValue
            }
            let titleOrder = lhs.item.title.localizedStandardCompare(rhs.item.title)
            return titleOrder == .orderedSame ? lhs.item.id < rhs.item.id : titleOrder == .orderedAscending
        }.map(\.item)
    }

    private static func fallbackScore(
        _ item: CommandPaletteScriptItem,
        foldedQuery: String,
        terms: [String]
    ) -> Double? {
        let title = SpotlightRanking.fold(item.title)
        let searchable = [title, SpotlightRanking.fold(item.subtitle), SpotlightRanking.fold(item.badgeText)]
            + item.keywords.map(SpotlightRanking.fold)
        guard terms.allSatisfy({ term in searchable.contains { $0.contains(term) } }) else { return nil }
        if title == foldedQuery { return 1000 }
        if title.hasPrefix(foldedQuery) { return 800 }
        if matchesWordBoundary(title: title, query: foldedQuery) { return 700 }
        if title.contains(foldedQuery) { return 600 }
        if terms.allSatisfy({ title.contains($0) }) { return 450 }
        return 250
    }

    private static func matchesWordBoundary(title: String, query: String) -> Bool {
        let words = title.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        return words.contains { $0.hasPrefix(query) }
    }
}
