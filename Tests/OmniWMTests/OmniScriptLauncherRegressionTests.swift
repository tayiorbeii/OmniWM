// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation
@testable import OmniWM
import XCTest

@MainActor
final class OmniScriptLauncherRegressionTests: XCTestCase {
    private func waitUntil(
        timeout: Duration = .seconds(5),
        condition: @MainActor () -> Bool
    ) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while !condition() {
            guard clock.now < deadline else {
                XCTFail("Timed out waiting for async regression condition")
                return
            }
            try await Task.sleep(for: .milliseconds(15))
        }
    }

    func testCatalogTraversalBudgetLimitsDirectoryMaterialization() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("omni-budget-\(UUID())")
        let defaultScripts = root.appendingPathComponent("config/scripts")
        try FileManager.default.createDirectory(at: defaultScripts, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        for index in 1 ... 20 {
            let name = String(format: "script-%02d.luau", index)
            try Data("-- Name: Script \(index)\nreturn\n".utf8)
                .write(to: defaultScripts.appendingPathComponent(name))
        }

        let bounded = OmniScriptCatalog.scanWithWatchDirectories(
            defaultDirectory: defaultScripts,
            extraFolders: [],
            maxVisitedEntries: 5
        )
        XCTAssertEqual(bounded.visitedEntries, 5)
        XCTAssertLessThanOrEqual(bounded.scripts.count, 5)
        XCTAssertGreaterThan(bounded.scripts.count, 0)

        let full = OmniScriptCatalog.scanWithWatchDirectories(
            defaultDirectory: defaultScripts,
            extraFolders: [],
            maxVisitedEntries: OmniScriptCatalog.maxVisitedEntries
        )
        XCTAssertEqual(full.visitedEntries, 20)
        XCTAssertEqual(full.scripts.count, 20)
    }

    func testCatalogDiscardsSupersededRefreshResultsAndHonorsStopDuringInFlightScan() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("omni-superseded-\(UUID())")
        let configDir = root.appendingPathComponent("config")
        let dirA = root.appendingPathComponent("dirA")
        let dirB = root.appendingPathComponent("dirB")
        try FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dirA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dirB, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        try Data("-- Name: Alpha Only\nreturn\n".utf8).write(to: dirA.appendingPathComponent("alpha.luau"))
        try Data("-- Name: Beta Only\nreturn\n".utf8).write(to: dirB.appendingPathComponent("beta.luau"))

        let canonicalDirA = dirA.resolvingSymlinksInPath().standardizedFileURL.path
        let catalog = OmniScriptCatalog(configDirectory: configDir)

        var seenBatches: [[String]] = []
        catalog.onScriptsChanged = { [weak catalog] in
            seenBatches.append(catalog?.scripts.map(\.title) ?? [])
        }

        // Switching folder config while dirA scan is in flight must discard dirA results and watchers.
        catalog.refresh(extraFolders: [dirA.path])
        catalog.refresh(extraFolders: [dirB.path])

        try await waitUntil {
            !catalog.isLoading && catalog.scripts.map(\.title) == ["Beta Only"]
        }
        XCTAssertEqual(seenBatches, [["Beta Only"]])
        XCTAssertFalse(catalog.activeWatchedPaths.contains(canonicalDirA))

        // Stopping during an in-flight refresh prevents completion from installing watchers or publishing results.
        catalog.refresh(extraFolders: [dirA.path])
        XCTAssertTrue(catalog.isLoading)
        catalog.stopWatching()
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertFalse(catalog.isLoading)
        XCTAssertTrue(catalog.activeWatchedPaths.isEmpty)
        XCTAssertEqual(catalog.scripts.map(\.title), ["Beta Only"])
    }

    func testCatalogRebindsWatcherWhenWatchedDirectoryIsReplacedAtSamePath() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("omni-replace-\(UUID())")
        let configDir = root.appendingPathComponent("config")
        let defaultScripts = configDir.appendingPathComponent("scripts")
        let backupDir = root.appendingPathComponent("scripts-backup")
        try FileManager.default.createDirectory(at: defaultScripts, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        try Data("-- Name: Initial Script\nreturn\n".utf8)
            .write(to: defaultScripts.appendingPathComponent("initial.luau"))

        let catalog = OmniScriptCatalog(configDirectory: configDir)
        catalog.watchDebounceInterval = .milliseconds(35)
        catalog.refreshNow(extraFolders: [])
        let oldInode = try XCTUnwrap(catalog.activeWatchedInodes.last)

        try FileManager.default.moveItem(at: defaultScripts, to: backupDir)
        try FileManager.default.createDirectory(at: defaultScripts, withIntermediateDirectories: true)
        try Data("-- Name: Replaced First\nreturn\n".utf8)
            .write(to: defaultScripts.appendingPathComponent("replaced.luau"))

        try await waitUntil {
            catalog.scripts.contains { $0.id == "default/replaced.luau" }
                && !catalog.scripts.contains { $0.id == "default/initial.luau" }
                && catalog.activeWatchedInodes.last != oldInode
        }

        // Subsequent mutations in the new directory inode must continue firing live updates.
        try Data("-- Name: Follow Up After Replace\nreturn\n".utf8)
            .write(to: defaultScripts.appendingPathComponent("follow-up.luau"))
        try await waitUntil {
            catalog.scripts.contains { $0.id == "default/follow-up.luau" }
        }
        catalog.stopWatching()
    }

    func testCatalogRecoversFromScanToOpenDirectoryReplacementAndIntermediateMissingRootCreation() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("omni-race-\(UUID())")
        let configDir = root.appendingPathComponent("config")
        let defaultScripts = configDir.appendingPathComponent("scripts")
        let displacedDir = root.appendingPathComponent("displaced")
        try FileManager.default.createDirectory(at: defaultScripts, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        try Data("-- Name: Pre Race Script\nreturn\n".utf8)
            .write(to: defaultScripts.appendingPathComponent("pre-race.luau"))

        let driftCatalog = OmniScriptCatalog(configDirectory: configDir)
        var didReplaceDuringInstall = false
        driftCatalog.beforeWatchInstallHook = { [weak driftCatalog] in
            guard !didReplaceDuringInstall else { return }
            didReplaceDuringInstall = true
            driftCatalog?.beforeWatchInstallHook = nil
            try? FileManager.default.moveItem(at: defaultScripts, to: displacedDir)
            try? FileManager.default.createDirectory(at: defaultScripts, withIntermediateDirectories: true)
            try? Data("-- Name: Post Race Script\nreturn\n".utf8)
                .write(to: defaultScripts.appendingPathComponent("post-race.luau"))
        }
        driftCatalog.refreshNow(extraFolders: [])
        XCTAssertTrue(didReplaceDuringInstall)
        try await waitUntil {
            !driftCatalog.isLoading && driftCatalog.scripts.map(\.id) == ["default/post-race.luau"]
        }
        driftCatalog.stopWatching()

        let missingRootBase = root.appendingPathComponent("missing-base")
        try FileManager.default.createDirectory(at: missingRootBase, withIntermediateDirectories: true)
        let hookParent = missingRootBase.appendingPathComponent("hook-parent")
        let hookScripts = hookParent.appendingPathComponent("scripts")
        let canonicalRootBase = missingRootBase.resolvingSymlinksInPath().standardizedFileURL.path
        let canonicalHookParent = "\(canonicalRootBase)/hook-parent"

        let missingCatalog = OmniScriptCatalog(configDirectory: configDir)
        missingCatalog.watchDebounceInterval = .milliseconds(35)
        var didCreateIntermediateDuringInstall = false
        missingCatalog.beforeWatchInstallHook = { [weak missingCatalog] in
            guard !didCreateIntermediateDuringInstall else { return }
            didCreateIntermediateDuringInstall = true
            missingCatalog?.beforeWatchInstallHook = nil
            try? FileManager.default.createDirectory(at: hookParent, withIntermediateDirectories: false)
        }
        missingCatalog.refreshNow(extraFolders: [hookScripts.path])
        XCTAssertTrue(didCreateIntermediateDuringInstall)
        try await waitUntil {
            !missingCatalog.isLoading && missingCatalog.activeWatchedPaths.contains(canonicalHookParent)
        }
        try FileManager.default.createDirectory(at: hookScripts, withIntermediateDirectories: false)
        try Data("-- Name: Intermediate Nested Script\nreturn\n".utf8)
            .write(to: hookScripts.appendingPathComponent("nested.luau"))
        try await waitUntil {
            missingCatalog.scripts.contains { $0.title == "Intermediate Nested Script" }
        }
        missingCatalog.stopWatching()

        let liveParent = missingRootBase.appendingPathComponent("live-parent")
        let liveScripts = liveParent.appendingPathComponent("scripts")
        let canonicalLiveParent = "\(canonicalRootBase)/live-parent"
        let liveCatalog = OmniScriptCatalog(configDirectory: configDir)
        liveCatalog.watchDebounceInterval = .milliseconds(35)
        liveCatalog.refreshNow(extraFolders: [liveScripts.path])
        try await waitUntil {
            liveCatalog.activeWatchedPaths.contains(canonicalRootBase)
        }
        try FileManager.default.createDirectory(at: liveParent, withIntermediateDirectories: false)
        try await waitUntil {
            liveCatalog.activeWatchedPaths.contains(canonicalLiveParent)
        }
        try FileManager.default.createDirectory(at: liveScripts, withIntermediateDirectories: false)
        try Data("-- Name: Two Level Discovered\nreturn\n".utf8)
            .write(to: liveScripts.appendingPathComponent("two-level.luau"))
        try await waitUntil {
            liveCatalog.scripts.contains { $0.title == "Two Level Discovered" }
        }
        liveCatalog.stopWatching()
    }

    func testRunnerReportsWorkspaceBatchAndProgramLaunchDiagnosticsAndCancellation() async throws {
        let fixture = CommandPaletteFocusFixture()
        defer { fixture.cleanup() }
        let controller = fixture.controller
        let scriptsDir = controller.omniScriptCatalog.defaultDirectoryURL
        try FileManager.default.createDirectory(at: scriptsDir, withIntermediateDirectories: true)

        let manager = controller.workspaceManager
        let ws1 = try XCTUnwrap(manager.workspaceId(for: "1", createIfMissing: true))
        let ws2 = try XCTUnwrap(manager.workspaceId(for: "2", createIfMissing: true))
        let tok1 = WindowToken(pid: 96_051, windowId: 96_151)
        _ = WindowAdmissionTestSupport.track(tok1, in: ws1, controller: controller)
        _ = WindowAdmissionTestSupport.track(
            WindowToken(pid: 96_052, windowId: 96_152),
            in: ws2,
            controller: controller
        )
        await WindowAdmissionTestSupport.drainLayoutRefreshes(controller)
        _ = manager.setManagedFocus(tok1, in: ws1)

        try Data("""
        -- Name: Workspace Refusal
        local unused = 1
        omniwm.dispatch("workspace", "rename", { name = "9999" }, "Renamed")
        """.utf8).write(to: scriptsDir.appendingPathComponent("workspace-refusal.luau"))

        try Data("""
        -- Name: Batch Refusal
        -- Reads: workspaceWindows
        return function(ctx)
            local firstID = ctx.workspaceWindows[1].id
            omniwm.dispatch("batch", { { action = "move-to-workspace", id = firstID, workspaceId = "00000000-0000-0000-0000-000000000001" } })
        end
        """.utf8).write(to: scriptsDir.appendingPathComponent("batch-refusal.luau"))

        try Data("""
        -- Name: Program Launch Failure
        local unused = 1
        omniwm.dispatch(omniwm.act.launch({ "/nonexistent-omniwm-test-binary" }))
        """.utf8).write(to: scriptsDir.appendingPathComponent("program-fail.luau"))

        try Data("""
        -- Name: Slow Cancellable Launch
        omniwm.dispatch(omniwm.act.launch({ "/bin/sleep", "2" }))
        """.utf8).write(to: scriptsDir.appendingPathComponent("slow-cancel.luau"))

        controller.omniScriptCatalog.refreshNow(extraFolders: [])

        let wsRefusal = try XCTUnwrap(controller.omniScriptCatalog.script(withID: "default/workspace-refusal.luau"))
        let wsResult = await OmniScriptRunner.run(wsRefusal, controller: controller).value
        if case let .failed(message) = wsResult {
            XCTAssertTrue(message.contains("workspace-refusal.luau:3:"), "Expected line 3, got \(message)")
        } else {
            XCTFail("Expected workspace refusal failure, got \(wsResult)")
        }

        let batchRefusal = try XCTUnwrap(controller.omniScriptCatalog.script(withID: "default/batch-refusal.luau"))
        let batchResult = await OmniScriptRunner.run(batchRefusal, controller: controller).value
        if case let .failed(message) = batchResult {
            XCTAssertTrue(message.contains("batch-refusal.luau:5:"), "Expected line 5, got \(message)")
            XCTAssertTrue(message.contains("batch row 1:"), "Expected typed batch refusal, got \(message)")
        } else {
            XCTFail("Expected batch refusal failure, got \(batchResult)")
        }

        let programFail = try XCTUnwrap(controller.omniScriptCatalog.script(withID: "default/program-fail.luau"))
        let programResult = await OmniScriptRunner.run(programFail, controller: controller).value
        if case let .failed(message) = programResult {
            XCTAssertTrue(message.contains("program-fail.luau:3:"), "Expected line 3, got \(message)")
        } else {
            XCTFail("Expected program failure, got \(programResult)")
        }

        let cancellable = try XCTUnwrap(controller.omniScriptCatalog.script(withID: "default/slow-cancel.luau"))
        let cancelTask = OmniScriptRunner.run(cancellable, controller: controller, query: "Slow Cancel")
        cancelTask.cancel()
        let cancelOutcome = await cancelTask.value
        XCTAssertEqual(cancelOutcome, .failed("Script execution was cancelled."))
        XCTAssertNil(controller.settings.launcherShortcutTarget(for: "Slow Cancel"))

        let target = controller.configScriptTarget()
        let emptyDispatchTask = Task { @MainActor () -> Bool in
            await Task.yield()
            do {
                try await OmniScriptRunner.applyDispatches(
                    [],
                    target: target,
                    controller: controller,
                    launchCaptureMask: 0
                )
                return false
            } catch is CancellationError {
                return true
            } catch {
                XCTFail("Unexpected error from cancelled empty dispatches: \(error)")
                return false
            }
        }
        emptyDispatchTask.cancel()
        let emptyCancelled = await emptyDispatchTask.value
        XCTAssertTrue(emptyCancelled)

        var hookedIndices: [Int] = []
        defer { OmniScriptRunner.onAfterDispatchHook = nil }
        let multiDispatchTask = Task { @MainActor () -> Bool in
            await Task.yield()
            do {
                try await OmniScriptRunner.applyDispatches(
                    [
                        ConfigScriptDispatch(operation: .native(.workspace(.switchTo(1))), source: "test", line: 1),
                        ConfigScriptDispatch(operation: .native(.workspace(.switchTo(0))), source: "test", line: 2)
                    ],
                    target: target,
                    controller: controller,
                    launchCaptureMask: 0
                )
                return false
            } catch is CancellationError {
                return true
            } catch {
                XCTFail("Unexpected error from cancelled multi-dispatch batch: \(error)")
                return false
            }
        }
        OmniScriptRunner.onAfterDispatchHook = { index in
            hookedIndices.append(index)
            if index == 0 {
                multiDispatchTask.cancel()
            }
        }
        let multiCancelled = await multiDispatchTask.value
        XCTAssertTrue(multiCancelled)
        XCTAssertEqual(hookedIndices, [0])
        XCTAssertEqual(controller.activeWorkspace()?.id, ws2)
    }

    func testFocusedLuauPaletteExecutionChecksEligibilityResolvesLiveAndReportsInterruption() async throws {
        let app = NSRunningApplication.current
        var frontmostApp: NSRunningApplication?
        var presentedMessages: [String] = []
        let fixture = CommandPaletteFocusFixture { environment in
            environment.ownProcessIdentifier = { -1 }
            environment.runningApplication = { pid in pid == app.processIdentifier ? app : nil }
            environment.frontmostApplication = { frontmostApp }
            environment.restoreCommandFocus = { _ in true }
            environment.presentCommandFailure = { presentedMessages.append($0) }
        }
        defer { fixture.cleanup() }
        let controller = fixture.controller
        let scriptsDir = controller.omniScriptCatalog.defaultDirectoryURL
        try FileManager.default.createDirectory(at: scriptsDir, withIntermediateDirectories: true)

        let ws1 = try XCTUnwrap(controller.workspaceManager.workspaceId(for: "1", createIfMissing: true))
        let ws2 = try XCTUnwrap(controller.workspaceManager.workspaceId(for: "2", createIfMissing: true))
        let ws3 = try XCTUnwrap(controller.workspaceManager.workspaceId(for: "3", createIfMissing: true))
        let tok1 = WindowToken(pid: app.processIdentifier, windowId: 96_201)
        _ = WindowAdmissionTestSupport.track(tok1, in: ws1, controller: controller)
        _ = WindowAdmissionTestSupport.track(
            WindowToken(pid: app.processIdentifier, windowId: 96_202),
            in: ws2,
            controller: controller
        )
        _ = WindowAdmissionTestSupport.track(
            WindowToken(pid: app.processIdentifier, windowId: 96_203),
            in: ws3,
            controller: controller
        )
        await WindowAdmissionTestSupport.drainLayoutRefreshes(controller)
        _ = controller.workspaceManager.setManagedFocus(tok1, in: ws1)

        try Data("""
        -- Name: Switch Focus Target Script
        omniwm.dispatch(omniwm.cmd.switchWorkspace(2))
        """.utf8).write(to: scriptsDir.appendingPathComponent("focus-switch.luau"))
        controller.omniScriptCatalog.refreshNow(extraFolders: [])
        let script = try XCTUnwrap(controller.omniScriptCatalog.script(withID: "default/focus-switch.luau"))
        let target = CommandPaletteFocusTarget(app: .init(app: app), focusedWindow: nil, focusedWindowID: nil)
        let executor = fixture.palette.actionExecutor

        // 1. Interruption by another app during Luau focus restoration reports focusInterrupted.
        executor.perform(.runOmniScript(controller, script, "Switch Focus", target))
        executor.applicationActivated(pid: app.processIdentifier + 1)
        frontmostApp = app
        executor.applicationActivated(pid: app.processIdentifier)
        XCTAssertEqual(presentedMessages, ["Focus moved to another app."])
        XCTAssertEqual(controller.activeWorkspace()?.id, ws1)
        presentedMessages.removeAll()

        // 2. commandsEnabled = false toggled before focus restoration completes refuses execution cleanly.
        frontmostApp = nil
        controller.isEnabled = false
        executor.perform(.runOmniScript(controller, script, "Disabled Switch", target))
        frontmostApp = app
        executor.applicationActivated(pid: app.processIdentifier)
        XCTAssertEqual(presentedMessages, ["This feature is disabled."])
        XCTAssertEqual(controller.activeWorkspace()?.id, ws1)
        XCTAssertNil(controller.settings.launcherShortcutTarget(for: "Disabled Switch"))
        presentedMessages.removeAll()

        // 3. Valid focus restoration resolves live script, switches workspace, and saves query history.
        controller.isEnabled = true
        frontmostApp = nil
        executor.perform(.runOmniScript(controller, script, "Switch Focus", target))
        XCTAssertEqual(controller.activeWorkspace()?.id, ws1)
        frontmostApp = app
        executor.applicationActivated(pid: app.processIdentifier)
        try await waitUntil {
            controller.activeWorkspace()?.id == ws2
                && controller.settings.launcherShortcutTarget(for: "Switch Focus") == script.actionID
        }
        XCTAssertTrue(presentedMessages.isEmpty)

        // 4. Updating the script on disk before focus restoration finishes runs the live updated definition.
        XCTAssertTrue(controller.workspaceNavigationHandler.switchWorkspace(rawWorkspaceID: "1"))
        let staleCopyURL = controller.omniScriptCatalog.defaultDirectoryURL
            .deletingLastPathComponent()
            .appendingPathComponent("stale-copy.luau")
        try Data("-- Name: Stale Cached Focus Title\nomniwm.dispatch(omniwm.cmd.switchWorkspace(2))\n".utf8)
            .write(to: staleCopyURL)
        let staleScript = OmniScriptDefinition(
            id: script.id,
            fileURL: staleCopyURL,
            folderURL: script.folderURL,
            isDefaultFolder: script.isDefaultFolder,
            relativePath: script.relativePath,
            kind: .luau,
            title: "Stale Cached Focus Title",
            subtitle: script.subtitle,
            symbol: script.symbol,
            metadata: OmniScriptMetadata(),
            modifiedAt: nil
        )
        frontmostApp = nil
        executor.perform(.runOmniScript(controller, staleScript, "Switch Focus Updated", target))
        try Data("""
        -- Name: Live Updated Focus Title
        -- Reads: workspaces
        if ctx.workspaces and #ctx.workspaces >= 3 then
            omniwm.dispatch(omniwm.cmd.switchWorkspace(3))
        end
        """.utf8).write(to: scriptsDir.appendingPathComponent("focus-switch.luau"))
        controller.omniScriptCatalog.refreshNow(extraFolders: [])
        frontmostApp = app
        executor.applicationActivated(pid: app.processIdentifier)
        try await waitUntil {
            controller.activeWorkspace()?.id == ws3
                && controller.settings.launcherShortcutTarget(for: "Switch Focus Updated") == script.actionID
                && controller.settings.launcherShortcutDisplayName(for: "Switch Focus Updated")
                == "Live Updated Focus Title"
        }
        XCTAssertTrue(presentedMessages.isEmpty)

        // 5. Deleting the script before focus restoration finishes reports unavailability.
        let removedScript = try XCTUnwrap(controller.omniScriptCatalog.script(withID: "default/focus-switch.luau"))
        frontmostApp = nil
        executor.perform(.runOmniScript(controller, removedScript, "Deleted Switch", target))
        try FileManager.default.removeItem(at: scriptsDir.appendingPathComponent("focus-switch.luau"))
        controller.omniScriptCatalog.refreshNow(extraFolders: [])
        frontmostApp = app
        executor.applicationActivated(pid: app.processIdentifier)
        XCTAssertEqual(presentedMessages, ["This script command is no longer available."])
        XCTAssertEqual(controller.activeWorkspace()?.id, ws3)
    }

    func testPaletteNonScriptOpenSkipsEagerScriptBuildUntilScriptsMode() throws {
        let fixture = CommandPaletteFocusFixture()
        defer { fixture.cleanup() }
        let scriptsDir = fixture.controller.omniScriptCatalog.defaultDirectoryURL
        try FileManager.default.createDirectory(at: scriptsDir, withIntermediateDirectories: true)
        try Data("-- Name: Lazy Check\nreturn\n".utf8).write(to: scriptsDir.appendingPathComponent("lazy-check.luau"))
        fixture.controller.omniScriptCatalog.refreshNow(extraFolders: [])

        _ = try fixture.show(mode: .windows)
        XCTAssertEqual(fixture.palette.selectedMode, .windows)
        XCTAssertTrue(fixture.palette.scriptBrowser.items.isEmpty)

        fixture.palette.selectedMode = .scripts
        XCTAssertTrue(fixture.palette.scriptBrowser.items.contains { $0.title == "Lazy Check" })
    }

    func testCatalogDiscoversLateFileCreatedInExistingDirectoryDuringWatchInstall() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("omni-existing-late-\(UUID())")
        let configDir = root.appendingPathComponent("config")
        let defaultScripts = configDir.appendingPathComponent("scripts")
        try FileManager.default.createDirectory(at: defaultScripts, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        try Data("-- Name: Existing First\nreturn\n".utf8)
            .write(to: defaultScripts.appendingPathComponent("existing.luau"))
        let canonicalScriptsDir = defaultScripts.resolvingSymlinksInPath().standardizedFileURL.path
        let originalInode = try XCTUnwrap(OmniScriptCatalog.directoryIdentity(forPath: canonicalScriptsDir)?.inode)

        let catalog = OmniScriptCatalog(configDirectory: configDir)
        catalog.watchDebounceInterval = .milliseconds(25)
        var didCreateLateFile = false
        catalog.beforeWatchInstallHook = { [weak catalog] in
            guard !didCreateLateFile else { return }
            didCreateLateFile = true
            catalog?.beforeWatchInstallHook = nil
            try? Data("-- Name: Late Existing Dir Script\nreturn\n".utf8)
                .write(to: defaultScripts.appendingPathComponent("late.luau"))
        }
        catalog.refreshNow(extraFolders: [])
        XCTAssertTrue(didCreateLateFile)
        XCTAssertEqual(OmniScriptCatalog.directoryIdentity(forPath: canonicalScriptsDir)?.inode, originalInode)
        try await waitUntil {
            catalog.scripts.contains { $0.id == "default/late.luau" && $0.title == "Late Existing Dir Script" }
        }
        catalog.stopWatching()
    }

    func testInPlaceFileHandleEditsTriggerCatalogWatchAndRunnerMetadataRevalidation() async throws {
        let fixture = CommandPaletteFocusFixture()
        defer { fixture.cleanup() }
        let controller = fixture.controller
        let catalog = controller.omniScriptCatalog
        catalog.watchDebounceInterval = .milliseconds(25)
        let scriptsDir = catalog.defaultDirectoryURL
        try FileManager.default.createDirectory(at: scriptsDir, withIntermediateDirectories: true)

        let ws1 = try XCTUnwrap(controller.workspaceManager.workspaceId(for: "1", createIfMissing: true))
        let ws2 = try XCTUnwrap(controller.workspaceManager.workspaceId(for: "2", createIfMissing: true))
        let tok1 = WindowToken(pid: 96_301, windowId: 96_351)
        _ = WindowAdmissionTestSupport.track(tok1, in: ws1, controller: controller)
        _ = WindowAdmissionTestSupport.track(
            WindowToken(pid: 96_302, windowId: 96_352),
            in: ws2,
            controller: controller
        )
        await WindowAdmissionTestSupport.drainLayoutRefreshes(controller)
        _ = controller.workspaceManager.setManagedFocus(tok1, in: ws1)

        let luauURL = scriptsDir.appendingPathComponent("inplace.luau")
        try Data("-- Name: Stale Luau\nreturn\n".utf8).write(to: luauURL)
        let shellURL = scriptsDir.appendingPathComponent("inplace.sh")
        try Data("# Name: Stale Shell\n# Interpreter: /usr/bin/false\nexit 1\n".utf8).write(to: shellURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: shellURL.path)

        catalog.refreshNow(extraFolders: [])
        let staleCachedLuau = try XCTUnwrap(catalog.script(withID: "default/inplace.luau"))
        let staleCachedShell = try XCTUnwrap(catalog.script(withID: "default/inplace.sh"))
        let originalLuauInode = try XCTUnwrap(
            OmniScriptCatalog.directoryIdentity(forPath: luauURL.resolvingSymlinksInPath().standardizedFileURL.path)?
                .inode
        )
        let originalShellInode = try XCTUnwrap(
            OmniScriptCatalog.directoryIdentity(forPath: shellURL.resolvingSymlinksInPath().standardizedFileURL.path)?
                .inode
        )

        let updatedLuauHandle = try FileHandle(forUpdating: luauURL)
        try updatedLuauHandle.truncate(atOffset: 0)
        try updatedLuauHandle.write(contentsOf: Data("""
        -- Name: In Place Luau
        -- Reads: workspaces
        if ctx.workspaces and #ctx.workspaces >= 2 then
            omniwm.dispatch(omniwm.cmd.switchWorkspace(2))
        end
        """.utf8))
        try updatedLuauHandle.synchronize()
        try updatedLuauHandle.close()
        XCTAssertEqual(
            OmniScriptCatalog.directoryIdentity(forPath: luauURL.resolvingSymlinksInPath().standardizedFileURL.path)?
                .inode,
            originalLuauInode
        )

        let luauOutcome = await OmniScriptRunner.run(
            staleCachedLuau,
            controller: controller,
            query: "In Place Luau Query"
        ).value
        XCTAssertEqual(luauOutcome, .executed)
        XCTAssertEqual(controller.activeWorkspace()?.id, ws2)
        XCTAssertEqual(
            controller.settings.launcherShortcutDisplayName(for: "In Place Luau Query"),
            "In Place Luau"
        )

        let updatedShellHandle = try FileHandle(forUpdating: shellURL)
        try updatedShellHandle.truncate(atOffset: 0)
        try updatedShellHandle.write(contentsOf: Data("""
        # Name: In Place Shell
        # Interpreter: /bin/sh
        echo ok
        """.utf8))
        try updatedShellHandle.synchronize()
        try updatedShellHandle.close()
        XCTAssertEqual(
            OmniScriptCatalog.directoryIdentity(forPath: shellURL.resolvingSymlinksInPath().standardizedFileURL.path)?
                .inode,
            originalShellInode
        )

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

        let shellOutcome = await OmniScriptRunner.run(
            staleCachedShell,
            controller: controller,
            query: "In Place Shell Query",
            environmentCache: envCache
        ).value
        XCTAssertEqual(shellOutcome, .executed)
        XCTAssertEqual(
            controller.settings.launcherShortcutDisplayName(for: "In Place Shell Query"),
            "In Place Shell"
        )

        try await waitUntil {
            catalog.script(withID: "default/inplace.luau")?.title == "In Place Luau"
                && catalog.script(withID: "default/inplace.luau")?.metadata.reads == ["workspaces"]
                && catalog.script(withID: "default/inplace.sh")?.title == "In Place Shell"
                && catalog.script(withID: "default/inplace.sh")?.metadata.interpreter == "/bin/sh"
        }
        catalog.stopWatching()
    }

    func testMetadataParserHandlesMultibyteUTF8AcrossHeaderBoundaryAndRejectsInvalidUTF8() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("omni-utf8-header-\(UUID())")
        let scriptsDir = root.appendingPathComponent("scripts")
        try FileManager.default.createDirectory(at: scriptsDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let boundaryURL = scriptsDir.appendingPathComponent("utf8-boundary.sh")
        let headerPrefix = "# Name: Multibyte Boundary\n# Interpreter: /bin/sh\n# "
        let targetByteOffset = OmniScriptMetadataParser.maxHeaderBytes - 2
        let padCount = targetByteOffset - headerPrefix.utf8.count
        let content = headerPrefix + String(repeating: "a", count: padCount) + "\u{2014}\necho ok\n"
        let data = Data(content.utf8)
        XCTAssertEqual(data[OmniScriptMetadataParser.maxHeaderBytes - 2], 0xE2)
        XCTAssertEqual(data[OmniScriptMetadataParser.maxHeaderBytes], 0x94)
        try data.write(to: boundaryURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: boundaryURL.path)

        let parsed = OmniScriptMetadataParser.parse(fileURL: boundaryURL)
        XCTAssertEqual(parsed.name, "Multibyte Boundary")
        XCTAssertEqual(parsed.interpreter, "/bin/sh")

        let discovered = OmniScriptCatalog.scan(defaultDirectory: scriptsDir, extraFolders: [])
        XCTAssertTrue(
            discovered.contains { $0.id == "default/utf8-boundary.sh" && $0.title == "Multibyte Boundary" }
        )

        let corruptURL = scriptsDir.appendingPathComponent("corrupt.sh")
        let corruptBytes: [UInt8] = [
            0x23, 0x20, 0x4E, 0x61, 0x6D, 0x65, 0x3A, 0x20, 0x42, 0x61, 0x64, 0x0A, 0xFF, 0xFE
        ]
        try Data(corruptBytes).write(to: corruptURL)
        XCTAssertEqual(OmniScriptMetadataParser.parse(fileURL: corruptURL), OmniScriptMetadata())

        let invalidBoundaryPrefixes: [[UInt8]] = [
            [0xE0, 0x80],
            [0xED, 0xA0],
            [0xF0, 0x80],
            [0xF4, 0x90]
        ]
        for (index, invalidPrefix) in invalidBoundaryPrefixes.enumerated() {
            let url = scriptsDir.appendingPathComponent("invalid-utf8-\(index).sh")
            let prefixData = Data((headerPrefix + String(repeating: "a", count: padCount)).utf8)
            XCTAssertEqual(prefixData.count, OmniScriptMetadataParser.maxHeaderBytes - 2)
            var invalidData = prefixData
            invalidData.append(contentsOf: invalidPrefix)
            invalidData.append(contentsOf: [0x80, 0x0A])
            try invalidData.write(to: url)
            XCTAssertEqual(OmniScriptMetadataParser.parse(fileURL: url), OmniScriptMetadata())
        }
    }

    func testExecutableCancellationDuringEnvironmentPreparationSkipsLaunchAndHistory() async throws {
        let fixture = CommandPaletteFocusFixture()
        defer { fixture.cleanup() }
        let controller = fixture.controller
        let scriptsDir = controller.omniScriptCatalog.defaultDirectoryURL
        try FileManager.default.createDirectory(at: scriptsDir, withIntermediateDirectories: true)

        let slowHelperURL = fixture.root.appendingPathComponent("slow-env-helper.sh")
        try Data("""
        #!/bin/sh
        /bin/sleep 0.25
        printf '%s\\0PATH=/usr/bin:/bin\\0' "$2"
        """.utf8).write(to: slowHelperURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: slowHelperURL.path)

        let markerURL = fixture.root.appendingPathComponent("should-not-exist.marker")
        let targetScriptURL = scriptsDir.appendingPathComponent("slow-cancelled-exec.sh")
        try Data("""
        # Name: Slow Cancelled Exec
        # Interpreter: /bin/sh
        /usr/bin/touch '\(markerURL.path)'
        """.utf8).write(to: targetScriptURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: targetScriptURL.path)

        controller.omniScriptCatalog.refreshNow(extraFolders: [])
        let script = try XCTUnwrap(controller.omniScriptCatalog.script(withID: "default/slow-cancelled-exec.sh"))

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
        let slowCache = LauncherEnvironmentCache(helperExecutable: slowHelperURL)

        let task = OmniScriptRunner.run(
            script,
            controller: controller,
            query: "Cancelled Exec",
            environmentCache: slowCache
        )
        try await Task.sleep(for: .milliseconds(40))
        task.cancel()
        let outcome = await task.value
        XCTAssertEqual(outcome, .failed("Script execution was cancelled."))

        try await Task.sleep(for: .milliseconds(350))
        XCTAssertFalse(FileManager.default.fileExists(atPath: markerURL.path))
        XCTAssertNil(controller.settings.launcherShortcutTarget(for: "Cancelled Exec"))
    }

    func testCatalogRecoversNonExecutableShellScriptAfterDelayedInPlaceTruncateAndRewrite() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("omni-transient-\(UUID())")
        let configDir = root.appendingPathComponent("config")
        let scriptsDir = configDir.appendingPathComponent("scripts")
        try FileManager.default.createDirectory(at: scriptsDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let shellURL = scriptsDir.appendingPathComponent("transient.sh")
        try Data("# Name: Transient Initial\n# Interpreter: /bin/sh\necho ok\n".utf8).write(to: shellURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: shellURL.path)

        let catalog = OmniScriptCatalog(configDirectory: configDir)
        catalog.watchDebounceInterval = .milliseconds(25)
        catalog.refreshNow(extraFolders: [])
        XCTAssertEqual(catalog.script(withID: "default/transient.sh")?.title, "Transient Initial")

        let canonicalShellPath = shellURL.resolvingSymlinksInPath().standardizedFileURL.path
        let originalInode = try XCTUnwrap(OmniScriptCatalog.directoryIdentity(forPath: canonicalShellPath)?.inode)

        let handle = try FileHandle(forUpdating: shellURL)
        try handle.truncate(atOffset: 0)
        try handle.synchronize()
        try await waitUntil {
            catalog.script(withID: "default/transient.sh") == nil
        }

        try handle.write(contentsOf: Data("# Name: Transient Recovered\n# Interpreter: /bin/sh\necho back\n".utf8))
        try handle.synchronize()
        try handle.close()
        XCTAssertEqual(OmniScriptCatalog.directoryIdentity(forPath: canonicalShellPath)?.inode, originalInode)

        try await waitUntil {
            catalog.script(withID: "default/transient.sh")?.title == "Transient Recovered"
                && catalog.script(withID: "default/transient.sh")?.metadata.interpreter == "/bin/sh"
        }
        catalog.stopWatching()
    }
}
