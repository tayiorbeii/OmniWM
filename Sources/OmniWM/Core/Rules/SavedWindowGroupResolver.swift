// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

struct SavedWindowGroupClauseRef: Hashable, Sendable {
    enum Kind: String, Sendable {
        case include
        case exclude
    }

    let kind: Kind
    let index: Int
}

enum SavedWindowGroupDefinitionIssue: Equatable, Sendable {
    case invalidName
    case duplicateName
    case duplicateID
    case emptyInclusions
    case missingBundleId(SavedWindowGroupClauseRef)
    case invalidTitleRegex(SavedWindowGroupClauseRef, message: String)
    case emptyProfile(SavedWindowGroupClauseRef)
    case unsupportedProfileProvider(SavedWindowGroupClauseRef, bundleId: String)
}

enum SavedWindowGroupFact: String, Equatable, Sendable {
    case application
    case title
    case accessibilityRole
    case profile
}

struct SavedWindowGroupUnresolvedClause: Equatable, Sendable {
    let clause: SavedWindowGroupClauseRef
    let facts: [SavedWindowGroupFact]
}

enum SavedWindowGroupResolvedScope: Equatable, Sendable {
    case activeWorkspace(WorkspaceDescriptor.ID)
    case allWorkspaces
}

struct SavedWindowGroupCandidate: Equatable, Sendable {
    enum Application: Equatable, Sendable {
        case known(bundleId: String?, name: String?)
        case unavailable

        var bundleId: String? {
            if case let .known(bundleId, _) = self { bundleId } else { nil }
        }

        var name: String? {
            if case let .known(_, name) = self { name } else { nil }
        }
    }

    let token: WindowToken
    let workspaceId: WorkspaceDescriptor.ID
    let isAppHidden: Bool
    let application: Application
    let window: AXWindowFacts?
    var profile: SavedWindowGroupProfileFact?

    var capturedTitle: String? {
        guard let window, window.attributeFetchSucceeded else { return nil }
        return window.title
    }
}

struct SavedWindowGroupSnapshot: Equatable, Sendable {
    let scope: SavedWindowGroupResolvedScope
    let candidates: [SavedWindowGroupCandidate]
    let staleTokens: [WindowToken]
}

protocol SavedWindowGroupResolvedWindow {
    var token: WindowToken { get }
    var workspaceId: WorkspaceDescriptor.ID { get }
    var isAppHidden: Bool { get }
    var application: SavedWindowGroupCandidate.Application { get }
    var title: String? { get }
    var profile: SavedWindowGroupProfileFact? { get }
}

struct SavedWindowGroupResolution: Equatable, Sendable {
    enum Status: String, Equatable, Sendable {
        case resolved
        case noMatch
        case incomplete
    }

    struct Member: Equatable, Sendable, SavedWindowGroupResolvedWindow {
        let token: WindowToken
        let workspaceId: WorkspaceDescriptor.ID
        let isAppHidden: Bool
        let clauseIndex: Int
        let unresolvedClauses: [SavedWindowGroupUnresolvedClause]
        var application: SavedWindowGroupCandidate.Application = .unavailable
        var title: String?
        var profile: SavedWindowGroupProfileFact?
    }

    struct UnresolvedCandidate: Equatable, Sendable, SavedWindowGroupResolvedWindow {
        let token: WindowToken
        let workspaceId: WorkspaceDescriptor.ID
        let isAppHidden: Bool
        let clauses: [SavedWindowGroupUnresolvedClause]
        var application: SavedWindowGroupCandidate.Application = .unavailable
        var title: String?
        var profile: SavedWindowGroupProfileFact?
    }

    let group: SavedWindowGroup
    let scope: SavedWindowGroupResolvedScope
    let members: [Member]
    let unresolved: [UnresolvedCandidate]
    let stale: [WindowToken]

    var status: Status {
        if !unresolved.isEmpty || !stale.isEmpty || members.contains(where: { !$0.unresolvedClauses.isEmpty }) {
            return .incomplete
        }
        return members.isEmpty ? .noMatch : .resolved
    }
}

@MainActor
struct CompiledSavedWindowGroupClause {
    let rule: CompiledWindowRule
    let profile: String?
}

struct SavedWindowGroupFactRequirements: Equatable, Sendable {
    let needsWindowFacts: Bool
    let needsTitle: Bool
    let needsProfile: Bool
}

@MainActor
struct CompiledSavedWindowGroup {
    let group: SavedWindowGroup
    let inclusions: [CompiledSavedWindowGroupClause]
    let exclusions: [CompiledSavedWindowGroupClause]

    func windowFactRequirements(
        for application: SavedWindowGroupCandidate.Application
    ) -> SavedWindowGroupFactRequirements {
        let clauses = (inclusions + exclusions).filter { clause in
            guard case let .known(bundleId, name) = application else { return true }
            return clause.rule.matchesApp(bundleId: bundleId, appName: name)
        }
        let needsProfile = clauses.contains { $0.profile != nil }
        return SavedWindowGroupFactRequirements(
            needsWindowFacts: needsProfile
                || clauses.contains { $0.rule.requiresTitle || $0.rule.requiresAccessibilityRole },
            needsTitle: needsProfile || clauses.contains { $0.rule.requiresTitle },
            needsProfile: needsProfile
        )
    }
}

enum SavedWindowGroupLookup {
    case valid(CompiledSavedWindowGroup)
    case invalid(SavedWindowGroup, [SavedWindowGroupDefinitionIssue])
    case unknown
    case invalidName
}

@MainActor
struct SavedWindowGroupCatalog {
    struct Entry {
        let group: SavedWindowGroup
        let issues: [SavedWindowGroupDefinitionIssue]
        let compiled: CompiledSavedWindowGroup?
    }

    let entries: [Entry]

    init(
        groups: [SavedWindowGroup],
        profileBundleIds: Set<String> = ApplicationProfileProviderRegistry.standard.supportedBundleIds
    ) {
        let names = groups.compactMap { SavedWindowGroup.normalizedName($0.name).map(Self.nameKey) }
        let duplicateNames = Self.duplicates(names)
        let duplicateIDs = Self.duplicates(groups.map(\.id))
        entries = groups.map { group in
            var issues: [SavedWindowGroupDefinitionIssue] = []
            if let name = SavedWindowGroup.normalizedName(group.name) {
                if duplicateNames.contains(Self.nameKey(name)) { issues.append(.duplicateName) }
            } else {
                issues.append(.invalidName)
            }
            if duplicateIDs.contains(group.id) { issues.append(.duplicateID) }
            if group.include.isEmpty { issues.append(.emptyInclusions) }
            let inclusions = Self.compile(
                group.include,
                kind: .include,
                profileBundleIds: profileBundleIds,
                issues: &issues
            )
            let exclusions = Self.compile(
                group.exclude,
                kind: .exclude,
                profileBundleIds: profileBundleIds,
                issues: &issues
            )
            let compiled = issues.isEmpty
                ? CompiledSavedWindowGroup(group: group, inclusions: inclusions, exclusions: exclusions)
                : nil
            return Entry(group: group, issues: issues, compiled: compiled)
        }
    }

    func lookup(_ rawName: String) -> SavedWindowGroupLookup {
        guard let name = SavedWindowGroup.normalizedName(rawName) else { return .invalidName }
        let key = Self.nameKey(name)
        guard let entry = entries.first(where: {
            SavedWindowGroup.normalizedName($0.group.name).map(Self.nameKey) == key
        }) else {
            return .unknown
        }
        guard let compiled = entry.compiled else { return .invalid(entry.group, entry.issues) }
        return .valid(compiled)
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

    private static func compile(
        _ matchers: [SavedWindowGroupMatcher],
        kind: SavedWindowGroupClauseRef.Kind,
        profileBundleIds: Set<String>,
        issues: inout [SavedWindowGroupDefinitionIssue]
    ) -> [CompiledSavedWindowGroupClause] {
        matchers.enumerated().compactMap { index, matcher in
            let clause = SavedWindowGroupClauseRef(kind: kind, index: index)
            let rule = matcher.appRule
            if !rule.hasBundleId {
                issues.append(.missingBundleId(clause))
            }
            var regexErrors: [UUID: String] = [:]
            let compiled = CompiledWindowRule.compile(
                rule: rule,
                source: .user,
                order: index,
                invalidRegexMessagesByRuleId: &regexErrors
            )
            if let message = regexErrors[rule.id] {
                issues.append(.invalidTitleRegex(clause, message: message))
            }
            if let profile = matcher.profile {
                if profile.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    issues.append(.emptyProfile(clause))
                }
                if rule.hasBundleId, !profileBundleIds.contains(matcher.bundleId) {
                    issues.append(.unsupportedProfileProvider(clause, bundleId: matcher.bundleId))
                }
            }
            return compiled.map { CompiledSavedWindowGroupClause(rule: $0, profile: matcher.profile) }
        }
    }
}

@MainActor
enum SavedWindowGroupResolver {
    private enum ClauseOutcome {
        case matched
        case notMatched
        case unresolved([SavedWindowGroupFact])
    }

    static func resolve(
        _ group: CompiledSavedWindowGroup,
        in snapshot: SavedWindowGroupSnapshot
    ) -> SavedWindowGroupResolution {
        var members: [SavedWindowGroupResolution.Member] = []
        var unresolved: [SavedWindowGroupResolution.UnresolvedCandidate] = []
        var seen: Set<WindowToken> = []

        for candidate in snapshot.candidates where isInScope(candidate, snapshot.scope) {
            guard seen.insert(candidate.token).inserted else { continue }
            let exclusions = outcomes(of: group.exclusions, kind: .exclude, for: candidate)
            if exclusions.firstMatch != nil { continue }
            let inclusions = outcomes(of: group.inclusions, kind: .include, for: candidate)
            guard let clauseIndex = inclusions.firstMatch else {
                if !inclusions.unresolved.isEmpty {
                    unresolved.append(unresolvedCandidate(candidate, clauses: inclusions.unresolved))
                }
                continue
            }
            if !exclusions.unresolved.isEmpty {
                unresolved.append(unresolvedCandidate(candidate, clauses: exclusions.unresolved))
                continue
            }
            members.append(.init(
                token: candidate.token,
                workspaceId: candidate.workspaceId,
                isAppHidden: candidate.isAppHidden,
                clauseIndex: clauseIndex,
                unresolvedClauses: inclusions.unresolved,
                application: candidate.application,
                title: candidate.capturedTitle,
                profile: candidate.profile
            ))
        }

        return SavedWindowGroupResolution(
            group: group.group,
            scope: snapshot.scope,
            members: members.sorted {
                ($0.clauseIndex, $0.token.pid, $0.token.windowId) < ($1.clauseIndex, $1.token.pid, $1.token.windowId)
            },
            unresolved: unresolved.sorted { tokenOrder($0.token, $1.token) },
            stale: Set(snapshot.staleTokens).subtracting(seen).sorted(by: tokenOrder)
        )
    }

    private static func unresolvedCandidate(
        _ candidate: SavedWindowGroupCandidate,
        clauses: [SavedWindowGroupUnresolvedClause]
    ) -> SavedWindowGroupResolution.UnresolvedCandidate {
        SavedWindowGroupResolution.UnresolvedCandidate(
            token: candidate.token,
            workspaceId: candidate.workspaceId,
            isAppHidden: candidate.isAppHidden,
            clauses: clauses,
            application: candidate.application,
            title: candidate.capturedTitle,
            profile: candidate.profile
        )
    }

    private static func isInScope(
        _ candidate: SavedWindowGroupCandidate,
        _ scope: SavedWindowGroupResolvedScope
    ) -> Bool {
        switch scope {
        case .allWorkspaces:
            true
        case let .activeWorkspace(workspaceId):
            candidate.workspaceId == workspaceId
        }
    }

    private static func tokenOrder(_ lhs: WindowToken, _ rhs: WindowToken) -> Bool {
        (lhs.pid, lhs.windowId) < (rhs.pid, rhs.windowId)
    }

    private static func outcomes(
        of clauses: [CompiledSavedWindowGroupClause],
        kind: SavedWindowGroupClauseRef.Kind,
        for candidate: SavedWindowGroupCandidate
    ) -> (firstMatch: Int?, unresolved: [SavedWindowGroupUnresolvedClause]) {
        var firstMatch: Int?
        var unresolved: [SavedWindowGroupUnresolvedClause] = []
        for (index, clause) in clauses.enumerated() {
            switch outcome(of: clause, for: candidate) {
            case .matched:
                firstMatch = firstMatch ?? index
            case .notMatched:
                continue
            case let .unresolved(facts):
                unresolved.append(.init(clause: .init(kind: kind, index: index), facts: facts))
            }
        }
        return (firstMatch, unresolved)
    }

    private static func outcome(
        of clause: CompiledSavedWindowGroupClause,
        for candidate: SavedWindowGroupCandidate
    ) -> ClauseOutcome {
        let rule = clause.rule
        var unavailable: [SavedWindowGroupFact] = []
        switch candidate.application {
        case let .known(bundleId, name):
            guard rule.matchesApp(bundleId: bundleId, appName: name) else { return .notMatched }
        case .unavailable:
            unavailable.append(.application)
        }

        let window = candidate.window.flatMap { $0.attributeFetchSucceeded ? $0 : nil }
        if rule.requiresTitle {
            if let title = window?.title {
                guard rule.matchesTitle(title) else { return .notMatched }
            } else {
                unavailable.append(.title)
            }
        }
        if rule.requiresAccessibilityRole {
            guard let window else {
                unavailable.append(.accessibilityRole)
                return .unresolved(unavailable)
            }
            let roleUnreadable = rule.requiresRole && window.roleReadFailed
            let subroleUnreadable = rule.requiresSubrole && window.subroleReadFailed
            if !roleUnreadable, !rule.matchesRole(window.role) { return .notMatched }
            if !subroleUnreadable, !rule.matchesSubrole(window.subrole) { return .notMatched }
            if roleUnreadable || subroleUnreadable { unavailable.append(.accessibilityRole) }
        }
        if let criterion = clause.profile {
            switch profileOutcome(criterion, candidate.profile) {
            case .matched:
                break
            case .notMatched:
                return .notMatched
            case .unresolved:
                unavailable.append(.profile)
            }
        }
        return unavailable.isEmpty ? .matched : .unresolved(unavailable)
    }

    private static func profileOutcome(
        _ criterion: String,
        _ fact: SavedWindowGroupProfileFact?
    ) -> ClauseOutcome {
        guard case let .known(profiles) = fact, !profiles.isEmpty else { return .unresolved([.profile]) }
        let selected = profiles.filter { $0.isSelected(by: criterion) }
        if selected.count == profiles.count { return .matched }
        return selected.isEmpty ? .notMatched : .unresolved([.profile])
    }
}
