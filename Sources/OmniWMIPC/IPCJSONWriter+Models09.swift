// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

extension IPCJSONWriter {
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

    mutating func value(_ value: borrowing IPCWindowRecipeAction) throws {
        try self.value(value.rawValue)
    }

    mutating func value(_ value: borrowing IPCWindowRecipeFocus) throws {
        try self.value(value.rawValue)
    }

    mutating func value(_ value: borrowing IPCWindowRecipeIssueCode) throws {
        try self.value(value.rawValue)
    }

    mutating func value(_ value: borrowing IPCWindowRecipeOption) throws {
        try self.value(value.rawValue)
    }

    mutating func value(_ value: borrowing IPCWindowRecipeIssue) throws {
        begin(123)
        var first = true
        self.key("code", &first)
        try self.value(value.code)
        if let fieldValue = value.option {
            self.key("option", &first)
            try self.value(fieldValue)
        }
        end(125)
    }

    mutating func value(_ value: borrowing [IPCWindowRecipeIssue]) throws {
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

    mutating func value(_ value: borrowing IPCWindowRecipeDefinition) throws {
        begin(123)
        var first = true
        self.key("action", &first)
        try self.value(value.action)
        if let fieldValue = value.columnWidth {
            self.key("columnWidth", &first)
            try self.value(fieldValue)
        }
        self.key("focus", &first)
        try self.value(value.focus)
        if let fieldValue = value.focusMark {
            self.key("focusMark", &first)
            try self.value(fieldValue)
        }
        if let fieldValue = value.fullSpan {
            self.key("fullSpan", &first)
            try self.value(fieldValue)
        }
        self.key("group", &first)
        try self.value(value.group)
        self.key("id", &first)
        try self.value(value.id)
        self.key("issues", &first)
        try self.value(value.issues)
        self.key("name", &first)
        try self.value(value.name)
        if let fieldValue = value.tabbed {
            self.key("tabbed", &first)
            try self.value(fieldValue)
        }
        end(125)
    }

    mutating func value(_ value: borrowing [IPCWindowRecipeDefinition]) throws {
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

    mutating func value(_ value: borrowing IPCWindowRecipesResult) throws {
        begin(123)
        var first = true
        self.key("recipes", &first)
        try self.value(value.recipes)
        end(125)
    }

    mutating func value(_ value: borrowing IPCWindowRecipeStep) throws {
        try self.value(value.rawValue)
    }

    mutating func value(_ value: borrowing IPCWindowRecipeOutcome) throws {
        try self.value(value.rawValue)
    }

    mutating func value(_ value: borrowing IPCWindowRecipeReason) throws {
        try self.value(value.rawValue)
    }

    mutating func value(_ value: borrowing IPCWindowRecipeStepStatus) throws {
        try self.value(value.rawValue)
    }

    mutating func value(_ value: borrowing IPCWindowRecipeStepResult) throws {
        begin(123)
        var first = true
        self.key("status", &first)
        try self.value(value.status)
        self.key("step", &first)
        try self.value(value.step)
        end(125)
    }

    mutating func value(_ value: borrowing [IPCWindowRecipeStepResult]) throws {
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

    mutating func value(_ value: borrowing IPCWindowRecipeWindowStatus) throws {
        try self.value(value.rawValue)
    }

    mutating func value(_ value: borrowing IPCWindowRecipeWindowResult) throws {
        begin(123)
        var first = true
        if let fieldValue = value.reason {
            self.key("reason", &first)
            try self.value(fieldValue)
        }
        self.key("status", &first)
        try self.value(value.status)
        self.key("windowId", &first)
        try self.value(value.windowId)
        end(125)
    }

    mutating func value(_ value: borrowing [IPCWindowRecipeWindowResult]) throws {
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

    mutating func value(_ value: borrowing IPCWindowRecipeApplyResult) throws {
        begin(123)
        var first = true
        self.key("action", &first)
        try self.value(value.action)
        if let fieldValue = value.failedStep {
            self.key("failedStep", &first)
            try self.value(fieldValue)
        }
        self.key("group", &first)
        try self.value(value.group)
        if let fieldValue = value.groupStatus {
            self.key("groupStatus", &first)
            try self.value(fieldValue)
        }
        self.key("outcome", &first)
        try self.value(value.outcome)
        if let fieldValue = value.reason {
            self.key("reason", &first)
            try self.value(fieldValue)
        }
        self.key("recipe", &first)
        try self.value(value.recipe)
        self.key("steps", &first)
        try self.value(value.steps)
        self.key("windows", &first)
        try self.value(value.windows)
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
}
