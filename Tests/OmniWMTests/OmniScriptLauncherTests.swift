// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Carbon
import Darwin
import Foundation
@testable import OmniWM
import OmniWMAutomation
import OmniWMIPC
import OmniWMScriptHost
import XCTest

@MainActor
final class OmniScriptLauncherTests: XCTestCase {
    private let sampleChord = HotkeyTrigger.chord(
        KeyBinding(keyCode: UInt32(kVK_ANSI_K), modifiers: UInt32(optionKey | shiftKey))
    )

    func testMetadataParserParsesCommentStylesShebangAndHumanizesTitles() throws {
        let luauSource = """
        -- SPDX-License-Identifier: GPL-2.0-only
        -- Copyright (C) 2026 OmniNull
        -- Name: Focus Next Monitor
        -- Description: Move focus across displays quickly
        -- Keywords: monitor, display; focus
        -- Icon: display
        -- Reads: workspaces, monitors workspaceWindows
        -- Shortcut: alt+shift+m

        omniwm.dispatch(omniwm.monitor.focus("next"))
        -- Name: Should Not Override After Code
        """
        let luauMeta = OmniScriptMetadataParser.parse(text: luauSource)
        XCTAssertEqual(luauMeta.name, "Focus Next Monitor")
        XCTAssertEqual(luauMeta.description, "Move focus across displays quickly")
        XCTAssertEqual(luauMeta.keywords, ["monitor", "display", "focus"])
        XCTAssertEqual(luauMeta.symbol, "display")
        XCTAssertEqual(luauMeta.reads, ["workspaces", "monitors", "workspaceWindows"])
        XCTAssertEqual(luauMeta.shortcutHint, "alt+shift+m")

        let shellSource = """
        #!/usr/bin/env bash
        // Name: Tail API Logs
        # Description: Follow local server output
        # Tags: logs, tail
        # Interpreter: /bin/zsh
        # WorkingDirectory: ~/Projects
        # Terminal: builtIn
        echo "hi"
        """
        let shellMeta = OmniScriptMetadataParser.parse(text: shellSource)
        XCTAssertEqual(shellMeta.name, "Tail API Logs")
        XCTAssertEqual(shellMeta.description, "Follow local server output")
        XCTAssertEqual(shellMeta.keywords, ["logs", "tail"])
        XCTAssertEqual(shellMeta.interpreter, "/bin/zsh")
        XCTAssertEqual(shellMeta.workingDirectory, "~/Projects")
        XCTAssertEqual(shellMeta.terminal, .builtIn)

        XCTAssertEqual(OmniScriptMetadataParser.parseTerminal("background"), .background)
        XCTAssertEqual(OmniScriptMetadataParser.parseTerminal("bg"), .background)
        XCTAssertEqual(OmniScriptMetadataParser.parseTerminal("quake"), .builtIn)
        XCTAssertEqual(OmniScriptMetadataParser.parseTerminal("ghostty"), .ghostty)
        XCTAssertEqual(OmniScriptMetadataParser.parseTerminal("iterm2"), .iterm)
        XCTAssertEqual(OmniScriptMetadataParser.parseTerminal("default"), .defaultTerminal)

        XCTAssertEqual(
            OmniScriptMetadataParser.humanizedTitle(from: URL(fileURLWithPath: "/tmp/open-pr-url.luau")),
            "Open PR URL"
        )
        XCTAssertEqual(
            OmniScriptMetadataParser.humanizedTitle(from: URL(fileURLWithPath: "/tmp/tile_apiWindows.sh")),
            "Tile API Windows"
        )

        let tempBinary = FileManager.default.temporaryDirectory
            .appendingPathComponent("binary-test-\(UUID().uuidString)")
        try Data([0x41, 0x00, 0x42]).write(to: tempBinary)
        defer { try? FileManager.default.removeItem(at: tempBinary) }
        XCTAssertEqual(OmniScriptMetadataParser.parse(fileURL: tempBinary), OmniScriptMetadata())
    }

    func testCatalogDiscoversDeduplicatesAndDetectsLiveChanges() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("omni-cat-\(UUID())")
        let configDir = root.appendingPathComponent("config")
        let defaultScripts = configDir.appendingPathComponent("scripts")
        let nestedDir = defaultScripts.appendingPathComponent("work")
        let customDir = root.appendingPathComponent("custom-scripts")
        let hiddenDir = defaultScripts.appendingPathComponent(".hidden-dir")
        let nodeModulesDir = defaultScripts.appendingPathComponent("node_modules")
        let symlinkLoop = defaultScripts.appendingPathComponent("loop")

        try FileManager.default.createDirectory(at: nestedDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: customDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: hiddenDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: nodeModulesDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        try Data("-- Name: Arrange Alpha\nreturn\n".utf8)
            .write(to: defaultScripts.appendingPathComponent("arrange.luau"))
        try Data("#!/bin/sh\necho ok\n".utf8)
            .write(to: nestedDir.appendingPathComponent("deploy-beta.sh"))
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: nestedDir.appendingPathComponent("deploy-beta.sh").path
        )
        try Data("# Interpreter: /usr/bin/python3\nprint('ok')\n".utf8)
            .write(to: customDir.appendingPathComponent("helper-gamma.py"))
        try Data("print('excluded without interpreter or +x')\n".utf8)
            .write(to: customDir.appendingPathComponent("ignored.py"))
        try Data("-- Name: Hidden Ignored\n".utf8)
            .write(to: hiddenDir.appendingPathComponent("secret.luau"))
        try Data("-- Name: Node Modules Ignored\n".utf8)
            .write(to: nodeModulesDir.appendingPathComponent("nm.luau"))
        try Data("-- Name: Dotfile Ignored\n".utf8)
            .write(to: defaultScripts.appendingPathComponent(".dot.luau"))
        try FileManager.default.createSymbolicLink(at: symlinkLoop, withDestinationURL: defaultScripts)

        let catalog = OmniScriptCatalog(configDirectory: configDir)
        var changes = 0
        var paletteChanges = 0
        catalog.onScriptsChanged = { changes += 1 }
        catalog.onPaletteScriptsChanged = { paletteChanges += 1 }

        catalog.refreshNow(extraFolders: [defaultScripts.path, customDir.path])

        XCTAssertEqual(changes, 1)
        XCTAssertEqual(paletteChanges, 1)
        XCTAssertEqual(catalog.scripts.map(\.title), ["Arrange Alpha", "Deploy Beta", "Helper Gamma"])
        let arrange = try XCTUnwrap(catalog.scripts.first { $0.id == "arrange.luau" })
        XCTAssertEqual(arrange.kind, .luau)
        XCTAssertTrue(arrange.isDefaultFolder)
        let deploy = try XCTUnwrap(catalog.scripts.first { $0.id == "work/deploy-beta.sh" })
        XCTAssertEqual(deploy.kind, .executable)
        let helper = try XCTUnwrap(catalog.scripts.first { $0.title == "Helper Gamma" })
        XCTAssertFalse(helper.isDefaultFolder)
        XCTAssertTrue(helper.id.hasPrefix("folder-"))
        XCTAssertTrue(helper.id.hasSuffix("/helper-gamma.py"))

        catalog.refreshNow(extraFolders: [customDir.path])
        XCTAssertEqual(changes, 1)

        try Data("-- Name: Delta Script\n".utf8)
            .write(to: defaultScripts.appendingPathComponent("delta.luau"))
        catalog.refreshNow(extraFolders: [customDir.path])
        XCTAssertEqual(changes, 2)
        XCTAssertEqual(paletteChanges, 2)
        XCTAssertTrue(catalog.scripts.contains { $0.id == "delta.luau" })
    }

    func testRunnerExecutesTopLevelFunctionReturnStyleALuauDiagnosticsAndShellScripts() async throws {
        let fixture = CommandPaletteFocusFixture()
        defer { fixture.cleanup() }
        let controller = fixture.controller
        let scriptsDir = controller.omniScriptCatalog.defaultDirectoryURL
        try FileManager.default.createDirectory(at: scriptsDir, withIntermediateDirectories: true)

        let manager = controller.workspaceManager
        let ws1 = try XCTUnwrap(manager.workspaceId(for: "1", createIfMissing: true))
        let ws2 = try XCTUnwrap(manager.workspaceId(for: "2", createIfMissing: true))
        let tok1 = WindowToken(pid: 96_001, windowId: 96_101)
        _ = WindowAdmissionTestSupport.track(tok1, in: ws1, controller: controller)
        _ = WindowAdmissionTestSupport.track(
            WindowToken(pid: 96_001, windowId: 96_102),
            in: ws2,
            controller: controller
        )
        await WindowAdmissionTestSupport.drainLayoutRefreshes(controller)
        _ = manager.setManagedFocus(tok1, in: ws1)

        let styleBURL = scriptsDir.appendingPathComponent("style-b.luau")
        try Data("""
        -- Name: Notice And Switch
        omniwm.dispatch(omniwm.cmd.switchWorkspace(2))
        """.utf8).write(to: styleBURL)

        let styleB2URL = scriptsDir.appendingPathComponent("style-b2.luau")
        try Data("""
        -- Name: Read Workspaces And Switch Back
        -- Reads: workspaces
        return function(ctx)
            assert(type(ctx.workspaces) == "table" and #ctx.workspaces >= 2, "expected workspaces")
            omniwm.dispatch(omniwm.cmd.switchWorkspace(1))
        end
        """.utf8).write(to: styleB2URL)

        let styleAURL = scriptsDir.appendingPathComponent("style-a.luau")
        try Data("""
        -- Name: Named Style A Command
        omniwm.command("Named Style A Command", function(ctx)
            omniwm.dispatch(omniwm.cmd.switchWorkspace(2))
        end)
        """.utf8).write(to: styleAURL)

        let brokenURL = scriptsDir.appendingPathComponent("broken-line.luau")
        try Data("""
        -- Name: Broken On Line 3
        local ok = 1
        error("boom-line-3")
        """.utf8).write(to: brokenURL)

        let shellOutput = scriptsDir.appendingPathComponent("shell-sentinel.txt")
        let shellURL = scriptsDir.appendingPathComponent("write-sentinel.sh")
        try Data("""
        #!/bin/sh
        echo "script-ok" > "\(shellOutput.path)"
        """.utf8).write(to: shellURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: shellURL.path)

        let failingShellURL = scriptsDir.appendingPathComponent("fail.sh")
        try Data("#!/bin/sh\necho stderr-fail >&2\nexit 5\n".utf8).write(to: failingShellURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: failingShellURL.path)

        controller.omniScriptCatalog.refreshNow(extraFolders: [])

        let styleB = try XCTUnwrap(controller.omniScriptCatalog.script(withID: "style-b.luau"))
        let resB = await OmniScriptRunner.run(styleB, controller: controller).value
        XCTAssertEqual(resB, .executed)
        XCTAssertEqual(controller.activeWorkspace()?.id, ws2)

        let styleB2 = try XCTUnwrap(controller.omniScriptCatalog.script(withID: "style-b2.luau"))
        let resB2 = await OmniScriptRunner.run(styleB2, controller: controller).value
        XCTAssertEqual(resB2, .executed)
        XCTAssertEqual(controller.activeWorkspace()?.id, ws1)

        let styleA = try XCTUnwrap(controller.omniScriptCatalog.script(withID: "style-a.luau"))
        let resA = await OmniScriptRunner.run(styleA, controller: controller).value
        XCTAssertEqual(resA, .executed)
        XCTAssertEqual(controller.activeWorkspace()?.id, ws2)

        let broken = try XCTUnwrap(controller.omniScriptCatalog.script(withID: "broken-line.luau"))
        let resBroken = await OmniScriptRunner.run(broken, controller: controller).value
        if case let .failed(message) = resBroken {
            XCTAssertTrue(message.contains("broken-line.luau:3:"), "Unexpected diagnostic: \(message)")
        } else {
            XCTFail("Expected Luau failure, got \(resBroken)")
        }
        XCTAssertEqual(LauncherExecution.shared.outcome?.failed, true)

        let previousZDOTDIR = ProcessInfo.processInfo.environment["ZDOTDIR"]
        setenv("ZDOTDIR", fixture.root.path, 1)
        defer {
            if let previousZDOTDIR {
                setenv("ZDOTDIR", previousZDOTDIR, 1)
            } else {
                unsetenv("ZDOTDIR")
            }
        }
        controller.settings.launcher.shell = .zsh
        controller.settings.launcher.shellExecutable = "/bin/zsh"
        let envCache = LauncherEnvironmentCache(helperExecutable: try LauncherHelperTestSupport.executable)

        let shellScript = try XCTUnwrap(controller.omniScriptCatalog.script(withID: "write-sentinel.sh"))
        let resShell = await OmniScriptRunner.run(shellScript, controller: controller, environmentCache: envCache).value
        XCTAssertEqual(resShell, .executed)
        XCTAssertEqual(
            try String(contentsOf: shellOutput, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
            "script-ok"
        )

        let failScript = try XCTUnwrap(controller.omniScriptCatalog.script(withID: "fail.sh"))
        let resFail = await OmniScriptRunner.run(failScript, controller: controller, environmentCache: envCache).value
        if case let .failed(message) = resFail {
            XCTAssertTrue(message.contains("Exited with status 5"), "Unexpected message: \(message)")
        } else {
            XCTFail("Expected executable failure, got \(resFail)")
        }
    }

    func testLauncherConfigurationScriptFoldersHotkeysAndCatalogCallbackPreservation() throws {
        var export = SettingsExport.defaults()
        export.launcher.scriptFolders = ["~/CustomScripts"]
        let encodedSource = try SettingsLuauDocument.initialSource(export)
        let decoded = try SettingsLuauFixture.decode(encodedSource)
        XCTAssertEqual(decoded.launcher.scriptFolders, ["~/CustomScripts"])

        let legacyJSON = Data("{}".utf8)
        let legacyDecoded = try JSONDecoder().decode(LauncherConfiguration.self, from: legacyJSON)
        XCTAssertEqual(legacyDecoded.scriptFolders, [])

        let fixture = CommandPaletteFocusFixture()
        defer { fixture.cleanup() }
        let controller = fixture.controller
        let scriptsDir = controller.omniScriptCatalog.defaultDirectoryURL
        try FileManager.default.createDirectory(at: scriptsDir, withIntermediateDirectories: true)
        try Data("-- Name: Hotkey Focus Next\n-- Keywords: display, hotkey\nreturn\n".utf8)
            .write(to: scriptsDir.appendingPathComponent("hotkey-focus.luau"))

        _ = controller.omniScriptCatalog
        controller.omniScriptCatalog.refreshNow(extraFolders: controller.settings.launcher.scriptFolders)
        let script = try XCTUnwrap(controller.omniScriptCatalog.script(withID: "hotkey-focus.luau"))
        let actionID = script.actionID

        let spec = try XCTUnwrap(ActionCatalog.spec(for: actionID))
        XCTAssertEqual(spec.command, .runOmniScript("hotkey-focus.luau"))
        XCTAssertEqual(spec.category, .script)

        let reconciled = HotkeyBindingRegistry.reconcilingWorkspaceNumberBindings(
            try HotkeyBindingRegistry.resolve([PersistedHotkeyBinding(id: actionID, trigger: sampleChord)]),
            workspaceNames: ["1", "2"]
        )
        XCTAssertEqual(reconciled.first { $0.id == actionID }?.binding, sampleChord)

        XCTAssertTrue(controller.settings.hotkeyBindings.contains { $0.id == actionID })
        controller.settings.updateTrigger(for: actionID, newTrigger: sampleChord)
        XCTAssertTrue(controller.settings.isCommandFeatureEnabled(.runOmniScript("hotkey-focus.luau")))
        XCTAssertTrue(
            controller.settings.enabledAssignedDynamicHotkeyIDs(in: controller.settings.hotkeyBindings)
                .contains(actionID)
        )

        XCTAssertEqual(
            controller.commandHandler
                .handleHotkeyInvocation(HotkeyInvocation(command: .runOmniScript("hotkey-focus.luau"))),
            .executed
        )
        XCTAssertEqual(
            controller.commandHandler.handleHotkeyInvocation(HotkeyInvocation(command: .runOmniScript("missing.luau"))),
            .notFound
        )

        XCTAssertEqual(
            HotkeySettingsDisplayModel.search("Hotkey Focus", omniScripts: [script]).map(\.id),
            ["hotkey-focus.luau"]
        )

        // Opening and dismissing the palette must preserve WMController's permanent onScriptsChanged callback.
        _ = try fixture.show(mode: .scripts)
        fixture.palette.dismiss(reason: .cancel)
        XCTAssertNotNil(controller.omniScriptCatalog.onScriptsChanged)
        XCTAssertNil(controller.omniScriptCatalog.onPaletteScriptsChanged)
    }

    func testScriptsPaletteModeOpensExpandedBuildsAllSixTiersRanksAndResolvesActions() async throws {
        XCTAssertEqual(CommandPaletteMode.allCases.last, .scripts)
        XCTAssertEqual(CommandPalettePresentation.modeHint(for: .scripts), .init(title: "Scripts", shortcut: "⌘9"))
        XCTAssertEqual(CommandPaletteSelectionID.scriptItem("omni:x").mode, .scripts)

        let fixture = CommandPaletteFocusFixture()
        defer { fixture.cleanup() }
        let controller = fixture.controller
        controller.settings.commandPalette.openExpanded = false
        controller.settings.commandPalette.unifiedSearch = false

        let scriptsDir = controller.omniScriptCatalog.defaultDirectoryURL
        try FileManager.default.createDirectory(at: scriptsDir, withIntermediateDirectories: true)
        try Data(
            "-- Name: Tile Desk Script\n-- Description: Custom desktop tile script\n-- Keywords: zen, arrange\nreturn\n"
                .utf8
        )
        .write(to: scriptsDir.appendingPathComponent("tile-desk.luau"))
        try Data("#!/bin/sh\necho ok\n".utf8).write(to: scriptsDir.appendingPathComponent("quick-shell.sh"))
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: scriptsDir.appendingPathComponent("quick-shell.sh").path
        )

        let configScript = ConfigScriptController(
            fileURL: fixture.root.appendingPathComponent("config/init.luau"),
            settings: controller.settings
        ) { _ in }
        controller.configScript = configScript
        let evaluation = try await ConfigScriptLoader().evaluate(
            Data(#"omniwm.command("Init Named Command", function() end)"#.utf8),
            hyperMask: HyperKeyModifiers.default.carbonMask
        )
        XCTAssertTrue(configScript.apply(
            ConfigScriptLoad(versions: [:], result: .success(evaluation)),
            hyperMask: HyperKeyModifiers.default.carbonMask
        ))

        controller.settings.savedWindowGroups = [
            SavedWindowGroup(name: "Work", scope: .allWorkspaces, include: [.init(bundleId: "com.example.work")])
        ]
        controller.settings.layoutRecipes = [
            SavedLayoutRecipe(name: "Research Columns", group: "Work", action: .gatherColumn)
        ]

        var cliEntry = LauncherEntry()
        cliEntry.name = "List Workspaces CLI"
        cliEntry.kind = .command
        cliEntry.command = "echo ok"
        var appEntry = LauncherEntry()
        appEntry.name = "Skipped App Entry"
        appEntry.kind = .application
        appEntry.path = "/Applications/Safari.app"
        controller.settings.launcher.entries = [cliEntry, appEntry]

        _ = try fixture.show(mode: .scripts)
        let palette = fixture.palette

        XCTAssertEqual(palette.selectedMode, .scripts)
        XCTAssertTrue(palette.isExpanded)

        let items = palette.scriptBrowser.items
        XCTAssertTrue(items.contains { $0.source == .featuredAction && $0.launchTargetID == "gatherFinderWindows" })
        XCTAssertTrue(items.contains { $0.source == .omniScript && $0.title == "Tile Desk Script" })
        XCTAssertTrue(items.contains { $0.source == .omniScript && $0.title == "Quick Shell" })
        XCTAssertTrue(items.contains { $0.source == .scriptCommand && $0.title == "Init Named Command" })
        XCTAssertTrue(items.contains { $0.source == .layoutRecipe && $0.title == "Research Columns" })
        XCTAssertTrue(items.contains { $0.source == .launcherEntry && $0.title == "List Workspaces CLI" })
        XCTAssertFalse(items.contains { $0.source == .launcherEntry && $0.title == "Skipped App Entry" })
        XCTAssertTrue(items.contains { $0.source == .builtInCommand })
        XCTAssertFalse(items.contains { $0.source == .builtInCommand && $0.launchTargetID == "gatherFinderWindows" })
        XCTAssertFalse(items.contains { $0.source == .builtInCommand && $0.title == "Init Named Command" })

        // Verify empty-query shell rows contain section headings and pure list rows.
        let emptyShell = palette.shellData(size: CGSize(width: 680, height: 420))
        XCTAssertTrue(emptyShell.rows.contains { $0.kind == .heading && $0.title == "Featured Actions" })
        XCTAssertTrue(emptyShell.rows.contains { $0.kind == .heading && $0.title == "Scripts" })

        // Spotlight SPI ranking + pure-Swift fallback ranking both match exact/keyword terms cleanly.
        let spiMatches = OmniScriptQuickSearchRanker.rank(items, query: "Tile Desk Script", forceFallback: false)
        XCTAssertEqual(spiMatches.first?.title, "Tile Desk Script")
        let keywordFallback = OmniScriptQuickSearchRanker.rank(items, query: "zen", forceFallback: true)
        XCTAssertEqual(keywordFallback.first?.title, "Tile Desk Script")

        palette.searchText = "Tile Desk"
        let firstFiltered = try XCTUnwrap(palette.filteredScriptItems.first)
        XCTAssertEqual(firstFiltered.title, "Tile Desk Script")
        XCTAssertEqual(palette.selectedItemID, .scriptItem(firstFiltered.id))
        let searchShell = palette.shellData(size: CGSize(width: 680, height: 420))
        XCTAssertFalse(searchShell.rows.contains { $0.kind == .heading })

        if case let .command(_, command, _) = palette.resolvedScriptSelectionAction(for: .primary) {
            XCTAssertEqual(command, .runOmniScript("tile-desk.luau"))
        } else {
            XCTFail("Expected .runOmniScript command action for Luau script")
        }
        if case let .revealFile(revealURL) = palette.resolvedScriptSelectionAction(for: .reveal) {
            XCTAssertEqual(revealURL.lastPathComponent, "tile-desk.luau")
        } else {
            XCTFail("Expected .revealFile action for Luau script")
        }

        palette.searchText = "Research Columns"
        if case let .command(_, recipeCommand, _) = palette.resolvedScriptSelectionAction(for: .primary) {
            XCTAssertEqual(recipeCommand, .applyLayoutRecipe("Research Columns"))
        } else {
            XCTFail("Expected .applyLayoutRecipe command action")
        }

        palette.searchText = "List Workspaces CLI"
        if case let .launchEntry(_, entry, _) = palette.resolvedScriptSelectionAction(for: .primary) {
            XCTAssertEqual(entry.id, cliEntry.id)
        } else {
            XCTFail("Expected .launchEntry action")
        }

        palette.searchText = "Quick Shell"
        if case let .runOmniScript(_, script, _) = palette.resolvedScriptSelectionAction(for: .primary) {
            XCTAssertEqual(script.id, "quick-shell.sh")
        } else {
            XCTFail("Expected .runOmniScript action for shell script")
        }
    }
}
