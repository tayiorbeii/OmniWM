// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
@testable import OmniWM
import XCTest

final class SavedLayoutRecipeSettingsTests: XCTestCase {
    private let researchID = UUID(uuidString: "0D7C1E52-5B0A-4F3E-8C11-6A1D2B3C4D01")!
    private let chatID = UUID(uuidString: "0D7C1E52-5B0A-4F3E-8C11-6A1D2B3C4D02")!

    private var sampleRecipes: [SavedLayoutRecipe] {
        [
            SavedLayoutRecipe(
                id: researchID,
                name: "Research",
                group: "Browsers",
                action: .gatherColumn,
                columnWidth: 0.5,
                tabbed: true,
                focus: .mark,
                focusMark: "docs"
            ),
            SavedLayoutRecipe(id: chatID, name: "Chat", group: "Messengers", action: .summon, focus: .firstMember)
        ]
    }

    private func recipesSource(_ body: String) -> Data {
        Data("return { layoutRecipes = { \(body) } }".utf8)
    }

    func testDefaultsAndFilesWithoutTheKeyHaveNoRecipes() throws {
        XCTAssertEqual(SettingsExport.defaults().layoutRecipes, [])
        XCTAssertEqual(try SettingsLuauFixture.decode(Data("return {}".utf8)).layoutRecipes, [])
    }

    @MainActor
    func testNonfiniteWidthsAreRejectedWhenLoadingOrImportingSettings() throws {
        for width in ["math.huge", "0 / 0"] {
            XCTAssertThrowsError(try SettingsLuauFixture.decode(recipesSource(
                "{ name = \"Huge\", group = \"Browsers\", action = \"gatherColumn\", columnWidth = \(width) }"
            ))) { XCTAssertTrue($0 is SettingsLuauError, "\($0)") }
        }
        for width in ["inf", "nan"] {
            let toml = """
            schemaVersion = 5

            [[layoutRecipes]]
            name = "Huge"
            group = "Browsers"
            action = "gatherColumn"
            columnWidth = \(width)
            """
            guard let result = try? SettingsTOMLImport.convert(Data(toml.utf8), monitorProvider: { [] }),
                  let recipes = try? SettingsLuauFixture.decode(result.source).layoutRecipes
            else { continue }
            XCTAssertTrue(recipes.allSatisfy { $0.columnWidth?.isFinite ?? true }, "\(recipes)")
        }
    }

    func testRecipesRoundTripThroughLuau() throws {
        var export = SettingsExport.defaults()
        export.layoutRecipes = sampleRecipes

        let data = try SettingsLuauDocument.initialSource(export)
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(text.contains("layoutRecipes = {"), text)
        XCTAssertTrue(text.contains("action = \"gatherColumn\""), text)
        XCTAssertTrue(text.contains("action = \"summon\""), text)
        XCTAssertTrue(text.contains("focusMark = \"docs\""), text)

        let decoded = try SettingsLuauFixture.decode(data)
        XCTAssertEqual(decoded.layoutRecipes, sampleRecipes)
        XCTAssertEqual(decoded, export)
    }

    func testPersistedRecipesContainOnlyDefinitionKeys() throws {
        var export = SettingsExport.defaults()
        export.layoutRecipes = sampleRecipes
        let fields = try SettingsLuauFixture.fields(export)

        guard case let .list(recipes)? = fields["layoutRecipes"] else {
            return XCTFail("layoutRecipes must encode as a list")
        }
        XCTAssertEqual(recipes.count, 2)
        let allowed: Set<String> = [
            "id", "name", "group", "action", "columnWidth", "fullSpan", "tabbed", "focus", "focusMark"
        ]
        for recipe in recipes {
            guard case let .record(table) = recipe else { return XCTFail("recipe must be a record") }
            XCTAssertTrue(Set(table.keys).isSubset(of: allowed), "\(table.keys)")
        }
    }

    func testOmittedOptionsDecodeAsUnsetAndFocusDefaultsToKeep() throws {
        let source = recipesSource(
            #"{ id = "\#(chatID.uuidString)", name = "Chat", group = "Messengers", action = "gatherColumn" }"#
        )
        XCTAssertEqual(try SettingsLuauFixture.decode(source).layoutRecipes, [
            SavedLayoutRecipe(id: chatID, name: "Chat", group: "Messengers", action: .gatherColumn, focus: .keep)
        ])
    }

    func testRecipesRequireAKnownActionAndFocus() {
        let id = chatID.uuidString
        XCTAssertThrowsError(try SettingsLuauFixture.decode(recipesSource(
            #"{ id = "\#(id)", name = "C", group = "G" }"#
        )))
        XCTAssertThrowsError(try SettingsLuauFixture.decode(recipesSource(
            #"{ id = "\#(id)", name = "C", group = "G", action = "tile" }"#
        )))
        XCTAssertThrowsError(try SettingsLuauFixture.decode(recipesSource(
            #"{ id = "\#(id)", name = "C", group = "G", action = "summon", focus = "focusedWindow" }"#
        )))
    }

    func testEditingRecipesKeepsOtherRecipesAndRejectsUnknownKeys() throws {
        var export = SettingsExport.defaults()
        export.layoutRecipes = sampleRecipes
        let previous = try SettingsLuauDocument.initialSource(export)

        var edited = try SettingsLuauFixture.decode(previous)
        edited.layoutRecipes[1].name = "Messages"
        let rewritten = try SettingsLuauFixture.editing(previous, to: edited)
        XCTAssertEqual(try SettingsLuauFixture.decode(rewritten).layoutRecipes, edited.layoutRecipes)

        let unknown = Data(String(decoding: previous, as: UTF8.self).replacingOccurrences(
            of: "name = \"Research\",",
            with: "windowIds = \"x\",\n            name = \"Research\","
        ).utf8)
        XCTAssertThrowsError(try SettingsLuauFixture.decode(unknown)) { error in
            XCTAssertTrue(
                String(describing: error).contains("layoutRecipes[0].windowIds"),
                String(describing: error)
            )
        }
    }

    @MainActor
    func testLegacyTOMLRecipesImportIntoLuau() throws {
        let toml = """
        schemaVersion = 5

        [[layoutRecipes]]
        id = "\(researchID.uuidString)"
        name = "Research"
        group = "Browsers"
        action = "gatherColumn"
        columnWidth = 0.5
        tabbed = true
        focus = "firstMember"
        """
        let result = try SettingsTOMLImport.convert(Data(toml.utf8), monitorProvider: { [] })
        XCTAssertFalse(result.report.unknown.contains { $0.contains("layoutRecipes") }, "\(result.report.unknown)")
        XCTAssertEqual(try SettingsLuauFixture.decode(result.source).layoutRecipes, [
            SavedLayoutRecipe(
                id: researchID,
                name: "Research",
                group: "Browsers",
                action: .gatherColumn,
                columnWidth: 0.5,
                tabbed: true,
                focus: .firstMember
            )
        ])
    }

    @MainActor
    func testSettingsStoreAppliesExportsAndPersistsRecipes() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let settings = SettingsStore(
            persistence: SettingsFilePersistence(
                directory: directory.appendingPathComponent("config"), startWatching: false, deferSaves: false
            ),
            runtimeState: RuntimeStateStore(directory: directory.appendingPathComponent("state"), deferSaves: false),
            autosaveEnabled: true
        )
        XCTAssertEqual(settings.layoutRecipes, [])

        settings.layoutRecipes = sampleRecipes
        settings.flushNow()
        XCTAssertEqual(
            try SettingsLuauFixture.decode(Data(contentsOf: settings.settingsFileURL)).layoutRecipes,
            sampleRecipes
        )

        var imported = settings.toExport()
        imported.layoutRecipes = [sampleRecipes[1]]
        settings.applyExport(imported)
        XCTAssertEqual(settings.layoutRecipes, [sampleRecipes[1]])
        var expected = imported
        expected.hotkeyBindings = HotkeyBindingRegistry.reconcilingLayoutRecipeBindings(
            imported.hotkeyBindings,
            names: [sampleRecipes[1].name]
        )
        XCTAssertEqual(settings.toExport(), expected)
    }

    @MainActor
    func testCatalogValidatesNamesGroupReferencesAndOptions() {
        let groups = SavedWindowGroupCatalog(groups: [
            SavedWindowGroup(
                name: "Browsers",
                scope: .allWorkspaces,
                include: [.init(bundleId: "com.example.browser")]
            ),
            SavedWindowGroup(name: "Broken", scope: .allWorkspaces, include: [])
        ])
        let duplicateID = UUID()
        let catalog = SavedLayoutRecipeCatalog(recipes: [
            SavedLayoutRecipe(name: "Valid", group: "Browsers", action: .gatherColumn, columnWidth: 1, tabbed: false),
            SavedLayoutRecipe(name: " ", group: "Browsers", action: .gatherColumn),
            SavedLayoutRecipe(id: duplicateID, name: "Twice", group: "Browsers", action: .summon),
            SavedLayoutRecipe(id: duplicateID, name: "Twice", group: "Browsers", action: .summon),
            SavedLayoutRecipe(name: "Missing", group: "Nope", action: .gatherColumn),
            SavedLayoutRecipe(name: "Invalid group", group: "Broken", action: .gatherColumn),
            SavedLayoutRecipe(name: "Too wide", group: "Browsers", action: .gatherColumn, columnWidth: 1.5),
            SavedLayoutRecipe(name: "Too narrow", group: "Browsers", action: .gatherColumn, columnWidth: .nan),
            SavedLayoutRecipe(name: "Both", group: "Browsers", action: .gatherColumn, columnWidth: 0.5, fullSpan: true),
            SavedLayoutRecipe(
                name: "Summon sizing",
                group: "Browsers",
                action: .summon,
                columnWidth: 0.5,
                fullSpan: false,
                tabbed: true
            ),
            SavedLayoutRecipe(name: "No mark", group: "Browsers", action: .gatherColumn, focus: .mark),
            SavedLayoutRecipe(
                name: "Blank mark",
                group: "Browsers",
                action: .gatherColumn,
                focus: .mark,
                focusMark: " "
            ),
            SavedLayoutRecipe(name: "Stray mark", group: "Browsers", action: .summon, focus: .keep, focusMark: "a")
        ], groups: groups)

        XCTAssertEqual(catalog.entries.map(\.issues), [
            [],
            [.invalidName],
            [.duplicateName, .duplicateID],
            [.duplicateName, .duplicateID],
            [.unknownGroup],
            [.invalidGroup],
            [.invalidColumnWidth],
            [.invalidColumnWidth],
            [.conflictingSpan],
            [.unsupportedOption(.columnWidth), .unsupportedOption(.fullSpan), .unsupportedOption(.tabbed)],
            [.missingFocusMark],
            [.missingFocusMark],
            [.unexpectedFocusMark]
        ])
        guard case let .valid(recipe, group) = catalog.lookup("Valid") else { return XCTFail("expected valid") }
        XCTAssertEqual(recipe.name, "Valid")
        XCTAssertEqual(group.group.name, "Browsers")
        guard case let .invalid(_, issues) = catalog.lookup("Too wide") else { return XCTFail("expected invalid") }
        XCTAssertEqual(issues, [.invalidColumnWidth])
        guard case .unknown = catalog.lookup("valid") else { return XCTFail("names are case-sensitive") }
        guard case .invalidName = catalog.lookup("\t") else { return XCTFail("expected invalid name") }
    }
}
