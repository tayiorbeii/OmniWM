// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

enum WindowSwitcherTitle {
    static func label(appName: String, title: String) -> String {
        let app = appName.trimmingCharacters(in: .whitespacesAndNewlines)
        var detail = flattenedDetail(from: title)
        guard !detail.isEmpty, detail.caseInsensitiveCompare(app) != .orderedSame else { return app }
        for separator in [" — ", " – ", " - "] {
            if detail.hasPrefix(app + separator) { return detail }
            if detail.hasSuffix(separator + app) {
                detail.removeLast(separator.count + app.count)
                break
            }
        }
        return "\(app) — \(detail)"
    }

    static func label(appName: String, title: String, profileName: String?) -> String {
        guard let profile = profileName?.trimmingCharacters(in: .whitespacesAndNewlines), !profile.isEmpty else {
            return label(appName: appName, title: title)
        }
        let app = appName.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = "\(app) · \(profile)"
        let stripped = ChromeProfileResolver.strippingChromeProductSuffix(from: title)
        let detail = flattenedDetail(from: stripped)
        guard !detail.isEmpty, detail.caseInsensitiveCompare(app) != .orderedSame else { return prefix }
        return "\(prefix) — \(detail)"
    }

    private static func flattenedDetail(from title: String) -> String {
        var detail = title.split(whereSeparator: \.isNewline).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if detail.hasPrefix("/") {
            detail = (detail as NSString).lastPathComponent
        }
        return detail
    }
}
