// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

extension CommandPalettePresentation {
    static func groupResolutionSummary(
        _ outcome: Result<SavedWindowGroupResolution, SavedWindowGroupQueryFailure>
    ) -> String {
        switch outcome {
        case let .success(resolution):
            switch resolution.status {
            case .resolved:
                "Resolved: \(resolution.members.count) matched"
            case .noMatch:
                "No matching windows"
            case .incomplete:
                "Incomplete: \(resolution.members.count) matched, \(resolution.unresolved.count) unresolved, \(resolution.stale.count) stale"
            }
        case .failure(.invalidName):
            "Invalid group name"
        case .failure(.unknownGroup):
            "This group is no longer in settings"
        case .failure(.invalidDefinition):
            "Invalid definition: fix it in settings.luau"
        case .failure(.scopeUnavailable(.noFocusedMonitor)):
            "No focused monitor: the active workspace is unavailable"
        case .failure(.scopeUnavailable(.noActiveWorkspace)):
            "The focused monitor has no active workspace"
        }
    }

    static func groupClauseSummary(_ group: SavedWindowGroup) -> String {
        let include = group.include.count == 1 ? "1 inclusion" : "\(group.include.count) inclusions"
        let exclude = group.exclude.count == 1 ? "1 exclusion" : "\(group.exclude.count) exclusions"
        return "\(include), \(exclude)"
    }

    static func groupScopeDescription(_ scope: SavedWindowGroupScope) -> String {
        switch scope {
        case .activeWorkspace:
            "Active workspace on the focused monitor"
        case .allWorkspaces:
            "All workspaces"
        }
    }

    static func groupClauseLabel(_ clause: SavedWindowGroupClauseRef) -> String {
        "\(clause.kind.rawValue)[\(clause.index)]"
    }

    static func groupMatcherDescription(_ matcher: SavedWindowGroupMatcher) -> String {
        var parts = [matcher.bundleId.isEmpty ? "No bundle ID" : matcher.bundleId]
        if let appName = matcher.appNameSubstring, !appName.isEmpty {
            parts.append("app contains \"\(appName)\"")
        }
        if let title = matcher.titleSubstring, !title.isEmpty {
            parts.append("title contains \"\(title)\"")
        }
        if let regex = matcher.titleRegex, !regex.isEmpty {
            parts.append("title matches /\(regex)/")
        }
        if let role = matcher.axRole, !role.isEmpty {
            parts.append("role \(role)")
        }
        if let subrole = matcher.axSubrole, !subrole.isEmpty {
            parts.append("subrole \(subrole)")
        }
        if let profile = matcher.profile {
            parts.append("profile \"\(profile)\"")
        }
        return parts.joined(separator: " · ")
    }

    static func groupIssueDescription(_ issue: SavedWindowGroupDefinitionIssue) -> String {
        switch issue {
        case .invalidName:
            "The name is empty or contains control characters."
        case .duplicateName:
            "Another group uses the same name."
        case .duplicateID:
            "Another group uses the same ID."
        case .emptyInclusions:
            "The group has no inclusion clauses."
        case let .missingBundleId(clause):
            "\(groupClauseLabel(clause)) has no bundle ID."
        case let .invalidTitleRegex(clause, message):
            "\(groupClauseLabel(clause)) has an invalid title regex: \(message)"
        case let .emptyProfile(clause):
            "\(groupClauseLabel(clause)) has an empty profile."
        case let .unsupportedProfileProvider(clause, bundleId):
            "\(groupClauseLabel(clause)) selects a profile, but \(bundleId) has no profile provider."
        }
    }

    static func groupMissingFactsDescription(_ clauses: [SavedWindowGroupUnresolvedClause]) -> String {
        clauses.map { unresolved in
            let facts = unresolved.facts.map { fact in
                switch fact {
                case .application:
                    "app identity"
                case .title:
                    "title"
                case .accessibilityRole:
                    "accessibility role"
                case .profile:
                    "profile"
                }
            }
            return "\(groupClauseLabel(unresolved.clause)) needs \(facts.joined(separator: ", "))"
        }
        .joined(separator: "; ")
    }

    static func groupProfileDescription(_ fact: SavedWindowGroupProfileFact?) -> String? {
        switch fact {
        case nil:
            nil
        case let .known(profiles) where profiles.count == 1:
            "Profile \(profiles[0].name)"
        case let .known(profiles):
            "Ambiguous profile: \(profiles.map(\.name).joined(separator: " or "))"
        case .unavailable(.profileDataUnavailable):
            "Profile unknown: profile data unavailable"
        case .unavailable(.windowTitleUnavailable):
            "Profile unknown: window title unavailable"
        case .unavailable(.unrecognizedWindowTitle):
            "Profile unknown: window title not recognized"
        }
    }
}
