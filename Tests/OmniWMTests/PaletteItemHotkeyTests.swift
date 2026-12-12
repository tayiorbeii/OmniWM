// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Carbon
@testable import OmniWM
import OmniWMAutomation
import XCTest

@MainActor
final class PaletteItemHotkeyTests: XCTestCase {
    private let sampleChord = HotkeyTrigger.chord(
        KeyBinding(keyCode: UInt32(kVK_ANSI_K), modifiers: UInt32(optionKey | shiftKey))
    )

    func testDynamicPaletteItemActionSpecsValidateAndResolve() throws {
        let entryID = UUID()
        let entryActionID = ActionCatalog.launcherEntryPrefix + entryID.uuidString
        let entrySpec = try XCTUnwrap(ActionCatalog.spec(for: entryActionID))
        XCTAssertEqual(entrySpec.command, .runLauncherEntry(entryID.uuidString))
        XCTAssertEqual(entrySpec.category, .focus)
        XCTAssertEqual(entrySpec.defaultBinding, .unassigned)
        XCTAssertNil(entrySpec.ipcCommandName)
        XCTAssertEqual(ActionCatalog.spec(for: .runLauncherEntry(entryID.uuidString)), entrySpec)
        XCTAssertEqual(ActionCatalog.layoutCompatibility(for: .runLauncherEntry(entryID.uuidString)), .shared)
        XCTAssertEqual(ActionCatalog.launcherEntryID(for: entryActionID), entryID)

        for invalid in [
            ActionCatalog.launcherEntryPrefix,
            ActionCatalog.launcherEntryPrefix + "not-a-uuid",
            ActionCatalog.launcherEntryPrefix + entryID.uuidString.lowercased(),
            entryID.uuidString
        ] {
            XCTAssertNil(ActionCatalog.launcherEntryID(for: invalid), invalid)
            XCTAssertNil(ActionCatalog.spec(for: invalid), invalid)
        }

        let scriptName = "Tile Research"
        let scriptActionID = ActionCatalog.scriptCommandPrefix + scriptName
        let scriptSpec = try XCTUnwrap(ActionCatalog.spec(for: scriptActionID))
        XCTAssertEqual(scriptSpec.command, .runScriptCommand(scriptName))
        XCTAssertEqual(scriptSpec.category, .script)
        XCTAssertEqual(scriptSpec.title, "Script: \(scriptName)")
        XCTAssertEqual(ActionCatalog.spec(for: .runScriptCommand(scriptName)), scriptSpec)
        XCTAssertEqual(ActionCatalog.scriptCommandName(for: scriptActionID), scriptName)

        let recipeName = "Gather Browsers"
        let recipeActionID = ActionCatalog.layoutRecipePrefix + recipeName
        let recipeSpec = try XCTUnwrap(ActionCatalog.spec(for: recipeActionID))
        XCTAssertEqual(recipeSpec.command, .applyLayoutRecipe(recipeName))
        XCTAssertEqual(recipeSpec.category, .layout)
        XCTAssertEqual(recipeSpec.title, "Apply Recipe: \(recipeName)")
        XCTAssertEqual(ActionCatalog.spec(for: .applyLayoutRecipe(recipeName)), recipeSpec)
        XCTAssertEqual(ActionCatalog.layoutRecipeName(for: recipeActionID), recipeName)

        for badSuffix in ["", "   ", " leading", "trailing ", "line1\nline2"] {
            XCTAssertNil(ActionCatalog.scriptCommandSpec(name: badSuffix))
            XCTAssertNil(ActionCatalog.layoutRecipeSpec(name: badSuffix))
            XCTAssertNil(ActionCatalog.spec(for: ActionCatalog.scriptCommandPrefix + badSuffix))
            XCTAssertNil(ActionCatalog.spec(for: ActionCatalog.layoutRecipePrefix + badSuffix))
        }
    }

    func testDynamicPaletteItemHotkeysSurviveWorkspaceReconciliationAndPersistence() throws {
        let entryID = UUID()
        let entryActionID = ActionCatalog.launcherEntryPrefix + entryID.uuidString
        let scriptActionID = ActionCatalog.scriptCommandPrefix + "Arrange Desk"
        let recipeActionID = ActionCatalog.layoutRecipePrefix + "Reading Split"
        let dynamicIDs = [entryActionID, scriptActionID, recipeActionID]

        let resolved = try HotkeyBindingRegistry.resolve(
            dynamicIDs.map { PersistedHotkeyBinding(id: $0, trigger: sampleChord) }
        )
        let reconciled = HotkeyBindingRegistry.reconcilingWorkspaceNumberBindings(
            resolved,
            workspaceNames: ["1", "2", "10"]
        )
        for id in dynamicIDs {
            XCTAssertEqual(reconciled.first { $0.id == id }?.binding, sampleChord, id)
        }
    }

    func testSettingsStoreReconcilesAndRetainsAssignedDynamicBindings() throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let controller = makeController(root)
        let settings = controller.settings

        settings.liveScriptCommandNamesForHotkeys = { ["Custom Focus"] }

        var cliEntry = LauncherEntry()
        cliEntry.name = "List Windows"
        cliEntry.kind = .command
        cliEntry.command = "echo ok"

        let entryActionID = ActionCatalog.shortcutActionID(for: cliEntry)
        let scriptActionID = ActionCatalog.scriptCommandPrefix + "Custom Focus"
        let recipeActionID = ActionCatalog.layoutRecipePrefix + "Morning Layout"

        settings.launcher.entries = [cliEntry]
        settings.layoutRecipes = [SavedLayoutRecipe(name: "Morning Layout", group: "Daily", action: .summon)]

        XCTAssertTrue(settings.hotkeyBindings.contains { $0.id == entryActionID })
        XCTAssertTrue(settings.hotkeyBindings.contains { $0.id == scriptActionID })
        XCTAssertTrue(settings.hotkeyBindings.contains { $0.id == recipeActionID })

        settings.updateTrigger(for: entryActionID, newTrigger: sampleChord)
        settings.updateModeKey(for: scriptActionID, newModeKey: KeyBinding(keyCode: UInt32(kVK_ANSI_G), modifiers: 0))

        // Removing items drops unassigned rows (recipe) but preserves rows that still have a chord or mode key.
        settings.liveScriptCommandNamesForHotkeys = { [] }
        settings.launcher.entries = []
        settings.layoutRecipes = []

        XCTAssertEqual(settings.hotkeyBindings.first { $0.id == entryActionID }?.binding, sampleChord)
        XCTAssertNotNil(settings.hotkeyBindings.first { $0.id == scriptActionID }?.modeKey)
        XCTAssertFalse(settings.hotkeyBindings.contains { $0.id == recipeActionID })

        // Clearing the preserved binding removes the stale dynamic row on next reconciliation.
        settings.clearBinding(for: entryActionID)
        settings.updateModeKey(for: scriptActionID, newModeKey: nil)
        settings.reconcileDynamicHotkeys()
        XCTAssertFalse(settings.hotkeyBindings.contains { $0.id == entryActionID })
        XCTAssertFalse(settings.hotkeyBindings.contains { $0.id == scriptActionID })
    }

    func testCommandHandlerDispatchesLauncherScriptAndRecipeHotkeys() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let appURL = root.appendingPathComponent("TestTool.app", isDirectory: true)
        let contents = appURL.appendingPathComponent("Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        try PropertyListSerialization.data(
            fromPropertyList: ["CFBundleIdentifier": "org.omniwm.tests.tool", "CFBundlePackageType": "APPL"],
            format: .xml, options: 0
        ).write(to: contents.appendingPathComponent("Info.plist"))

        var openedApps: [URL] = []
        var environment = CommandPaletteEnvironment()
        environment.runningApplicationForResult = { _ in nil }
        environment.openApplication = { url, completion in
            openedApps.append(url)
            completion(nil)
        }
        environment.recordLauncherLaunch = { _, _, _, _ in }

        let controller = makeController(root, environment: environment)

        // Force non-app path by using an uninstalled path first, then swap to an existing path whose entry ID stays stable.
        var entry = LauncherEntry()
        entry.name = "Launch Tool"
        entry.kind = .application
        entry.path = appURL.path
        controller.settings.launcher.entries = [entry]

        XCTAssertEqual(
            controller.commandHandler.handleHotkeyInvocation(
                HotkeyInvocation(command: .runLauncherEntry(entry.id.uuidString))
            ),
            .executed
        )
        XCTAssertEqual(openedApps, [appURL])
        XCTAssertEqual(
            controller.commandHandler.handleHotkeyInvocation(
                HotkeyInvocation(command: .runLauncherEntry(UUID().uuidString))
            ),
            .notFound
        )
        XCTAssertEqual(
            controller.commandHandler.handleHotkeyInvocation(
                HotkeyInvocation(command: .runLauncherEntry("not-a-uuid"))
            ),
            .notFound
        )

        // Script command dispatch through live ConfigScriptController.
        let script = ConfigScriptController(
            fileURL: root.appendingPathComponent("init.luau"),
            settings: controller.settings
        ) { _ in }
        controller.configScript = script
        controller.settings.liveScriptCommandNamesForHotkeys = { [weak controller] in
            controller?.configScript?.acceptedCommands.map(\.name) ?? []
        }
        let mask = HyperKeyModifiers.default.carbonMask
        let evaluation = try await ConfigScriptLoader().evaluate(
            Data("omniwm.command('Quick Ping', function() end)".utf8),
            hyperMask: mask
        )
        XCTAssertTrue(script.apply(ConfigScriptLoad(versions: [:], result: .success(evaluation)), hyperMask: mask))
        XCTAssertEqual(
            controller.commandHandler
                .handleHotkeyInvocation(HotkeyInvocation(command: .runScriptCommand("Quick Ping"))),
            .executed
        )
        XCTAssertEqual(
            controller.commandHandler.handleHotkeyInvocation(HotkeyInvocation(command: .runScriptCommand("Missing"))),
            .notFound
        )

        // Recipe dispatch maps missing vs invalid vs valid recipes cleanly.
        let monitor = NiriGatherFixture.monitor(displayId: 79_101)
        let recipeFixture = try NiriGatherFixture(
            prefix: "OmniWMRecipeHotkey",
            monitors: [monitor],
            workspaces: [.init(name: "1"), .init(name: "2")]
        )
        XCTAssertTrue(recipeFixture.manager.setActiveWorkspace(recipeFixture.workspace("1"), on: monitor.id))
        recipeFixture.manager.setInteractionMonitor(monitor.id)
        let active = recipeFixture.workspace("1")
        recipeFixture.add([1, 11], to: active)
        recipeFixture.add([2], to: recipeFixture.workspace("2"))
        await WindowAdmissionTestSupport.drainLayoutRefreshes(recipeFixture.controller)

        recipeFixture.controller.commandPaletteController = CommandPaletteController(
            motionPolicy: MotionPolicy(animationsEnabled: false),
            environment: recipeGroupEnvironment()
        )
        recipeFixture.controller.settings.savedWindowGroups = [
            SavedWindowGroup(name: "Browsers", scope: .allWorkspaces, include: [.init(bundleId: "com.example.browser")])
        ]
        recipeFixture.controller.settings.layoutRecipes = [
            SavedLayoutRecipe(name: "Research", group: "Browsers", action: .gatherColumn)
        ]

        XCTAssertEqual(
            recipeFixture.controller.commandHandler.handleHotkeyInvocation(
                HotkeyInvocation(command: .applyLayoutRecipe("Unknown"))
            ),
            .notFound
        )
        XCTAssertEqual(
            recipeFixture.controller.commandHandler.handleHotkeyInvocation(
                HotkeyInvocation(command: .applyLayoutRecipe("   "))
            ),
            .invalidArguments
        )
        XCTAssertEqual(
            recipeFixture.controller.commandHandler.handleHotkeyInvocation(
                HotkeyInvocation(command: .applyLayoutRecipe("Research"))
            ),
            .executed
        )
        XCTAssertEqual(recipeFixture.layout(active), [[1, 2], [11]])
    }

    func testRemovingNonAppLauncherEntryWithShortcutWarnsAndClearsBinding() throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        var warnings: [Bool] = []
        var environment = CommandPaletteEnvironment()
        environment.confirmLauncherEntryRemoval = { _, clearsShortcut, _, reply in
            warnings.append(clearsShortcut)
            reply(true)
        }
        let controller = makeController(root, environment: environment)
        let settings = controller.settings

        var scriptEntry = LauncherEntry()
        scriptEntry.name = "Backup Script"
        scriptEntry.kind = .script
        scriptEntry.path = "/tmp/backup.sh"
        settings.launcher.entries = [scriptEntry]

        let actionID = ActionCatalog.shortcutActionID(for: scriptEntry)
        XCTAssertTrue(actionID.hasPrefix(ActionCatalog.launcherEntryPrefix))
        settings.updateTrigger(for: actionID, newTrigger: sampleChord)

        controller.commandPaletteController.removeLauncherEntry(scriptEntry.id, settings: settings)

        XCTAssertEqual(warnings, [true])
        XCTAssertTrue(settings.launcher.entries.isEmpty)
        XCTAssertFalse(settings.hotkeyBindings.contains { $0.id == actionID })
    }

    func testHotkeySettingsSearchAndConfigureNavigationCoverModesAndPaletteItems() throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let controller = makeController(root)
        let settings = controller.settings
        let navigation = SettingsNavigationModel()

        var entry = LauncherEntry()
        entry.name = "Clean Temp"
        entry.kind = .command
        entry.command = "rm -rf /tmp/demo"
        entry.keywords = "maintenance"
        settings.launcher.entries = [entry]
        settings.layoutRecipes = [SavedLayoutRecipe(name: "Focus Stack", group: "Work", action: .summon)]
        settings.liveScriptCommandNamesForHotkeys = { ["Tile Pair"] }
        settings.reconcileDynamicHotkeys()

        let modeGroups = HotkeySettingsDisplayModel.search("recipes", bindings: settings.hotkeyBindings)
        XCTAssertTrue(modeGroups.flatMap(\.bindings).contains { $0.id == "openCommandPalette.recipes" })
        let groupModeGroups = HotkeySettingsDisplayModel.search("groups", bindings: settings.hotkeyBindings)
        XCTAssertTrue(groupModeGroups.flatMap(\.bindings).contains { $0.id == "openCommandPalette.groups" })

        let launcherMatch = HotkeySettingsDisplayModel.search(
            "Clean Temp",
            bindings: settings.hotkeyBindings,
            titleResolver: { binding in
                if case let .runLauncherEntry(id) = binding.command,
                   let match = settings.launcher.entries.first(where: { $0.id.uuidString == id })
                {
                    return "Run \(match.name)"
                }
                return binding.command.displayName
            },
            extraSearchTerms: { binding in
                if case let .runLauncherEntry(id) = binding.command,
                   let match = settings.launcher.entries.first(where: { $0.id.uuidString == id })
                {
                    return [match.keywords, match.command]
                }
                return []
            }
        )
        XCTAssertEqual(launcherMatch.flatMap(\.bindings).map(\.id), [ActionCatalog.shortcutActionID(for: entry)])

        let scriptMatch = HotkeySettingsDisplayModel.search("Tile Pair", bindings: settings.hotkeyBindings)
        XCTAssertEqual(scriptMatch.flatMap(\.bindings).map(\.id), [ActionCatalog.scriptCommandPrefix + "Tile Pair"])

        let recipeMatch = HotkeySettingsDisplayModel.search("Focus Stack", bindings: settings.hotkeyBindings)
        XCTAssertEqual(recipeMatch.flatMap(\.bindings).map(\.id), [ActionCatalog.layoutRecipePrefix + "Focus Stack"])

        let page = LauncherSettingsPage(settings: settings, controller: controller, navigation: navigation)
        page.configureShortcut(for: entry)
        XCTAssertEqual(
            navigation.route,
            SettingsRoute(section: .hotkeys, itemID: ActionCatalog.shortcutActionID(for: entry))
        )
    }

    private func recipeGroupEnvironment() -> CommandPaletteEnvironment {
        var environment = CommandPaletteEnvironment()
        environment.savedWindowGroupReader = { _ in
            SavedWindowGroupSnapshotReader(
                applicationInfo: { pid in
                    let bundle = pid < 73_010 ? "com.example.browser" : "com.example.other"
                    return AppInfoCache.AppInfo(name: bundle, bundleId: bundle, icon: nil, activationPolicy: .regular)
                },
                windowFacts: { _, _ in nil }
            )
        }
        return environment
    }

    private func temporaryRoot() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    }

    private func makeController(
        _ root: URL,
        environment: CommandPaletteEnvironment = CommandPaletteEnvironment()
    ) -> WMController {
        let controller = WMController(
            settings: makeSettings(root),
            clipboardHistoryDirectory: root.appendingPathComponent("clipboard"),
            diagnosticsDirectory: root.appendingPathComponent("diagnostics"),
            windowFocusOperations: WindowFocusOperations(
                activateApp: { _ in },
                focusSpecificWindow: { _, _, _ in },
                raiseWindow: { _ in }
            )
        )
        controller.commandPaletteController = CommandPaletteController(
            motionPolicy: MotionPolicy(animationsEnabled: false),
            environment: environment
        )
        return controller
    }

    private func makeSettings(_ root: URL) -> SettingsStore {
        SettingsStore(
            persistence: SettingsFilePersistence(
                directory: root.appendingPathComponent("config", isDirectory: true),
                startWatching: false,
                deferSaves: false
            ),
            runtimeState: RuntimeStateStore(
                directory: root.appendingPathComponent("state", isDirectory: true),
                deferSaves: false
            ),
            autosaveEnabled: false
        )
    }
}
