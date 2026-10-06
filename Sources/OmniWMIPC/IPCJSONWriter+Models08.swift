// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

extension IPCJSONWriter {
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

    mutating func value(_ value: borrowing IPCWindowGroupResolution) throws {
        begin(123)
        var first = true
        self.key("id", &first)
        try self.value(value.id)
        self.key("members", &first)
        try self.value(value.members)
        self.key("name", &first)
        try self.value(value.name)
        self.key("scope", &first)
        try self.value(value.scope)
        self.key("stale", &first)
        try self.value(value.stale)
        self.key("status", &first)
        try self.value(value.status)
        self.key("unresolved", &first)
        try self.value(value.unresolved)
        if let fieldValue = value.workspace {
            self.key("workspace", &first)
            try self.value(fieldValue)
        }
        end(125)
    }

    mutating func value(_ value: borrowing IPCAXWriteMetricsBucket) throws {
        begin(123)
        var first = true
        if let fieldValue = value.app {
            self.key("app", &first)
            try self.value(fieldValue)
        }
        if let fieldValue = value.bundleId {
            self.key("bundleId", &first)
            try self.value(fieldValue)
        }
        self.key("context", &first)
        try self.value(value.context)
        self.key("count", &first)
        try self.value(value.count)
        self.key("failureCount", &first)
        try self.value(value.failureCount)
        self.key("lane", &first)
        try self.value(value.lane)
        self.key("maxMicroseconds", &first)
        try self.value(value.maxMicroseconds)
        self.key("meanMicroseconds", &first)
        try self.value(value.meanMicroseconds)
        self.key("pid", &first)
        try self.value(value.pid)
        self.key("totalMicroseconds", &first)
        try self.value(value.totalMicroseconds)
        end(125)
    }

    mutating func value(_ value: borrowing [IPCAXWriteMetricsBucket]) throws {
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

    mutating func value(_ value: borrowing IPCAXWriteMetrics) throws {
        begin(123)
        var first = true
        self.key("byApp", &first)
        try self.value(value.byApp)
        self.key("count", &first)
        try self.value(value.count)
        self.key("failureCount", &first)
        try self.value(value.failureCount)
        self.key("maxMicroseconds", &first)
        try self.value(value.maxMicroseconds)
        self.key("meanMicroseconds", &first)
        try self.value(value.meanMicroseconds)
        self.key("totalMicroseconds", &first)
        try self.value(value.totalMicroseconds)
        end(125)
    }

    mutating func value(_ value: borrowing IPCDisplayTickMetrics) throws {
        begin(123)
        var first = true
        self.key("completionPastTargetCount", &first)
        try self.value(value.completionPastTargetCount)
        self.key("longTimestampGapCount", &first)
        try self.value(value.longTimestampGapCount)
        self.key("maxIntervalMicroseconds", &first)
        try self.value(value.maxIntervalMicroseconds)
        self.key("maxWorkMicroseconds", &first)
        try self.value(value.maxWorkMicroseconds)
        self.key("meanWorkMicroseconds", &first)
        try self.value(value.meanWorkMicroseconds)
        self.key("minCompletionSlackMicroseconds", &first)
        try self.value(value.minCompletionSlackMicroseconds)
        self.key("minEntrySlackMicroseconds", &first)
        try self.value(value.minEntrySlackMicroseconds)
        self.key("tickCount", &first)
        try self.value(value.tickCount)
        self.key("timingAnomalyCount", &first)
        try self.value(value.timingAnomalyCount)
        self.key("timingAnomalyPercent", &first)
        try self.value(value.timingAnomalyPercent)
        self.key("workExceededNominalPeriodCount", &first)
        try self.value(value.workExceededNominalPeriodCount)
        end(125)
    }

    mutating func value(_ value: borrowing IPCLayoutBuildMetrics) throws {
        begin(123)
        var first = true
        self.key("completedRelayoutCycles", &first)
        try self.value(value.completedRelayoutCycles)
        self.key("totalBuilds", &first)
        try self.value(value.totalBuilds)
        end(125)
    }
}
