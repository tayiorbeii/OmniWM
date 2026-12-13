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

    private func waitUntil(
        timeout: Duration = .seconds(5),
        condition: @MainActor () -> Bool
    ) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while !condition() {
            guard clock.now < deadline else {
                XCTFail("Timed out waiting for async OmniScript state")
                return
            }
            try await Task.sleep(for: .milliseconds(15))
        }
    }

    func testMetadataParserParsesCommentStylesShebangBOMAndHumanizesTitles() throws {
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

        let bomShebangSource = "\u{FEFF}#!/usr/bin/env omni\n-- Name: BOM Header\n-- Reads: workspaces\nreturn\n"
        let bomMeta = OmniScriptMetadataParser.parse(text: bomShebangSource)
        XCTAssertEqual(bomMeta.name, "BOM Header")
        XCTAssertEqual(bomMeta.reads, ["workspaces"])
        let normalizedBom = OmniScriptMetadataParser.normalizeLuauSourceText(bomShebangSource)
        XCTAssertTrue(normalizedBom.hasPrefix("--/usr/bin/env omni\n-- Name: BOM Header"))
        XCTAssertEqual(
            normalizedBom.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).count,
            5
        )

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

    func testCatalogDiscoversDisjointNamespacesBoundsAndCoalescesAsyncRefreshes() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("omni-cat-\(UUID())")
        let configDir = root.appendingPathComponent("config")
        let defaultScripts = configDir.appendingPathComponent("scripts")
        let nestedDir = defaultScripts.appendingPathComponent("work")
        let customDir = root.appendingPathComponent("custom-scripts")
        let canonicalCustomPath = try {
            try FileManager.default.createDirectory(at: customDir, withIntermediateDirectories: true)
            return customDir.resolvingSymlinksInPath().standardizedFileURL.path
        }()
        let customDigest = OmniScriptDefinition
            .sha256Hex16Bytes(canonicalCustomPath.precomposedStringWithCanonicalMapping)
        let nestedCollisionMimicDir = defaultScripts.appendingPathComponent("folder/\(customDigest)")
        let hiddenDir = defaultScripts.appendingPathComponent(".hidden-dir")
        let nodeModulesDir = defaultScripts.appendingPathComponent("node_modules")
        let deepTooFarDir = defaultScripts.appendingPathComponent("d1/d2/d3/d4")
        let symlinkLoop = defaultScripts.appendingPathComponent("loop")

        try FileManager.default.createDirectory(at: nestedDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: nestedCollisionMimicDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: hiddenDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: nodeModulesDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: deepTooFarDir, withIntermediateDirectories: true)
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
        try Data("-- Name: Default Folder Namespace Mimic\nreturn\n".utf8)
            .write(to: nestedCollisionMimicDir.appendingPathComponent("helper-gamma.py"))
        try Data("# Interpreter: /usr/bin/python3\nprint('extra')\n".utf8)
            .write(to: customDir.appendingPathComponent("extra-match.luau"))
        try Data("-- Name: Default Extra Match\nreturn\n".utf8)
            .write(
                to: defaultScripts.appendingPathComponent("folder")
                    .appendingPathComponent(customDigest)
                    .appendingPathComponent("extra-match.luau")
            )
        try Data("print('excluded without interpreter or +x')\n".utf8)
            .write(to: customDir.appendingPathComponent("ignored.py"))
        try Data("-- Name: Hidden Ignored\n".utf8)
            .write(to: hiddenDir.appendingPathComponent("secret.luau"))
        try Data("-- Name: Node Modules Ignored\n".utf8)
            .write(to: nodeModulesDir.appendingPathComponent("nm.luau"))
        try Data("-- Name: Too Deep Ignored\n".utf8)
            .write(to: deepTooFarDir.appendingPathComponent("deep.luau"))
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
        let arrange = try XCTUnwrap(catalog.scripts.first { $0.id == "default/arrange.luau" })
        XCTAssertEqual(arrange.kind, .luau)
        XCTAssertTrue(arrange.isDefaultFolder)
        let deploy = try XCTUnwrap(catalog.scripts.first { $0.id == "default/work/deploy-beta.sh" })
        XCTAssertEqual(deploy.kind, .executable)
        let helper = try XCTUnwrap(catalog.scripts.first {
            $0.title == "Helper Gamma" && !$0.isDefaultFolder
        })
        XCTAssertEqual(helper.id, "folder/\(customDigest)/helper-gamma.py")
        XCTAssertEqual(customDigest.count, 32)
        XCTAssertTrue(catalog.scripts.contains {
            $0.id == "default/folder/\(customDigest)/extra-match.luau" && $0.isDefaultFolder
        })
        XCTAssertTrue(catalog.scripts.contains {
            $0.id == "folder/\(customDigest)/extra-match.luau" && !$0.isDefaultFolder
        })
        XCTAssertFalse(catalog.scripts.contains { $0.title == "Too Deep Ignored" })

        // Coalesced overlapping async refreshes settle to the latest disk state.
        try Data("-- Name: Delta Script\n".utf8)
            .write(to: defaultScripts.appendingPathComponent("delta.luau"))
        catalog.refresh(extraFolders: [customDir.path])
        try Data("-- Name: Epsilon Script\n".utf8)
            .write(to: defaultScripts.appendingPathComponent("epsilon.luau"))
        catalog.refresh(extraFolders: [customDir.path])
        try await waitUntil {
            !catalog.isLoading && catalog.scripts.contains { $0.id == "default/epsilon.luau" }
        }
        XCTAssertTrue(catalog.scripts.contains { $0.id == "default/delta.luau" })
        XCTAssertTrue(catalog.scripts.contains { $0.id == "default/epsilon.luau" })
        catalog.stopWatching()
    }

    func testCatalogLiveWatcherDetectsMissingRootCreationAndHonorsStopAndRestart() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("omni-watch-\(UUID())")
        let configDir = root.appendingPathComponent("config")
        let defaultScripts = configDir.appendingPathComponent("scripts")
        try FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let canonicalConfig = configDir.resolvingSymlinksInPath().standardizedFileURL.path
        let catalog = OmniScriptCatalog(configDirectory: configDir)
        catalog.watchDebounceInterval = .milliseconds(35)
        var changes = 0
        catalog.onScriptsChanged = { changes += 1 }

        // Missing default scripts folder installs an ancestor watcher on configDir.
        catalog.refreshNow(extraFolders: [])
        XCTAssertEqual(catalog.activeWatchedPaths, [canonicalConfig])

        try FileManager.default.createDirectory(at: defaultScripts, withIntermediateDirectories: true)
        let canonicalScripts = defaultScripts.resolvingSymlinksInPath().standardizedFileURL.path
        try Data("-- Name: Live Alpha\nreturn\n".utf8)
            .write(to: defaultScripts.appendingPathComponent("live-alpha.luau"))

        try await waitUntil {
            catalog.scripts.contains { $0.id == "default/live-alpha.luau" }
                && catalog.activeWatchedPaths.contains(canonicalScripts)
        }

        // Write a second script inside the newly created folder and confirm live watcher picks it up.
        try Data("-- Name: Live Beta\nreturn\n".utf8)
            .write(to: defaultScripts.appendingPathComponent("live-beta.luau"))
        try await waitUntil {
            catalog.scripts.contains { $0.id == "default/live-beta.luau" }
        }

        // Stop watching clears active watched paths and ignores filesystem mutations until restarted.
        let countBeforeStop = changes
        catalog.stopWatching()
        XCTAssertTrue(catalog.activeWatchedPaths.isEmpty)

        try Data("-- Name: While Stopped\nreturn\n".utf8)
            .write(to: defaultScripts.appendingPathComponent("while-stopped.luau"))
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(changes, countBeforeStop)
        XCTAssertFalse(catalog.scripts.contains { $0.id == "default/while-stopped.luau" })

        // Restarting via refresh() scans pending changes and reinstalls folder watchers.
        catalog.refresh(extraFolders: [])
        try await waitUntil {
            !catalog.isLoading
                && catalog.scripts.contains { $0.id == "default/while-stopped.luau" }
                && catalog.activeWatchedPaths.contains(canonicalScripts)
        }

        try Data("-- Name: After Restart\nreturn\n".utf8)
            .write(to: defaultScripts.appendingPathComponent("after-restart.luau"))
        try await waitUntil {
            catalog.scripts.contains { $0.id == "default/after-restart.luau" }
        }
        catalog.stopWatching()
    }

    func testRunnerExecutesLuauImportsBOMShebangDiagnosticsRefusalsAndConcurrentShells() async throws {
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

        try Data("""
        local helper = {}
        helper.targetWorkspace = 2
        function helper.failHere()
            error("helper-line-4")
        end
        return helper
        """.utf8).write(to: scriptsDir.appendingPathComponent("helper.luau"))

        try Data("""
        -- Name: Notice And Switch
        omniwm.dispatch(omniwm.cmd.switchWorkspace(2))
        """.utf8).write(to: scriptsDir.appendingPathComponent("style-b.luau"))

        try Data("""
        -- Name: Read Workspaces And Switch Back
        -- Reads: workspaces
        return function(ctx)
            assert(type(ctx.workspaces) == "table" and #ctx.workspaces >= 2, "expected workspaces")
            omniwm.dispatch(omniwm.cmd.switchWorkspace(1))
        end
        """.utf8).write(to: scriptsDir.appendingPathComponent("style-b2.luau"))

        // Style A with UTF-8 BOM, shebang, and require() before omniwm.command().
        let styleAImportSource = "\u{FEFF}" + """
        #!/usr/bin/env omni
        -- Name: Imported Style A
        local helper = require("./helper")
        omniwm.command("Imported Style A", function()
            omniwm.dispatch(omniwm.cmd.switchWorkspace(helper.targetWorkspace))
        end)
        """
        try Data(styleAImportSource.utf8).write(to: scriptsDir.appendingPathComponent("style-a-import.luau"))

        // Style B2 with UTF-8 BOM, shebang, require(), and Reads header.
        let styleB2ImportSource = "\u{FEFF}" + """
        #!/usr/bin/env omni
        -- Name: Imported Style B2
        -- Reads: workspaces
        local helper = require("./helper")
        return function(ctx)
            assert(type(ctx.workspaces) == "table" and #ctx.workspaces >= helper.targetWorkspace)
            omniwm.dispatch(omniwm.cmd.switchWorkspace(1))
        end
        """
        try Data(styleB2ImportSource.utf8).write(to: scriptsDir.appendingPathComponent("style-b2-import.luau"))

        // Broken Style A error reports exact user line (BOM + shebang preserved as line 1).
        let brokenStyleASource = "\u{FEFF}" + """
        #!/usr/bin/env omni
        -- Name: Broken Style A
        local helper = require("./helper")
        omniwm.command("Broken Style A", function()
            error("style-a-line-5")
        end)
        """
        try Data(brokenStyleASource.utf8).write(to: scriptsDir.appendingPathComponent("broken-style-a.luau"))

        // Broken helper call preserves helper.luau line number without applying entry offset.
        try Data("""
        -- Name: Helper Error Source
        local helper = require("./helper")
        omniwm.command("Helper Error Source", function()
            helper.failHere()
        end)
        """.utf8).write(to: scriptsDir.appendingPathComponent("broken-helper-call.luau"))

        // Dispatch refusal on line 3 carries exact line number + typed refusal reason.
        try Data("""
        -- Name: Bad Dispatch Refusal
        local keep = 1
        omniwm.dispatch("mark", "remove", "missing-mark")
        """.utf8).write(to: scriptsDir.appendingPathComponent("bad-dispatch.luau"))

        let shellOutput = scriptsDir.appendingPathComponent("shell-sentinel.txt")
        let slowURL = scriptsDir.appendingPathComponent("slow-sentinel.sh")
        try Data("""
        #!/bin/sh
        sleep 0.25
        echo "script-ok" > "\(shellOutput.path)"
        """.utf8).write(to: slowURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: slowURL.path)

        let failURL = scriptsDir.appendingPathComponent("fast-fail.sh")
        try Data("#!/bin/sh\necho stderr-fail >&2\nexit 5\n".utf8).write(to: failURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: failURL.path)

        controller.omniScriptCatalog.refreshNow(extraFolders: [])

        let styleB = try XCTUnwrap(controller.omniScriptCatalog.script(withID: "default/style-b.luau"))
        let resB = await OmniScriptRunner.run(styleB, controller: controller).value
        XCTAssertEqual(resB, .executed)
        XCTAssertEqual(controller.activeWorkspace()?.id, ws2)

        let styleB2 = try XCTUnwrap(controller.omniScriptCatalog.script(withID: "default/style-b2.luau"))
        let resB2 = await OmniScriptRunner.run(styleB2, controller: controller).value
        XCTAssertEqual(resB2, .executed)
        XCTAssertEqual(controller.activeWorkspace()?.id, ws1)

        let styleAImport = try XCTUnwrap(controller.omniScriptCatalog.script(withID: "default/style-a-import.luau"))
        let resAImport = await OmniScriptRunner.run(styleAImport, controller: controller).value
        XCTAssertEqual(resAImport, .executed)
        XCTAssertEqual(controller.activeWorkspace()?.id, ws2)

        let styleB2Import = try XCTUnwrap(controller.omniScriptCatalog.script(withID: "default/style-b2-import.luau"))
        let resB2Import = await OmniScriptRunner.run(styleB2Import, controller: controller).value
        XCTAssertEqual(resB2Import, .executed)
        XCTAssertEqual(controller.activeWorkspace()?.id, ws1)

        let brokenStyleA = try XCTUnwrap(controller.omniScriptCatalog.script(withID: "default/broken-style-a.luau"))
        let resBrokenA = await OmniScriptRunner.run(brokenStyleA, controller: controller).value
        if case let .failed(message) = resBrokenA {
            XCTAssertTrue(message.contains("broken-style-a.luau:5:"), "Unexpected diagnostic: \(message)")
        } else {
            XCTFail("Expected Luau failure, got \(resBrokenA)")
        }

        let brokenHelper = try XCTUnwrap(controller.omniScriptCatalog.script(withID: "default/broken-helper-call.luau"))
        let resHelper = await OmniScriptRunner.run(brokenHelper, controller: controller).value
        if case let .failed(message) = resHelper {
            XCTAssertTrue(message.contains("helper.luau:4:"), "Expected helper line 4, got \(message)")
        } else {
            XCTFail("Expected helper failure, got \(resHelper)")
        }

        let badDispatch = try XCTUnwrap(controller.omniScriptCatalog.script(withID: "default/bad-dispatch.luau"))
        let resDispatch = await OmniScriptRunner.run(badDispatch, controller: controller).value
        if case let .failed(message) = resDispatch {
            XCTAssertTrue(message.contains("bad-dispatch.luau:3:"), "Expected dispatch line 3, got \(message)")
            XCTAssertTrue(
                message.contains(WindowMarkRefusal.unknownMark.rawValue),
                "Expected typed mark refusal, got \(message)"
            )
        } else {
            XCTFail("Expected dispatch refusal, got \(resDispatch)")
        }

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

        // Concurrent executable launches return independent invocation-specific outcomes without cross-talk.
        let slowScript = try XCTUnwrap(controller.omniScriptCatalog.script(withID: "default/slow-sentinel.sh"))
        let failScript = try XCTUnwrap(controller.omniScriptCatalog.script(withID: "default/fast-fail.sh"))
        async let slowResult = OmniScriptRunner.run(slowScript, controller: controller, environmentCache: envCache)
            .value
        async let fastResult = OmniScriptRunner.run(failScript, controller: controller, environmentCache: envCache)
            .value
        let (resSlow, resFail) = await (slowResult, fastResult)

        XCTAssertEqual(resSlow, .executed)
        XCTAssertEqual(
            try String(contentsOf: shellOutput, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
            "script-ok"
        )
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
        let script = try XCTUnwrap(controller.omniScriptCatalog.script(withID: "default/hotkey-focus.luau"))
        let actionID = script.actionID

        let spec = try XCTUnwrap(ActionCatalog.spec(for: actionID))
        XCTAssertEqual(spec.command, .runOmniScript("default/hotkey-focus.luau"))
        XCTAssertEqual(spec.category, .script)

        let reconciled = HotkeyBindingRegistry.reconcilingWorkspaceNumberBindings(
            try HotkeyBindingRegistry.resolve([PersistedHotkeyBinding(id: actionID, trigger: sampleChord)]),
            workspaceNames: ["1", "2"]
        )
        XCTAssertEqual(reconciled.first { $0.id == actionID }?.binding, sampleChord)

        XCTAssertTrue(controller.settings.hotkeyBindings.contains { $0.id == actionID })
        controller.settings.updateTrigger(for: actionID, newTrigger: sampleChord)
        XCTAssertTrue(controller.settings.isCommandFeatureEnabled(.runOmniScript("default/hotkey-focus.luau")))
        XCTAssertTrue(
            controller.settings.enabledAssignedDynamicHotkeyIDs(in: controller.settings.hotkeyBindings)
                .contains(actionID)
        )

        XCTAssertEqual(
            controller.commandHandler
                .handleHotkeyInvocation(HotkeyInvocation(command: .runOmniScript("default/hotkey-focus.luau"))),
            .executed
        )
        XCTAssertEqual(
            controller.commandHandler
                .handleHotkeyInvocation(HotkeyInvocation(command: .runOmniScript("default/missing.luau"))),
            .notFound
        )

        XCTAssertEqual(
            HotkeySettingsDisplayModel.search("Hotkey Focus", omniScripts: [script]).map(\.id),
            ["default/hotkey-focus.luau"]
        )

        // Opening and dismissing the palette must preserve WMController's permanent onScriptsChanged callback.
        _ = try fixture.show(mode: .scripts)
        fixture.palette.dismiss(reason: .cancel)
        XCTAssertNotNil(controller.omniScriptCatalog.onScriptsChanged)
        XCTAssertNil(controller.omniScriptCatalog.onPaletteScriptsChanged)
    }

    func testScriptsPaletteModeOpensExpandedNonBlockingBuildsAllSixTiersRanksAndKeepsQueryHistory() async throws {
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

        // Non-blocking presentation: non-disk tiers appear immediately while async discovery runs.
        XCTAssertTrue(controller.omniScriptCatalog.isLoading)
        XCTAssertFalse(palette.scriptBrowser.items.contains { $0.source == .omniScript })
        XCTAssertTrue(palette.scriptBrowser.items.contains { $0.source == .featuredAction })
        try await waitUntil {
            !controller.omniScriptCatalog.isLoading
                && palette.scriptBrowser.items.contains { $0.source == .omniScript && $0.title == "Quick Shell" }
        }

        let items = palette.scriptBrowser.items
        XCTAssertTrue(items.contains { $0.source == .featuredAction && $0.launchTargetID == "gatherFinderWindows" })
        let tileDeskScript = try XCTUnwrap(
            controller.omniScriptCatalog.script(withID: "default/tile-desk.luau")
        )
        XCTAssertTrue(items.contains { $0.source == .omniScript && $0.title == "Tile Desk Script" })
        XCTAssertTrue(items.contains { $0.source == .omniScript && $0.title == "Quick Shell" })
        XCTAssertTrue(items.contains { $0.source == .scriptCommand && $0.title == "Init Named Command" })
        XCTAssertTrue(items.contains { $0.source == .layoutRecipe && $0.title == "Research Columns" })
        XCTAssertTrue(items.contains { $0.source == .launcherEntry && $0.title == "List Workspaces CLI" })
        XCTAssertFalse(items.contains { $0.source == .launcherEntry && $0.title == "Skipped App Entry" })
        XCTAssertTrue(items.contains { $0.source == .builtInCommand })
        XCTAssertFalse(items.contains { $0.source == .builtInCommand && $0.launchTargetID == "gatherFinderWindows" })
        XCTAssertFalse(items.contains { $0.source == .builtInCommand && $0.title == "Init Named Command" })

        let emptyShell = palette.shellData(size: CGSize(width: 680, height: 420))
        XCTAssertTrue(emptyShell.rows.contains { $0.kind == .heading && $0.title == "Featured Actions" })
        XCTAssertTrue(emptyShell.rows.contains { $0.kind == .heading && $0.title == "Scripts" })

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

        let luauAction = try XCTUnwrap(palette.resolvedScriptSelectionAction(for: .primary))
        if case let .runOmniScript(_, script, query, _) = luauAction {
            XCTAssertEqual(script.id, "default/tile-desk.luau")
            XCTAssertEqual(query, "Tile Desk")
        } else {
            XCTFail("Expected .runOmniScript action preserving query for Luau script")
        }
        if case let .revealFile(revealURL) = palette.resolvedScriptSelectionAction(for: .reveal) {
            XCTAssertEqual(revealURL.lastPathComponent, "tile-desk.luau")
        } else {
            XCTFail("Expected .revealFile action for Luau script")
        }

        // Executing a Luau script via the palette action preserves searchText in launcher history.
        palette.actionExecutor.perform(.runOmniScript(controller, tileDeskScript, "Tile Desk", nil))
        try await waitUntil {
            controller.settings.launcherShortcutTarget(for: "Tile Desk") == tileDeskScript.actionID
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
        if case let .runOmniScript(_, script, query, target) = palette.resolvedScriptSelectionAction(for: .primary) {
            XCTAssertEqual(script.id, "default/quick-shell.sh")
            XCTAssertEqual(query, "Quick Shell")
            XCTAssertNil(target)
        } else {
            XCTFail("Expected .runOmniScript action for shell script")
        }
    }
}
