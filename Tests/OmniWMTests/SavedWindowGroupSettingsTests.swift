// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
@testable import OmniWM
import XCTest

final class SavedWindowGroupSettingsTests: XCTestCase {
    private let browsersID = UUID(uuidString: "6F1B5D0E-6A1F-4C0B-9D7E-0B5E2B9A1C01")!
    private let notesID = UUID(uuidString: "6F1B5D0E-6A1F-4C0B-9D7E-0B5E2B9A1C02")!

    private var sampleGroups: [SavedWindowGroup] {
        [
            SavedWindowGroup(
                id: browsersID,
                name: "Browsers",
                scope: .allWorkspaces,
                include: [
                    SavedWindowGroupMatcher(bundleId: "com.apple.Safari"),
                    SavedWindowGroupMatcher(bundleId: "org.mozilla.firefox", titleSubstring: "Docs")
                ],
                exclude: [SavedWindowGroupMatcher(bundleId: "com.apple.Safari", titleRegex: "^Private")]
            ),
            SavedWindowGroup(
                id: notesID,
                name: "Notes",
                scope: .activeWorkspace,
                include: [
                    SavedWindowGroupMatcher(
                        bundleId: "com.apple.Notes",
                        appNameSubstring: "Notes",
                        axRole: "AXWindow",
                        axSubrole: "AXStandardWindow"
                    )
                ]
            )
        ]
    }

    private func groupsSource(_ body: String) -> Data {
        Data("return { savedWindowGroups = { \(body) } }".utf8)
    }

    func testDefaultsAndFilesWithoutTheKeyHaveNoGroups() throws {
        XCTAssertEqual(SettingsExport.defaults().savedWindowGroups, [])
        XCTAssertEqual(try SettingsLuauFixture.decode(Data("return {}".utf8)).savedWindowGroups, [])
    }

    func testGroupsRoundTripThroughLuau() throws {
        var export = SettingsExport.defaults()
        export.savedWindowGroups = sampleGroups

        let data = try SettingsLuauDocument.initialSource(export)
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(text.contains("savedWindowGroups = {"), text)
        XCTAssertTrue(text.contains("scope = \"allWorkspaces\""), text)
        XCTAssertTrue(text.contains("scope = \"activeWorkspace\""), text)

        let decoded = try SettingsLuauFixture.decode(data)
        XCTAssertEqual(decoded.savedWindowGroups, sampleGroups)
        XCTAssertEqual(decoded, export)
    }

    func testPersistedGroupsContainOnlyDefinitionKeys() throws {
        var export = SettingsExport.defaults()
        export.savedWindowGroups = sampleGroups
        let fields = try SettingsLuauFixture.fields(export)

        guard case let .list(groups)? = fields["savedWindowGroups"] else {
            return XCTFail("savedWindowGroups must encode as a list")
        }
        XCTAssertEqual(groups.count, 2)
        let allowedGroupKeys: Set<String> = ["id", "name", "scope", "include", "exclude"]
        let allowedMatcherKeys: Set<String> = [
            "bundleId", "appNameSubstring", "titleSubstring", "titleRegex", "axRole", "axSubrole"
        ]
        for group in groups {
            guard case let .record(table) = group else { return XCTFail("group must be a record") }
            XCTAssertTrue(Set(table.keys).isSubset(of: allowedGroupKeys), "\(table.keys)")
            for key in ["include", "exclude"] {
                guard let value = table[key] else { continue }
                guard case let .list(clauses) = value else { return XCTFail("\(key) must be a list") }
                for clause in clauses {
                    guard case let .record(clauseTable) = clause else { return XCTFail("clause must be a record") }
                    XCTAssertTrue(Set(clauseTable.keys).isSubset(of: allowedMatcherKeys), "\(clauseTable.keys)")
                }
            }
        }
    }

    func testGroupsRequireAnExplicitKnownScope() {
        let id = browsersID.uuidString
        let missingScope = groupsSource(
            #"{ id = "\#(id)", name = "B", include = { { bundleId = "com.apple.Safari" } } }"#
        )
        XCTAssertThrowsError(try SettingsLuauFixture.decode(missingScope))

        let unknownScope = groupsSource(
            #"{ id = "\#(id)", name = "B", scope = "focusedWindow", include = { { bundleId = "com.apple.Safari" } } }"#
        )
        XCTAssertThrowsError(try SettingsLuauFixture.decode(unknownScope))
    }

    func testOmittedExclusionsDecodeAsEmpty() throws {
        let id = notesID.uuidString
        let source = groupsSource(
            #"{ id = "\#(id)", name = "Notes", scope = "activeWorkspace", include = { { bundleId = "com.apple.Notes" } } }"#
        )
        let decoded = try SettingsLuauFixture.decode(source)
        XCTAssertEqual(decoded.savedWindowGroups, [
            SavedWindowGroup(
                id: notesID,
                name: "Notes",
                scope: .activeWorkspace,
                include: [SavedWindowGroupMatcher(bundleId: "com.apple.Notes")]
            )
        ])
    }

    func testProfileCriteriaRoundTripThroughLuauEvenWithoutAProvider() throws {
        let id = notesID.uuidString
        let source = groupsSource(
            #"{ id = "\#(id)", name = "Work", scope = "allWorkspaces", "#
                + #"include = { { bundleId = "com.google.Chrome", profile = "Work" } }, "#
                + #"exclude = { { bundleId = "com.example.browser", profile = "Home" } } }"#
        )
        let decoded = try SettingsLuauFixture.decode(source)
        let expected = SavedWindowGroup(
            id: notesID,
            name: "Work",
            scope: .allWorkspaces,
            include: [SavedWindowGroupMatcher(bundleId: "com.google.Chrome", profile: "Work")],
            exclude: [SavedWindowGroupMatcher(bundleId: "com.example.browser", profile: "Home")]
        )
        XCTAssertEqual(decoded.savedWindowGroups, [expected])

        var export = SettingsExport.defaults()
        export.savedWindowGroups = [expected]
        let text = try String(decoding: SettingsLuauDocument.initialSource(export), as: UTF8.self)
        XCTAssertTrue(text.contains(#"profile = "Work""#), text)
        XCTAssertEqual(try SettingsLuauFixture.decode(Data(text.utf8)).savedWindowGroups, [expected])
    }

    func testSemanticallyInvalidDefinitionsLoadAsAuthoredWithoutRejectingTheFile() throws {
        var export = SettingsExport.defaults()
        export.savedWindowGroups = [
            SavedWindowGroup(id: browsersID, name: " ", scope: .allWorkspaces, include: []),
            SavedWindowGroup(
                id: browsersID,
                name: "Broken",
                scope: .allWorkspaces,
                include: [SavedWindowGroupMatcher(bundleId: "", titleRegex: "(")]
            )
        ]

        let decoded = try SettingsLuauFixture.decode(SettingsLuauDocument.initialSource(export))
        XCTAssertEqual(decoded.savedWindowGroups, export.savedWindowGroups)
    }

    func testEditingGroupsKeepsOtherGroupsSourceAndRejectsUnknownKeys() throws {
        var export = SettingsExport.defaults()
        export.savedWindowGroups = sampleGroups
        let previous = try SettingsLuauDocument.initialSource(export)

        var edited = try SettingsLuauFixture.decode(previous)
        edited.savedWindowGroups[1].name = "Notebook"
        let rewritten = try SettingsLuauFixture.editing(previous, to: edited)
        XCTAssertEqual(try SettingsLuauFixture.decode(rewritten).savedWindowGroups, edited.savedWindowGroups)
        let text = String(decoding: rewritten, as: UTF8.self)
        XCTAssertTrue(text.contains("name = \"Browsers\""), text)
        XCTAssertTrue(text.contains("name = \"Notebook\""), text)

        let unknown = Data(String(decoding: previous, as: UTF8.self).replacingOccurrences(
            of: "name = \"Browsers\",",
            with: "futureGroupSetting = \"x\",\n            name = \"Browsers\","
        ).utf8)
        XCTAssertThrowsError(try SettingsLuauFixture.decode(unknown)) { error in
            XCTAssertTrue(
                String(describing: error).contains("savedWindowGroups[0].futureGroupSetting"),
                String(describing: error)
            )
        }
    }

    @MainActor
    func testLegacyTOMLGroupsImportIntoLuau() throws {
        let toml = """
        schemaVersion = 5

        [[savedWindowGroups]]
        id = "\(browsersID.uuidString)"
        name = "Browsers"
        scope = "allWorkspaces"

        [[savedWindowGroups.include]]
        bundleId = "com.apple.Safari"
        """
        let result = try SettingsTOMLImport.convert(Data(toml.utf8), monitorProvider: { [] })
        XCTAssertFalse(result.report.unknown.contains { $0.contains("savedWindowGroups") }, "\(result.report.unknown)")
        XCTAssertEqual(try SettingsLuauFixture.decode(result.source).savedWindowGroups, [
            SavedWindowGroup(
                id: browsersID,
                name: "Browsers",
                scope: .allWorkspaces,
                include: [SavedWindowGroupMatcher(bundleId: "com.apple.Safari")]
            )
        ])
    }

    @MainActor
    func testSettingsStoreAppliesExportsAndPersistsGroups() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let settings = SettingsStore(
            persistence: SettingsFilePersistence(
                directory: directory.appendingPathComponent("config"), startWatching: false, deferSaves: false
            ),
            runtimeState: RuntimeStateStore(directory: directory.appendingPathComponent("state"), deferSaves: false),
            autosaveEnabled: true
        )
        XCTAssertEqual(settings.savedWindowGroups, [])

        settings.savedWindowGroups = sampleGroups
        settings.flushNow()
        let saved = try SettingsLuauFixture.decode(Data(contentsOf: settings.settingsFileURL))
        XCTAssertEqual(saved.savedWindowGroups, sampleGroups)

        var imported = settings.toExport()
        imported.savedWindowGroups = [sampleGroups[1]]
        settings.applyExport(imported)
        XCTAssertEqual(settings.savedWindowGroups, [sampleGroups[1]])
        XCTAssertEqual(settings.toExport().savedWindowGroups, [sampleGroups[1]])

        imported.savedWindowGroups = []
        settings.applyExport(imported)
        XCTAssertEqual(settings.savedWindowGroups, [])
        XCTAssertEqual(settings.toExport(), imported)
    }
}
