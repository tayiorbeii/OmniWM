// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Darwin
import Dispatch
import Foundation

@MainActor
@Observable
final class OmniScriptCatalog {
    nonisolated static let maxDepth = 3
    nonisolated static let maxScripts = 512
    nonisolated static let maxVisitedEntries = 4096
    nonisolated static let maxVisitedDirectories = 256
    nonisolated static let maxWatchedDirectories = 64
    nonisolated static let maxWatchedFiles = 128

    let defaultDirectoryURL: URL
    private(set) var scripts: [OmniScriptDefinition] = []
    private(set) var collisions: [String] = []
    private(set) var isLoading = false
    private(set) var lastError: String?

    @ObservationIgnored var onScriptsChanged: (@MainActor () -> Void)?
    @ObservationIgnored var onPaletteScriptsChanged: (@MainActor () -> Void)?
    @ObservationIgnored var watchDebounceInterval: Duration = .milliseconds(200)
    @ObservationIgnored var beforeWatchInstallHook: (@MainActor () -> Void)?
    @ObservationIgnored private var extraFolders: [String] = []
    @ObservationIgnored private var activeRefreshFolders: [String]?
    @ObservationIgnored private var folderWatchers: [DispatchSourceFileSystemObject] = []
    @ObservationIgnored private var watchedDirectories: [WatchedDirectory] = []
    @ObservationIgnored private var watchedFiles: [WatchedDirectory] = []
    @ObservationIgnored private var watchersNeedReinstall = false
    @ObservationIgnored private var watchDebounceTask: Task<Void, Never>?
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var needsFollowUpRefresh = false
    @ObservationIgnored private var refreshGeneration: UInt64 = 0
    @ObservationIgnored private var consecutiveDriftRetries = 0
    @ObservationIgnored private var consecutivePostInstallReconciles = 0
    @ObservationIgnored private var pendingRegistrationGeneration: UInt64 = 0
    @ObservationIgnored private var pendingRegistrationCount = 0
    @ObservationIgnored private var pendingReconcileFolders: [String]?
    @ObservationIgnored private(set) var hasLoadedOnce = false

    init(configDirectory: URL) {
        defaultDirectoryURL = configDirectory
            .appendingPathComponent("scripts", isDirectory: true)
            .standardizedFileURL
    }

    isolated deinit {
        stopWatching()
    }

    var activeWatchedPaths: [String] {
        watchedDirectories.map(\.path)
    }

    var activeWatchedInodes: [ino_t] {
        watchedDirectories.map(\.inode)
    }

    func script(withID id: String) -> OmniScriptDefinition? {
        scripts.first { $0.id == id }
    }

    func refreshNow(extraFolders: [String]) {
        self.extraFolders = extraFolders
        consecutiveDriftRetries = 0
        consecutivePostInstallReconciles = 0
        refreshTask?.cancel()
        refreshTask = nil
        activeRefreshFolders = nil
        needsFollowUpRefresh = false
        refreshGeneration &+= 1
        let outcome = Self.scanWithWatchDirectories(
            defaultDirectory: defaultDirectoryURL,
            extraFolders: extraFolders
        )
        applyScanOutcome(outcome, inAsyncRefresh: false)
        if refreshTask == nil {
            isLoading = false
        }
    }

    func refresh(extraFolders: [String]) {
        self.extraFolders = extraFolders
        consecutiveDriftRetries = 0
        consecutivePostInstallReconciles = 0
        if refreshTask != nil {
            if activeRefreshFolders == extraFolders {
                needsFollowUpRefresh = true
                return
            }
            refreshGeneration &+= 1
            refreshTask?.cancel()
            refreshTask = nil
        }
        startAsyncRefresh()
    }

    func stopWatching() {
        refreshGeneration &+= 1
        refreshTask?.cancel()
        refreshTask = nil
        activeRefreshFolders = nil
        needsFollowUpRefresh = false
        watchersNeedReinstall = false
        consecutiveDriftRetries = 0
        consecutivePostInstallReconciles = 0
        if isLoading {
            isLoading = false
        }
        watchDebounceTask?.cancel()
        watchDebounceTask = nil
        watchedDirectories.removeAll(keepingCapacity: false)
        watchedFiles.removeAll(keepingCapacity: false)
        cancelWatchers()
    }

    private func startAsyncRefresh() {
        needsFollowUpRefresh = false
        refreshGeneration &+= 1
        let generation = refreshGeneration
        let defaultDir = defaultDirectoryURL
        let folders = extraFolders
        activeRefreshFolders = folders
        isLoading = true
        refreshTask = Task.detached(priority: .userInitiated) {
            let outcome = Self.scanWithWatchDirectories(
                defaultDirectory: defaultDir,
                extraFolders: folders
            )
            await MainActor.run { [weak self] in
                guard let self,
                      self.refreshGeneration == generation,
                      self.extraFolders == folders
                else {
                    return
                }
                self.refreshTask = nil
                self.activeRefreshFolders = nil
                self.applyScanOutcome(outcome, inAsyncRefresh: true)
                if self.needsFollowUpRefresh {
                    self.startAsyncRefresh()
                } else {
                    self.isLoading = false
                }
            }
        }
    }
}

@MainActor
extension OmniScriptCatalog {
    private func applyScanOutcome(_ outcome: ScanOutcome, inAsyncRefresh: Bool) {
        let watchResult = updateWatchers(
            for: outcome,
            generation: refreshGeneration,
            folders: extraFolders
        )
        let changed = scripts != outcome.scripts
        scripts = outcome.scripts
        collisions = outcome.collisions
        hasLoadedOnce = true
        if outcome.collisions.isEmpty {
            lastError = nil
        } else {
            for message in outcome.collisions {
                Log.config.error("OmniScriptCatalog: \(message)")
            }
            lastError = outcome.collisions.count == 1
                ? outcome.collisions[0]
                : "\(outcome.collisions.count) duplicate script IDs were ignored."
        }
        if changed {
            onScriptsChanged?()
            onPaletteScriptsChanged?()
        }
        if !watchResult.reinstalled, !watchResult.identityDrifted {
            consecutivePostInstallReconciles = 0
        }
        handleWatchIdentityDrift(watchResult.identityDrifted, inAsyncRefresh: inAsyncRefresh)
    }

    private func handleWatchIdentityDrift(_ drifted: Bool, inAsyncRefresh: Bool) {
        guard drifted else {
            consecutiveDriftRetries = 0
            return
        }
        guard consecutiveDriftRetries < 2 else { return }
        consecutiveDriftRetries += 1
        watchersNeedReinstall = true
        if inAsyncRefresh {
            needsFollowUpRefresh = true
        } else {
            startAsyncRefresh()
        }
    }

    private func updateWatchers(
        for outcome: ScanOutcome,
        generation: UInt64,
        folders: [String]
    ) -> WatchUpdateResult {
        let desiredChanged = outcome.watchDirectories != watchedDirectories || outcome.watchFiles != watchedFiles
        guard watchersNeedReinstall || desiredChanged else {
            return WatchUpdateResult(reinstalled: false, identityDrifted: false)
        }
        watchersNeedReinstall = false
        cancelWatchers()
        watchedDirectories.removeAll(keepingCapacity: true)
        watchedFiles.removeAll(keepingCapacity: true)
        beforeWatchInstallHook?()

        let dirDrifted = installWatchers(
            for: outcome.watchDirectories,
            into: &watchedDirectories,
            generation: generation
        )
        let fileDrifted = installWatchers(for: outcome.watchFiles, into: &watchedFiles, generation: generation)
        let identityDrifted = dirDrifted || fileDrifted
        armPostRegistrationReconciliation(
            missingRoots: outcome.missingRoots,
            generation: generation,
            folders: folders,
            identityDrifted: identityDrifted
        )
        return WatchUpdateResult(reinstalled: true, identityDrifted: identityDrifted)
    }

    private func installWatchers(
        for desired: [WatchedDirectory],
        into storage: inout [WatchedDirectory],
        generation: UInt64
    ) -> Bool {
        var identityDrifted = false
        for entry in desired {
            let result = installWatcher(for: entry, generation: generation)
            if result.drifted { identityDrifted = true }
            if let openedIdentity = result.openedIdentity {
                storage.append(openedIdentity)
            }
        }
        return identityDrifted
    }

    private func installWatcher(
        for directory: WatchedDirectory,
        generation: UInt64
    ) -> (openedIdentity: WatchedDirectory?, drifted: Bool) {
        let fd = Darwin.open(directory.path, O_EVTONLY | O_CLOEXEC)
        guard fd >= 0 else { return (nil, true) }
        guard let openedIdentity = Self.directoryIdentity(fd: fd, path: directory.path) else {
            Darwin.close(fd)
            return (nil, true)
        }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .delete, .rename, .revoke, .extend, .attrib],
            queue: .main
        )
        source.setEventHandler { [weak self, weak source] in
            guard let self else { return }
            if let flags = source?.data,
               flags.contains(.delete) || flags.contains(.rename) || flags.contains(.revoke)
            {
                self.watchersNeedReinstall = true
            }
            self.scheduleWatchRefresh()
        }
        source.setRegistrationHandler { [weak self] in
            self?.handleWatcherRegistered(generation: generation)
        }
        source.setCancelHandler {
            Darwin.close(fd)
        }
        source.resume()
        folderWatchers.append(source)
        return (openedIdentity, openedIdentity != directory)
    }

    private func armPostRegistrationReconciliation(
        missingRoots: [MissingRootWatch],
        generation: UInt64,
        folders: [String],
        identityDrifted: Bool
    ) {
        guard !identityDrifted else { return }
        if !folderWatchers.isEmpty {
            guard consecutivePostInstallReconciles < 2 else { return }
            pendingRegistrationGeneration = generation
            pendingRegistrationCount = folderWatchers.count
            pendingReconcileFolders = folders
            return
        }
        guard !missingRoots.isEmpty else { return }
        reconcileMissingRootsFallback(missingRoots, generation: generation, folders: folders)
    }

    private func handleWatcherRegistered(generation: UInt64) {
        guard pendingRegistrationGeneration == generation, pendingRegistrationCount > 0 else { return }
        pendingRegistrationCount -= 1
        guard pendingRegistrationCount == 0, let folders = pendingReconcileFolders else { return }
        pendingReconcileFolders = nil
        consecutivePostInstallReconciles += 1
        reconcileAfterWatchInstall(generation: generation, folders: folders)
    }

    private func reconcileAfterWatchInstall(generation: UInt64, folders: [String]) {
        let defaultDir = defaultDirectoryURL
        Task.detached(priority: .utility) {
            let reconciled = Self.scanWithWatchDirectories(
                defaultDirectory: defaultDir,
                extraFolders: folders
            )
            await MainActor.run { [weak self] in
                guard let self,
                      self.refreshGeneration == generation,
                      self.extraFolders == folders,
                      !self.folderWatchers.isEmpty
                else {
                    return
                }
                self.applyScanOutcome(reconciled, inAsyncRefresh: false)
            }
        }
    }

    private func reconcileMissingRootsFallback(
        _ missingRoots: [MissingRootWatch],
        generation: UInt64,
        folders: [String]
    ) {
        Task.detached(priority: .utility) {
            let changed = missingRoots.contains { Self.missingRootStateChanged($0) }
            guard changed else { return }
            await MainActor.run { [weak self] in
                guard let self,
                      self.refreshGeneration == generation,
                      self.extraFolders == folders
                else {
                    return
                }
                self.refresh(extraFolders: folders)
            }
        }
    }

    private func cancelWatchers() {
        pendingRegistrationCount = 0
        pendingReconcileFolders = nil
        for watcher in folderWatchers {
            watcher.cancel()
        }
        folderWatchers.removeAll(keepingCapacity: false)
    }

    private func scheduleWatchRefresh() {
        watchDebounceTask?.cancel()
        let interval = watchDebounceInterval
        watchDebounceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: interval)
            guard !Task.isCancelled, let self else { return }
            self.refresh(extraFolders: self.extraFolders)
        }
    }
}
