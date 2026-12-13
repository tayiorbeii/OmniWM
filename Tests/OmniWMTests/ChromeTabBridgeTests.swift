// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import ApplicationServices
import Foundation
@testable import OmniWM
import XCTest

private struct StubAppleScriptExecutor: ChromeAppleScriptExecutor {
    let handler: @Sendable (String) throws -> String

    func run(script: String, timeout _: Duration) async throws -> String {
        try handler(script)
    }
}

@MainActor
final class ChromeTabBridgeTests: XCTestCase {
    func testAppleScriptParserHandlesNestedListsAndEscapedStringsWithBraces() throws {
        let raw = #"{ {101, 102}, {1, 2}, {"Docs {v1}, \"Final\" - Google Chrome", "Inbox"}, {{"11", "12"}, {"21"}}, {{"Title {a, b}", "Line1\nLine2"}, {"Mail"}}, {{"https://example.com/{id}", "https://example.com/2"}, {"https://mail.example.com"}} }"#

        let tabs = try ChromeAppleScriptBridge.parseTabsSnapshot(raw)

        XCTAssertEqual(tabs.count, 3)
        XCTAssertEqual(tabs[0], ChromeTabRecord(
            tabId: "11",
            chromeWindowId: "101",
            title: "Title {a, b}",
            url: "https://example.com/{id}",
            isActiveInWindow: true,
            windowName: #"Docs {v1}, "Final" - Google Chrome"#
        ))
        XCTAssertEqual(tabs[1].title, "Line1\nLine2")
        XCTAssertFalse(tabs[1].isActiveInWindow)
        XCTAssertEqual(tabs[2].chromeWindowId, "102")
        XCTAssertFalse(tabs[2].isActiveInWindow)
    }

    func testAppleScriptSnapshotRejectsMismatchedCountsAndDuplicateTabIds() {
        let mismatched = #"{{101, 102}, {1}, {"A"}, {{"11"}}, {{"Title"}}, {{"https://a.test"}}}"#
        XCTAssertThrowsError(try ChromeAppleScriptBridge.parseTabsSnapshot(mismatched))

        let duplicateTab = #"{{101}, {1}, {"A"}, {{"11", "11"}}, {{"One", "Two"}}, {{"https://a.test", "https://b.test"}}}"#
        XCTAssertThrowsError(try ChromeAppleScriptBridge.parseTabsSnapshot(duplicateTab))

        let nonNumericWindow = #"{{abc}, {1}, {"A"}, {{"11"}}, {{"One"}}, {{"https://a.test"}}}"#
        XCTAssertThrowsError(try ChromeAppleScriptBridge.parseTabsSnapshot(nonNumericWindow))
    }

    func testEmptyChromeSnapshotReturnsNoTabs() throws {
        let tabs = try ChromeAppleScriptBridge.parseTabsSnapshot("{{}, {}, {}, {}, {}, {}}")
        XCTAssertTrue(tabs.isEmpty)
    }

    func testSelectTabRejectsNonNumericIdentifierBeforeExecutingScript() async {
        let bridge = ChromeAppleScriptBridge(executor: StubAppleScriptExecutor { _ in
            XCTFail("Executor should not run for invalid tab identifiers")
            return ""
        })

        do {
            _ = try await bridge.selectTab(tabId: "123\" or true")
            XCTFail("Expected invalidTabIdentifier")
        } catch let error as ChromeAppleScriptError {
            XCTAssertEqual(error, .invalidTabIdentifier)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testSelectTabConfirmsReturnedWindowAndTabIdentifiers() async throws {
        let bridge = ChromeAppleScriptBridge(executor: StubAppleScriptExecutor { script in
            XCTAssertTrue(script.contains("set chromeWindows to get windows"))
            XCTAssertTrue(script.contains("repeat with targetWindow in chromeWindows"))
            XCTAssertTrue(script.contains("set index of targetWindow to 1"))
            XCTAssertTrue(script.contains("\n                activate\n"))
            return #"{"404", "999"}"#
        })

        let result = try await bridge.selectTab(tabId: "999")
        XCTAssertEqual(result, ChromeTabSelectionResult(chromeWindowId: "404", tabId: "999"))
    }

    func testSelectTabWithoutWindowActivationSkipsRaisingAllWindowsViaAppleScript() async throws {
        let bridge = ChromeAppleScriptBridge(executor: StubAppleScriptExecutor { script in
            XCTAssertTrue(script.contains("set active tab index of targetWindow to tabIndex"))
            XCTAssertFalse(script.contains("set index of targetWindow to 1"))
            XCTAssertFalse(script.contains("\n                activate\n"))
            return #"{"404", "999"}"#
        })

        let result = try await bridge.selectTab(tabId: "999", activateWindow: false)
        XCTAssertEqual(result, ChromeTabSelectionResult(chromeWindowId: "404", tabId: "999"))
    }

    func testProfileResolverPrefersTitleCatalogThenFallsBackToAXAvatarDescription() throws {
        let localStateURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("local-state-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: localStateURL) }
        try Data("""
        {"profile": {"info_cache": {
            "Default": {"name": "Personal", "is_using_default_name": false},
            "Profile 1": {"name": "Work", "gaia_given_name": "Alex", "is_using_default_name": false}
        }}}
        """.utf8).write(to: localStateURL)

        var axReads = 0
        let provider = ChromiumProfileProvider(
            bundleId: ChromeAppleScriptBridge.googleChromeBundleId,
            productName: "Google Chrome",
            localStateURL: localStateURL
        )
        let resolver = ChromeProfileResolver(provider: provider) { _ in
            axReads += 1
            return "Alex (Work)"
        }
        let dummyElement = AXUIElementCreateApplication(1)

        XCTAssertEqual(
            resolver.profileName(forWindowTitle: "Inbox - Google Chrome - Personal", axElement: dummyElement),
            "Personal"
        )
        XCTAssertEqual(axReads, 0)

        XCTAssertEqual(
            resolver.profileName(forWindowTitle: "Untitled Tab", axElement: dummyElement),
            "Work"
        )
        XCTAssertEqual(axReads, 1)
    }

    func testRegistryUsesVerifiedAssociationsAndUnambiguousActiveTabTitleOnly() {
        let registry = ChromeTabRegistry()
        let tokenA = WindowToken(pid: 500, windowId: 1)
        let tokenB = WindowToken(pid: 500, windowId: 2)
        let tokenC = WindowToken(pid: 500, windowId: 3)
        let tokenD = WindowToken(pid: 500, windowId: 4)
        registry.recordAssociation(token: tokenA, chromeWindowId: "1001")

        let windows = [
            ChromeWindowSnapshot(
                token: tokenA,
                title: "Docs - Google Chrome - Work",
                profileName: "Work",
                workspaceName: "1"
            ),
            ChromeWindowSnapshot(
                token: tokenB,
                title: "Calendar - Google Chrome - Personal",
                profileName: "Personal",
                workspaceName: "2"
            ),
            ChromeWindowSnapshot(
                token: tokenC,
                title: "New Tab - Google Chrome - Work",
                profileName: "Work",
                workspaceName: "3"
            ),
            ChromeWindowSnapshot(
                token: tokenD,
                title: "New Tab - Google Chrome - Personal",
                profileName: "Personal",
                workspaceName: "4"
            )
        ]
        let records = [
            ChromeTabRecord(
                tabId: "10",
                chromeWindowId: "1001",
                title: "Background",
                url: "https://a.test",
                isActiveInWindow: false,
                windowName: "Docs"
            ),
            ChromeTabRecord(
                tabId: "20",
                chromeWindowId: "1002",
                title: "Calendar",
                url: "https://cal.test",
                isActiveInWindow: true,
                windowName: "Calendar"
            ),
            ChromeTabRecord(
                tabId: "30",
                chromeWindowId: "1003",
                title: "New Tab",
                url: "chrome://newtab",
                isActiveInWindow: true,
                windowName: "New Tab"
            ),
            ChromeTabRecord(
                tabId: "40",
                chromeWindowId: "1004",
                title: "New Tab",
                url: "chrome://newtab",
                isActiveInWindow: true,
                windowName: "New Tab"
            )
        ]

        let entries = registry.buildTabEntries(from: records, windows: windows)
        let byId = Dictionary(uniqueKeysWithValues: entries.map { ($0.tabId, $0) })

        XCTAssertEqual(byId["10"]?.windowToken, tokenA)
        XCTAssertEqual(byId["10"]?.profileName, "Work")
        XCTAssertEqual(byId["20"]?.windowToken, tokenB)
        XCTAssertEqual(byId["20"]?.profileName, "Personal")
        XCTAssertNil(byId["30"]?.windowToken)
        XCTAssertNil(byId["40"]?.windowToken)
    }

    func testWindowSwitcherTitleFormatsProfileWithoutDuplicatingChromeSuffix() {
        XCTAssertEqual(
            WindowSwitcherTitle.label(
                appName: "Google Chrome",
                title: "Pull Request - Google Chrome - Alex (Work)",
                profileName: "Work"
            ),
            "Google Chrome · Work — Pull Request"
        )
        XCTAssertEqual(
            WindowSwitcherTitle.label(
                appName: "Google Chrome",
                title: "Google Chrome",
                profileName: "Personal"
            ),
            "Google Chrome · Personal"
        )
    }
}
