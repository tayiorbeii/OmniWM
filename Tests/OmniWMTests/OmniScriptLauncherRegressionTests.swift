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
        frontmostApp = nil
        executor.perform(.runOmniScript(controller, script, "Switch Focus Updated", target))
        try Data("""
        -- Name: Switch Focus Target Script
        omniwm.dispatch(omniwm.cmd.switchWorkspace(3))
        """.utf8).write(to: scriptsDir.appendingPathComponent("focus-switch.luau"))
        controller.omniScriptCatalog.refreshNow(extraFolders: [])
        frontmostApp = app
        executor.applicationActivated(pid: app.processIdentifier)
        try await waitUntil {
            controller.activeWorkspace()?.id == ws3
                && controller.settings.launcherShortcutTarget(for: "Switch Focus Updated") == script.actionID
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
}
