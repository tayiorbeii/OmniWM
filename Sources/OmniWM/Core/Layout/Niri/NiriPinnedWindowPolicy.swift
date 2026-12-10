// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

enum NiriPinnedLaneSide: String, Codable, CaseIterable, Identifiable, Sendable {
    case left
    case right

    var id: String {
        rawValue
    }
}

enum NiriPinnedFollowScope: String, Codable, CaseIterable, Identifiable, Sendable {
    case window
    case column

    var id: String {
        rawValue
    }
}

enum NiriPinnedFollowConflict: String, Codable, CaseIterable, Identifiable, Sendable {
    case stack
    case replace
    case stayHome

    var id: String {
        rawValue
    }
}

struct NiriPinnedWindowPolicy: Equatable, Sendable {
    var laneSide = NiriPinnedLaneSide.left
    var followsWorkspaces = true
    var followScope = NiriPinnedFollowScope.window
    var followConflict = NiriPinnedFollowConflict.stack
}
