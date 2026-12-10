// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

extension IPCJSONWriter {
    mutating func value(_ value: borrowing IPCWindowGroupMatcher) throws {
        begin(123)
        var first = true
        if let fieldValue = value.appNameSubstring {
            self.key("appNameSubstring", &first)
            try self.value(fieldValue)
        }
        if let fieldValue = value.axRole {
            self.key("axRole", &first)
            try self.value(fieldValue)
        }
        if let fieldValue = value.axSubrole {
            self.key("axSubrole", &first)
            try self.value(fieldValue)
        }
        self.key("bundleId", &first)
        try self.value(value.bundleId)
        if let fieldValue = value.profile {
            self.key("profile", &first)
            try self.value(fieldValue)
        }
        if let fieldValue = value.titleRegex {
            self.key("titleRegex", &first)
            try self.value(fieldValue)
        }
        if let fieldValue = value.titleSubstring {
            self.key("titleSubstring", &first)
            try self.value(fieldValue)
        }
        end(125)
    }

    mutating func value(_ value: borrowing [IPCWindowGroupMatcher]) throws {
        begin(91)
        var first = true
        let span = value.span
        var index = 0
        while index < span.count {
            item(&first)
            try self.value(span[index])
            index += 1
        }
        end(93)
    }

    mutating func value(_ value: borrowing IPCWindowGroupClauseKind) throws {
        try self.value(value.rawValue)
    }

    mutating func value(_ value: borrowing IPCWindowGroupClauseRef) throws {
        begin(123)
        var first = true
        self.key("index", &first)
        try self.value(value.index)
        self.key("kind", &first)
        try self.value(value.kind)
        end(125)
    }

    mutating func value(_ value: borrowing IPCWindowGroupIssueCode) throws {
        try self.value(value.rawValue)
    }

    mutating func value(_ value: borrowing IPCWindowGroupIssue) throws {
        begin(123)
        var first = true
        if let fieldValue = value.clause {
            self.key("clause", &first)
            try self.value(fieldValue)
        }
        self.key("code", &first)
        try self.value(value.code)
        if let fieldValue = value.message {
            self.key("message", &first)
            try self.value(fieldValue)
        }
        end(125)
    }

    mutating func value(_ value: borrowing [IPCWindowGroupIssue]) throws {
        begin(91)
        var first = true
        let span = value.span
        var index = 0
        while index < span.count {
            item(&first)
            try self.value(span[index])
            index += 1
        }
        end(93)
    }

    mutating func value(_ value: borrowing IPCWindowGroupDefinition) throws {
        begin(123)
        var first = true
        self.key("exclude", &first)
        try self.value(value.exclude)
        self.key("id", &first)
        try self.value(value.id)
        self.key("include", &first)
        try self.value(value.include)
        self.key("issues", &first)
        try self.value(value.issues)
        self.key("name", &first)
        try self.value(value.name)
        self.key("scope", &first)
        try self.value(value.scope)
        end(125)
    }

    mutating func value(_ value: borrowing IPCWindowGroupProfile) throws {
        begin(123)
        var first = true
        self.key("id", &first)
        try self.value(value.id)
        self.key("name", &first)
        try self.value(value.name)
        end(125)
    }

    mutating func value(_ value: borrowing [IPCWindowGroupProfile]) throws {
        begin(91)
        var first = true
        let span = value.span
        var index = 0
        while index < span.count {
            item(&first)
            try self.value(span[index])
            index += 1
        }
        end(93)
    }

    mutating func value(_ value: borrowing IPCWindowGroupProfileUnavailableReason) throws {
        try self.value(value.rawValue)
    }

    mutating func value(_ value: borrowing IPCWindowGroupProfileStatus) throws {
        try self.value(value.rawValue)
    }

    mutating func value(_ value: borrowing IPCWindowGroupProfileFact) throws {
        begin(123)
        var first = true
        self.key("profiles", &first)
        try self.value(value.profiles)
        if let fieldValue = value.reason {
            self.key("reason", &first)
            try self.value(fieldValue)
        }
        self.key("status", &first)
        try self.value(value.status)
        end(125)
    }

    mutating func value(_ value: borrowing IPCWindowGroupFact) throws {
        try self.value(value.rawValue)
    }

    mutating func value(_ value: borrowing [IPCWindowGroupFact]) throws {
        begin(91)
        var first = true
        let span = value.span
        var index = 0
        while index < span.count {
            item(&first)
            try self.value(span[index])
            index += 1
        }
        end(93)
    }

    mutating func value(_ value: borrowing IPCWindowGroupUnresolvedClause) throws {
        begin(123)
        var first = true
        self.key("clause", &first)
        try self.value(value.clause)
        self.key("facts", &first)
        try self.value(value.facts)
        end(125)
    }

    mutating func value(_ value: borrowing [IPCWindowGroupUnresolvedClause]) throws {
        begin(91)
        var first = true
        let span = value.span
        var index = 0
        while index < span.count {
            item(&first)
            try self.value(span[index])
            index += 1
        }
        end(93)
    }

    mutating func value(_ value: borrowing IPCWindowGroupWindow) throws {
        begin(123)
        var first = true
        if let fieldValue = value.app {
            self.key("app", &first)
            try self.value(fieldValue)
        }
        self.key("id", &first)
        try self.value(value.id)
        self.key("isAppHidden", &first)
        try self.value(value.isAppHidden)
        if let fieldValue = value.matchedClause {
            self.key("matchedClause", &first)
            try self.value(fieldValue)
        }
        if let fieldValue = value.profile {
            self.key("profile", &first)
            try self.value(fieldValue)
        }
        if let fieldValue = value.title {
            self.key("title", &first)
            try self.value(fieldValue)
        }
        self.key("unresolvedClauses", &first)
        try self.value(value.unresolvedClauses)
        if let fieldValue = value.workspace {
            self.key("workspace", &first)
            try self.value(fieldValue)
        }
        end(125)
    }

    mutating func value(_ value: borrowing [IPCWindowGroupWindow]) throws {
        begin(91)
        var first = true
        let span = value.span
        var index = 0
        while index < span.count {
            item(&first)
            try self.value(span[index])
            index += 1
        }
        end(93)
    }

    mutating func value(_ value: borrowing IPCWindowGroupResolutionStatus) throws {
        try self.value(value.rawValue)
    }
}
